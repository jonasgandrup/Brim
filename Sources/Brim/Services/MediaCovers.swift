import AppKit
import ImageIO

/// Covers already seen this session, so going back to a track shows its cover at once instead of the app icon
/// while it's fetched again. Small and memory-only.
struct MediaCoverCache {
    private var covers: [String: NSImage] = [:]
    private var insertionOrder: [String] = []
    /// The helper builds the same key to leave out a cover Brim has (`SystemMediaBridge.playerFunctions`).
    static func key(source: String, title: String, identifier: String) -> String { source + "\n" + title + "\n" + identifier }
    var keys: [String] { insertionOrder }
    func cover(source: String, title: String, identifier: String) -> NSImage? { covers[Self.key(source: source, title: title, identifier: identifier)] }
    mutating func remember(_ image: NSImage, source: String, title: String, identifier: String) {
        let key = Self.key(source: source, title: title, identifier: identifier)
        if covers.updateValue(image, forKey: key) == nil {
            insertionOrder.append(key)
            if insertionOrder.count > 24 { covers.removeValue(forKey: insertionOrder.removeFirst()) }
        }
    }
}

/// A cover is never shown larger than 60 points, but players send whatever they have: Music can hand over thousands of
/// pixels. Decoded at the size it's drawn, each one costs kilobytes instead of megabytes, in the island and in the cache,
/// and taking its tint or drawing it while it travels between the compact and open island stays cheap.
enum MediaCover {
    // 60 points at 2x, with room for the opening spring. Keep all 24 cache entries.
    static let maxPixels = 128
    static func image(_ data: Data) -> NSImage? { thumbnail(data).map(wrap) }

    static func decode(_ encoded: String) -> CGImage? {
        // Reject oversized covers before allocating the decoded buffer. Padding
        // can put two sizes in the same quartet, so keep the exact check too.
        let limit = 2_000_000
        guard encoded.utf8.count <= ((limit - 1 + 2) / 3) * 4,
              let data = Data(base64Encoded: encoded), data.count < limit else { return nil }
        return thumbnail(data)
    }

    static func thumbnail(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels] as CFDictionary) else { return nil }
        return image
    }

    static func wrap(_ image: CGImage) -> NSImage {
        NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
    }
}
