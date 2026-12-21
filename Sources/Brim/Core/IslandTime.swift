import Foundation

/// Clock, countdown and playback share the same fixed-width fields. The
/// open stopwatch updates 20 times a second. Write each label in one pass.
enum IslandTime {
    private static func label(_ seconds: Int, hundredths: Int? = nil) -> String {
        let minutes = seconds / 60
        let hours = minutes / 60
        let leading = hours == 0 ? minutes : hours
        // H:MM:SS.hh or M:SS.hh. Even Int.max seconds fits in 16 hour digits.
        return String(unsafeUninitializedCapacity: leading < 100 ? 11 : 25) { bytes in
            var count = 0
            @inline(__always) func append(_ byte: UInt8) {
                bytes[count] = byte
                count += 1
            }
            @inline(__always) func pair(_ value: Int) {
                append(UInt8(ascii: "0") + UInt8(value / 10))
                append(UInt8(ascii: "0") + UInt8(value % 10))
            }
            if leading < 10 { append(UInt8(ascii: "0") + UInt8(leading)) }
            else if leading < 100 { pair(leading) }
            else { for byte in String(leading).utf8 { append(byte) } }
            if hours > 0 { append(UInt8(ascii: ":")); pair(minutes % 60) }
            append(UInt8(ascii: ":"))
            pair(seconds % 60)
            if let hundredths { append(UInt8(ascii: ".")); pair(hundredths) }
            return count
        }
    }

    static func stopwatch(_ seconds: TimeInterval, fractions: Bool = false) -> String {
        let elapsed = max(0, seconds)
        return label(Int(elapsed), hundredths: fractions ? Int(elapsed * 100) % 100 : nil)
    }

    static func countdown(_ remaining: TimeInterval) -> String {
        label(Int(ceil(max(0, remaining))))
    }

    static func playback(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "—" }
        return label(Int(min(864000, max(0, seconds))))
    }
}
