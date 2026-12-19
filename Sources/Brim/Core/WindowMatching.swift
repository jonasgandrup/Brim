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
            // Even a later exact match cannot separate two titled windows under a point away.
            if hasTitle && second < 1 { return nil }
        }
        return second - nearest < 1 ? nil : best
    }
}

struct SwitcherFilter {
    /// Prepared only when a switcher session enters search. A title never
    /// changes during that session, even as the query and previews change.
    struct Text {
        fileprivate let original: String
        fileprivate let lowercaseASCII: String?

        init(title: String, app: String) {
            original = title + " " + app
            lowercaseASCII = Self.prepare(original)
        }

        // A printable ASCII query cannot contain these separators. Map them to
        // a single control byte so matches cannot cross a separator.
        private static func prepare(_ text: String) -> String? {
            if plainASCII(text) { return text.lowercased() }
            var bytes = [UInt8]()
            bytes.reserveCapacity(text.utf8.count)
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 32...126: bytes.append(UInt8(scalar.value))
                case 0xB7, 0x2010...0x2015, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2026: bytes.append(1)
                default: return nil
                }
            }
            return String(decoding: bytes, as: UTF8.self).lowercased()
        }
    }

    private let words: [String]
    private let asciiWords: [String]?

    init(query: String) {
        words = query.split(separator: " ").map(String.init)
        asciiWords = Self.plainASCII(query) ? words.map { $0.lowercased() } : nil
    }

    private static func plainASCII(_ text: String) -> Bool {
        text.utf8.allSatisfy { (32...126).contains($0) }
    }

    func matches(_ text: Text) -> Bool {
        if let asciiWords, let letters = text.lowercaseASCII {
            return letters.withCString { bytes in
                asciiWords.allSatisfy { word in
                    word.withCString { strstr(bytes, $0) != nil }
                }
            }
        }
        return words.allSatisfy { text.original.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    func matches(title: String, app: String) -> Bool {
        matches(Text(title: title, app: app))
    }
}
