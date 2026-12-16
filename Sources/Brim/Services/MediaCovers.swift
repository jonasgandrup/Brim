import AppKit
import ImageIO

/// Covers already seen this session, so going back to a track shows its cover at once instead of the app icon
/// while it's fetched again. Small and memory-only.
struct MediaCoverCache {
    private var covers: [String: NSImage] = [:]
    /// The helper builds the same key to leave out a cover Brim has (`SystemMediaBridge.playerFunctions`).
    static func key(source: String, title: String, identifier: String) -> String { source + "\n" + title + "\n" + identifier }
    var keys: [String] { Array(covers.keys) }
    func cover(source: String, title: String, identifier: String) -> NSImage? { covers[Self.key(source: source, title: title, identifier: identifier)] }
    mutating func remember(_ image: NSImage, source: String, title: String, identifier: String) {
        if covers.count >= 24 { covers.removeAll(keepingCapacity: true) }
        covers[Self.key(source: source, title: title, identifier: identifier)] = image
    }
}

/// A cover is never shown larger than 52 points, but players send whatever they have: Music can hand over thousands of
/// pixels. Decoded at the size it's drawn, each one costs kilobytes instead of megabytes, in the island and in the cache,
/// and taking its tint or drawing it while it travels between the compact and open island stays cheap.
enum MediaCover {
    static let maxPixels = 256
    static func image(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
    }
}
