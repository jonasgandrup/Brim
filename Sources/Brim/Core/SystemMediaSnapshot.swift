import Foundation

/// The current macOS Now Playing feed is not a public API. Keep compatibility access
/// isolated in a scripting process; failure leaves the native adapters usable.
struct SystemMediaSnapshot: Decodable, Sendable {
    var available: Bool
    var title: String?
    var artist: String?
    var source: String?
    var sourceName: String?
    var rate: Double?
    var duration: Double?
    var position: Double?
    var artwork: String?
    var identifier: String? = nil
    var canSeek: Bool? = nil
    var playerPath: String? = nil
    var changing: Bool? = nil
    /// There's a cover, left out because the read said Brim already has it.
    var coverHeld: Bool? = nil
    var processID: Int32? = nil
    /// The app behind a helper process that publishes media on its behalf.
    var parentSource: String? = nil
    var hasMedia: Bool { available && !(title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    var isPlaying: Bool { hasMedia && (rate ?? 0) > 0 }
}
