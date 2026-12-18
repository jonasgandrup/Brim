import Foundation
import Darwin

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
    private var partials: [(partial: String, final: String)] = []
    private var downloads: [String: TransferActivity] = [:]
    private var stalled: Set<String> = []

    init(directory: URL?) { override = directory }

    func openDirectory() -> Int32 {
        guard !Task.isCancelled,
              let url = override ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return -1 }
        directory = url
        return open(url.path, O_EVTONLY | O_CLOEXEC)
    }

    /// The one-second progress tick reads only active files. A rename can race
    /// the directory event, so a missing partial also triggers reconciliation.
    func read(listDirectory: Bool) -> Result? {
        guard let directory, !Task.isCancelled else { return nil }
        if !listDirectory, known != nil {
            for pair in partials where downloads[pair.final] != nil {
                guard !Task.isCancelled else { return nil }
                let url = directory.appendingPathComponent(pair.partial)
                if !FileManager.default.fileExists(atPath: url.path) { return read(listDirectory: true) }
                update(pair.final, at: url, in: directory)
            }
            return snapshot(finished: [])
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        let current = Set(names)
        partials = TransferScan.partials(in: names)
        var seen = Set<String>()
        var finished: [TransferActivity] = []
        for pair in partials {
            guard !Task.isCancelled else { return nil }
            seen.insert(pair.final)
            update(pair.final, at: directory.appendingPathComponent(pair.partial), in: directory)
        }
        var excluded = seen
        excluded.formUnion(partials.map(\.partial))
        for (final, var activity) in downloads where !seen.contains(final) {
            downloads[final] = nil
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
        if let known {
            for name in current.subtracting(known).sorted() where !name.hasPrefix(".") && !excluded.contains(name) {
                guard !Task.isCancelled else { return nil }
                let url = directory.appendingPathComponent(name)
                if TransferScan.quarantineAgent(of: url) == "sharingd" {
                    finished.append(TransferActivity(kind: .airDropReceive, name: name, fraction: 1, state: .finished, url: url))
                }
            }
        }
        let removed = known?.subtracting(current) ?? []
        known = current
        return snapshot(finished: finished, removed: removed)
    }

    private func snapshot(finished: [TransferActivity], removed: Set<String> = []) -> Result {
        let running = downloads.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return Result(running: running, finished: finished, removed: removed)
    }

    private func update(_ final: String, at url: URL, in directory: URL) {
        if TransferScan.isStalled(lastWrite: TransferScan.lastWrite(of: url)) {
            downloads[final] = nil
            stalled.insert(final)
            return
        }
        stalled.remove(final)
        var activity = downloads[final] ?? TransferActivity(kind: .download, name: final)
        activity.url = directory.appendingPathComponent(final)
        if url.pathExtension.lowercased() == "download",
           let data = try? Data(contentsOf: url.appendingPathComponent("Info.plist")),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            (activity.fraction, activity.bytes) = TransferScan.safariProgress(plist)
        } else {
            activity.bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        }
        downloads[final] = activity
    }
}
