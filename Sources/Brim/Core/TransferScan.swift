import Foundation
#if os(macOS)
import Darwin
#endif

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
            // Reject common short extensions before allocating a lowercased string.
            let bytes = name.utf8
            let period = UInt8(ascii: ".")
            guard bytes.first != period, let dot = bytes.lastIndex(of: period),
                  bytes.distance(from: dot, to: bytes.endIndex) >= 5,
                  partialExtensions.contains(name[bytes.index(after: dot)...].lowercased()) else { return nil }
            let final = String(name[..<dot])
            return final.isEmpty ? nil : (name, final)
        }
    }
    /// A partial nobody has written to for this long is a stopped download left behind, not one still arriving.
    static let stalledAfter: TimeInterval = 120
    static func isStalled(lastWrite: Date?, now: Date = Date()) -> Bool {
        lastWrite.map { now.timeIntervalSince($0) > stalledAfter } ?? false
    }
    static func modified(_ info: stat) -> Date {
        #if os(macOS)
        let time = info.st_mtimespec
        #else
        let time = info.st_mtim
        #endif
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
    }
    /// A file's modification date, or for Safari's package the newest of what's inside it.
    static func lastWrite(of url: URL, metadata: stat? = nil) -> Date? {
        let path = url.path
        var info = metadata ?? stat()
        if metadata == nil && lstat(path, &info) != 0 { return nil }
        var latest = modified(info)
        if info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
           let names = try? FileManager.default.contentsOfDirectory(atPath: path) {
            for name in names where lstat(path + "/" + name, &info) == 0 {
                latest = max(latest, modified(info))
            }
        }
        return latest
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
        #if os(macOS)
        let size = getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard getxattr(url.path, "com.apple.quarantine", &buffer, size, 0, 0) == size else { return nil }
        return quarantineAgent(String(decoding: buffer, as: UTF8.self))
        #else
        return nil // No macOS quarantine metadata on the Linux benchmark host.
        #endif
    }
    static func combinedFraction(_ activities: [TransferActivity]) -> Double? {
        guard !activities.isEmpty else { return nil }
        var sum = 0.0
        for activity in activities {
            guard let fraction = activity.fraction else { return nil }
            sum += fraction
        }
        return sum / Double(activities.count)
    }
}
