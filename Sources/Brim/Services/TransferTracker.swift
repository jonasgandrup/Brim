import Foundation
import Observation
import Darwin

/// One transfer shown as a Live Activity in the island.
struct TransferActivity: Identifiable, Equatable, Sendable {
    enum Kind { case download, airDropSend, airDropReceive }
    enum State: Equatable { case running, finished, failed(String) }
    /// Stable through progress updates, unique even if a later job reuses the same name.
    let id = UUID()
    var kind: Kind
    var name: String
    /// nil when the app doesn't say how far along it is; the island then shows a spinner, never a guess.
    var fraction: Double?
    var bytes: Int64?
    var state: State = .running
    var url: URL?

    var symbol: String {
        switch kind { case .download: "arrow.down.circle.fill"; case .airDropSend: "airplayaudio"; case .airDropReceive: "dot.radiowaves.up.forward" }
    }
}

enum TransferScan {
    /// Temporary names browsers use while a file is still arriving, and the final name they become.
    static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial", "opdownload"]
    static func partials(in names: [String]) -> [(partial: String, final: String)] {
        names.compactMap { name in
            guard !name.hasPrefix(".") else { return nil }
            guard let dot = name.lastIndex(of: "."), partialExtensions.contains(name[name.index(after: dot)...].lowercased()) else { return nil }
            let final = String(name[..<dot])
            return final.isEmpty ? nil : (name, final)
        }
    }
    /// A partial nobody has written to for this long is a stopped download left behind, not one still arriving.
    static let stalledAfter: TimeInterval = 120
    static func isStalled(lastWrite: Date?, now: Date = Date()) -> Bool {
        lastWrite.map { now.timeIntervalSince($0) > stalledAfter } ?? false
    }
    /// A file's modification date, or for Safari's package the newest of what's inside it.
    static func lastWrite(of url: URL) -> Date? {
        func modified(_ url: URL) -> Date? { try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return modified(url) }
        let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return ([url] + inside).compactMap(modified).max()
    }
    /// Safari's `.download` package records its own byte counts.
    static func safariProgress(_ plist: [String: Any]) -> (fraction: Double?, bytes: Int64?) {
        let loaded = (plist["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.int64Value
        let total = (plist["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value
        guard let loaded, loaded >= 0 else { return (nil, nil) }
        guard let total, total > 0 else { return (nil, loaded) }
        return (min(1, Double(loaded) / Double(total)), loaded)
    }
    /// The app that quarantined a file, from the `com.apple.quarantine` value ("flags;time;agent;uuid").
    static func quarantineAgent(_ value: String) -> String? {
        let parts = value.split(separator: ";", omittingEmptySubsequences: false)
        return parts.count >= 3 ? String(parts[2]) : nil
    }
    static func quarantineAgent(of url: URL) -> String? {
        let size = getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard getxattr(url.path, "com.apple.quarantine", &buffer, size, 0, 0) == size else { return nil }
        return quarantineAgent(String(decoding: buffer, as: UTF8.self))
    }
    static func combinedFraction(_ activities: [TransferActivity]) -> Double? {
        let values = activities.compactMap(\.fraction)
        return values.isEmpty || values.count < activities.count ? nil : values.reduce(0, +) / Double(values.count)
    }
}

/// Watches the Downloads folder for files that are still arriving, and reports AirDrops sent from the
/// shelf. Opt-in: reading Downloads makes macOS ask for permission the first time.
@MainActor @Observable final class TransferTracker {
    /// Progress redraws the rows and ring. Only a change of jobs needs the
    /// controller to reconsider dismissal, hit regions and panel visibility.
    private(set) var runIDs: [UUID] = []
    private(set) var running: [TransferActivity] = [] {
        didSet {
            let ids = running.map(\.id)
            if ids != runIDs { runIDs = ids }
        }
    }
    private(set) var recent: [TransferActivity] = []
    private(set) var accessProblem: String?
    var hasRunning: Bool { !runIDs.isEmpty }
    @ObservationIgnored var onFinished: (TransferActivity) -> Void = { _ in }
    @ObservationIgnored private var scanner: DownloadScanner?
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var needsListing = false
    @ObservationIgnored private var downloads: [TransferActivity] = []
    private var airDropSend: TransferActivity?
    private var airDropCount = 0

    func start(directory override: URL? = nil) {
        guard scanner == nil else { return }
        let scanner = DownloadScanner(directory: override)
        self.scanner = scanner
        requestScan(listDirectory: true)
    }

    func stop() {
        scanTask?.cancel()
        scanTask = nil
        scanner = nil
        needsListing = false
        source?.cancel()
        source = nil
        timer?.invalidate()
        timer = nil
        downloads.removeAll()
        airDropSend = nil
        if !running.isEmpty { running.removeAll() }
        clearRecent()
        accessProblem = nil
    }
    func clearRecent() { if !recent.isEmpty { recent.removeAll() } }

    // MARK: AirDrop sent from the shelf

    func beginAirDropSend(count: Int) {
        airDropCount = count
        airDropSend = TransferActivity(kind: .airDropSend, name: count == 1 ? String(localized: "Sending 1 file") : String(localized: "Sending \(count) files"))
        publish()
    }
    func cancelAirDropSend() { airDropSend = nil; publish() }
    func endAirDropSend(error: String?) {
        guard var activity = airDropSend else { return }
        airDropSend = nil
        activity.state = error.map { .failed($0) } ?? .finished
        if error == nil { activity.name = airDropCount == 1 ? String(localized: "Sent 1 file") : String(localized: "Sent \(airDropCount) files") }
        publish(); finish(activity)
    }

    // MARK: Downloads folder

    /// One in-flight read and at most one queued directory refresh. A timer tick
    /// during a slow read can be dropped, but a directory event cannot.
    private func requestScan(listDirectory: Bool) {
        guard let scanner else { return }
        if listDirectory { needsListing = true }
        guard scanTask == nil else { return }
        scanTask = Task { [weak self] in
            guard let self, self.scanner === scanner else { return }
            if self.source == nil {
                let descriptor = await scanner.openDirectory()
                guard self.scanner === scanner else {
                    if descriptor >= 0 { close(descriptor) }
                    return
                }
                guard descriptor >= 0 else {
                    self.accessProblem = String(localized: "Brim can’t read the Downloads folder.")
                    self.scanner = nil
                    self.scanTask = nil
                    return
                }
                self.watch(descriptor, scanner: scanner)
            }
            repeat {
                let list = self.needsListing
                self.needsListing = false
                let result = await scanner.read(listDirectory: list)
                guard self.scanner === scanner, !Task.isCancelled else { return }
                if let result {
                    if self.accessProblem != nil { self.accessProblem = nil }
                    for index in self.recent.indices {
                        if let url = self.recent[index].url, result.removed.contains(url.lastPathComponent) {
                            self.recent[index].url = nil
                        }
                    }
                    self.downloads = result.running
                    self.publish()
                    for activity in result.finished {
                        guard self.scanner === scanner else { return }
                        self.finish(activity)
                    }
                } else {
                    self.accessProblem = String(localized: "Brim can’t read the Downloads folder.")
                }
            } while self.needsListing && self.scanner === scanner
            if self.scanner === scanner { self.scanTask = nil }
        }
    }

    private func watch(_ descriptor: Int32, scanner: DownloadScanner) {
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.scanner === scanner else { return }
                self.requestScan(listDirectory: true)
            }
        }
        source.setCancelHandler { close(descriptor) }
        self.source = source
        source.resume()
    }

    #if DEBUG
    func scan() async {
        requestScan(listDirectory: true)
        await scanTask?.value
    }
    #endif

    private func finish(_ activity: TransferActivity) {
        recent.insert(activity, at: 0)
        if recent.count > 5 { recent.removeLast() }
        onFinished(activity)
    }

    private func publish() {
        var next = downloads
        if let airDropSend { next.insert(airDropSend, at: 0) }
        if next != running { running = next }
        // Progress inside a package or file can change without a directory event, so poll gently while a download
        // is arriving. An AirDrop send reports itself.
        if downloads.isEmpty { timer?.invalidate(); timer = nil }
        else if timer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.requestScan(listDirectory: false) } }
            timer.tolerance = 0.3
            RunLoop.main.add(timer, forMode: .common); self.timer = timer
        }
    }
}
