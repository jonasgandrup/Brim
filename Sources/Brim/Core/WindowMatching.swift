import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum ThumbnailMatch {
    struct Candidate: Equatable { let windowID: UInt32; let pid: pid_t; let title: String?; let frame: CGRect }
    /// Exact window number first. Otherwise the same app's window with the closest bounds, preferring a
    /// matching title, and only when it's clearly the one (within a few points, and no tie).
    static func pick(windowID: UInt32?, pid: pid_t, title: String, frame: CGRect, from candidates: [Candidate]) -> UInt32? {
        if let windowID, candidates.contains(where: { $0.windowID == windowID }) { return windowID }
        func distance(_ other: CGRect) -> CGFloat {
            abs(other.minX - frame.minX) + abs(other.minY - frame.minY) + abs(other.width - frame.width) + abs(other.height - frame.height)
        }
        // Only the two smallest distances in the preferred group matter.
        var best: UInt32?
        var nearest = CGFloat.infinity, second = CGFloat.infinity
        var hasTitle = false
        for candidate in candidates where candidate.pid == pid {
            let delta = distance(candidate.frame)
            guard delta < 12 else { continue }
            let matches = candidate.title == title
            if hasTitle && !matches { continue }
            if matches && !hasTitle {
                hasTitle = true
                nearest = .infinity
                second = .infinity
            }
            if delta < nearest {
                second = nearest
                nearest = delta
                best = candidate.windowID
            } else { second = min(second, delta) }
        }
        return second - nearest < 1 ? nil : best
    }
}

struct SwitcherFilter {
    private let words: [String]
    init(query: String) { words = query.split(separator: " ").map(String.init) }
    func matches(title: String, app: String) -> Bool {
        let haystack = title + " " + app
        return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}
