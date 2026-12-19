import Foundation

/// A line from the helper: an answer to the oldest waiting read, or one of its own announcements.
enum NowPlayingHelperLine: Equatable {
    case reply(Data), listening, changed, ignored
    private static let ready = Data("listening".utf8)
    private static let change = Data("changed".utf8)

    init(_ line: Data) {
        if line.isEmpty { self = .ignored }
        else if line == Self.ready { self = .listening }
        else if line == Self.change { self = .changed }
        else { self = .reply(line) }
    }

    /// Keep JSON as bytes through delivery. A complete line can share the input buffer,
    /// while a split reply takes ownership of the accumulated bytes without copying.
    static func consume(_ chunk: Data, partial: inout Data, handle: (Self) -> Void) {
        chunk.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var start = 0
            while start < bytes.count, let end = memchr(base + start, 0x0A, bytes.count - start) {
                let newline = base.distance(to: UnsafeRawPointer(end))
                if partial.isEmpty {
                    let offset = chunk.startIndex
                    handle(Self(chunk[(offset + start)..<(offset + newline)]))
                } else {
                    partial.append(contentsOf: bytes[start..<newline])
                    handle(Self(partial))
                    partial = Data()
                }
                start = newline + 1
            }
            if start < bytes.count { partial.append(contentsOf: bytes[start...]) }
        }
    }
}
