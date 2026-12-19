import Foundation
#if os(macOS)
import Darwin
#endif

/// A watcher gets its own scanner. Stopping or replacing the watcher discards
/// this actor, including its previous directory snapshot and partial files.
actor DownloadScanner {
    struct Result: Sendable {
        let running: [TransferActivity]
        let finished: [TransferActivity]
        /// Only full directory reads can invalidate links in recent history.
        let removed: Set<String>
    }

    private let override: URL?
    private var directory: URL?
    private var known: Set<String>?
    private struct Partial {
        let final: String
        let path: String
    }
    private var active: [Partial] = []
    private var downloads: [String: TransferActivity] = [:]
    private var displayOrder: [String]?
    private var stalled: Set<String> = []

    init(directory: URL?) { override = directory }

    func openDirectory() -> Int32 {
        guard !Task.isCancelled,
              let url = override ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return -1 }
        directory = url
        #if os(macOS)
        return open(url.path, O_EVTONLY | O_CLOEXEC)
        #else
        return open(url.path, O_RDONLY | O_CLOEXEC)
        #endif
    }

    /// The one-second progress tick reads only active files. A rename can race
    /// the directory event, so a missing partial also triggers reconciliation.
    func read(listDirectory: Bool) -> Result? {
        guard let directory, !Task.isCancelled else { return nil }
        if !listDirectory, known != nil {
            for file in active where downloads[file.final] != nil {
                guard !Task.isCancelled else { return nil }
                guard update(file, in: directory) else { return read(listDirectory: true) }
            }
            return snapshot(finished: [])
        }
        guard let names = Self.listNames(in: directory, estimate: known?.count ?? 0) else { return nil }
        let current = Set(names)
        let partials = TransferScan.partials(in: names)
        active.removeAll(keepingCapacity: true)
        var seen = Set<String>()
        var finished: [TransferActivity] = []
        // readdir returns individual names. Only published activities need URLs.
        let path = directory.path
        let prefix = path.hasSuffix("/") ? path : path + "/"
        for pair in partials {
            guard !Task.isCancelled else { return nil }
            seen.insert(pair.final)
            let file = Partial(final: pair.final, path: prefix + pair.partial)
            update(file, in: directory)
            if downloads[file.final] != nil { active.append(file) }
        }
        var excluded = Set<String>()
        for (final, var activity) in downloads where !seen.contains(final) {
            downloads[final] = nil
            displayOrder = nil
            excluded.insert(final)
            if current.contains(final) {
                activity.state = .finished
                activity.fraction = 1
                finished.append(activity)
            }
        }
        for final in stalled.subtracting(seen) {
            stalled.remove(final)
            excluded.insert(final)
            if let known, !known.contains(final), current.contains(final) {
                finished.append(TransferActivity(kind: .download, name: final, fraction: 1, state: .finished,
                                                 url: directory.appendingPathComponent(final)))
            }
        }
        var removed: Set<String> = []
        if let known {
            let added = current.subtracting(known)
            // Only scan for removals if some old entries are missing.
            if current.count - added.count < known.count { removed = known.subtracting(current) }
            if !added.isEmpty { excluded.formUnion(partials.lazy.map(\.partial)) }
            for name in added.sorted() where !name.hasPrefix(".") && !seen.contains(name) && !excluded.contains(name) {
                guard !Task.isCancelled else { return nil }
                let url = directory.appendingPathComponent(name)
                if TransferScan.quarantineAgent(of: url) == "sharingd" {
                    finished.append(TransferActivity(kind: .airDropReceive, name: name, fraction: 1, state: .finished, url: url))
                }
            }
        }
        known = current
        return snapshot(finished: finished, removed: removed)
    }

    /// Only names are needed for reconciliation. Avoid Foundation's per-entry
    /// path conversion for ordinary filenames. Never publish a partial listing.
    private static func listNames(in directory: URL, estimate: Int) -> [String]? {
        let path = directory.path
        guard let stream = opendir(path) else { return nil }
        defer { closedir(stream) }
        var names: [String] = []
        names.reserveCapacity(estimate)
        while !Task.isCancelled {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 ? names : nil }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                String(validatingCString: bytes.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            guard let name else {
                // Use the platform's filename conversion for non-UTF-8 volumes.
                return try? FileManager.default.contentsOfDirectory(atPath: path)
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return nil
    }

    private func snapshot(finished: [TransferActivity], removed: Set<String> = []) -> Result {
        // Byte counts change every tick. Natural filename order only changes with membership.
        let order = displayOrder ?? downloads.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        displayOrder = order
        let running = order.compactMap { downloads[$0] }
        return Result(running: running, finished: finished, removed: removed)
    }

    /// One metadata read covers existence, last write and byte count for ordinary files.
    /// A failed progress read needs a fresh listing to distinguish a rename from a deletion.
    @discardableResult private func update(_ file: Partial, in directory: URL) -> Bool {
        let final = file.final
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return false }
        lazy var url = URL(fileURLWithPath: file.path, isDirectory: false)
        let regular = info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
        // A recent directory write alone proves the package is active. An old
        // directory can still contain a growing payload, so check inside then.
        let now = Date()
        let modified = TransferScan.modified(info)
        if TransferScan.isStalled(lastWrite: modified, now: now),
           regular || TransferScan.isStalled(lastWrite: TransferScan.lastWrite(of: url, metadata: info), now: now) {
            if downloads.removeValue(forKey: final) != nil { displayOrder = nil }
            stalled.insert(final)
            return true
        }
        stalled.remove(final)
        var activity: TransferActivity
        if let existing = downloads[final] { activity = existing }
        else {
            displayOrder = nil
            activity = TransferActivity(kind: .download, name: final, url: directory.appendingPathComponent(final, isDirectory: false))
        }
        if !regular, url.pathExtension.lowercased() == "download",
           let data = try? Data(contentsOf: url.appendingPathComponent("Info.plist")),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            (activity.fraction, activity.bytes) = TransferScan.safariProgress(plist)
        } else {
            activity.bytes = Int64(info.st_size)
        }
        downloads[final] = activity
        return true
    }
}
