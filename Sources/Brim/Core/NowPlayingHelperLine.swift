import Foundation

/// A line from the helper: an answer to the oldest waiting read, or one of its own announcements.
enum NowPlayingHelperLine: Equatable {
    case reply(String), listening, changed, ignored
    init(_ line: String) {
        switch line {
        case "listening": self = .listening
        case "changed": self = .changed
        case "": self = .ignored
        default: self = .reply(line)
        }
    }

    /// A cover can span hundreds of chunks. Search only new bytes and decode UTF-8 once per line.
    static func consume(_ chunk: Data, partial: inout Data, handle: (Self) -> Void) {
        chunk.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var start = 0
            while start < bytes.count, let end = memchr(base + start, 0x0A, bytes.count - start) {
                let newline = base.distance(to: UnsafeRawPointer(end))
                let segment = bytes[start..<newline]
                let line: String
                if partial.isEmpty {
                    line = String(decoding: segment, as: UTF8.self)
                } else {
                    partial.append(contentsOf: segment)
                    line = String(decoding: partial, as: UTF8.self)
                    // Don't retain megabytes after an artwork reply.
                    if partial.count > 16_384 { partial = Data() }
                    else { partial.removeAll(keepingCapacity: true) }
                }
                handle(Self(line))
                start = newline + 1
            }
            if start < bytes.count { partial.append(contentsOf: bytes[start...]) }
        }
    }
}
