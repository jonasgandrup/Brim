import Foundation

enum IslandTime {
    static func stopwatch(_ seconds: TimeInterval, fractions: Bool = false) -> String {
        let whole = Int(max(0, seconds))
        let text = whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60) : String(format: "%d:%02d", whole / 60, whole % 60)
        return fractions ? text + String(format: ".%02d", Int(max(0, seconds) * 100) % 100) : text
    }
    static func countdown(_ remaining: TimeInterval) -> String {
        let seconds = Int(ceil(max(0, remaining)))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    static func playback(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "—" }
        let value = Int(min(864000, max(0, seconds)))
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
    }
}
