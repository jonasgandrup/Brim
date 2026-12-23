import AppKit
import ImageIO

/// Pictures decoded once at the size they're drawn, so a large original costs kilobytes while it's shown instead of
/// megabytes. Decoding a full screenshot or photo takes long enough to drop frames: do it off the main thread.
enum ImageThumbnail {
    static func make(from source: CGImageSource?, maxPixels: Int) -> CGImage? {
        guard let source else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ] as CFDictionary)
    }
    static func make(from data: Data, maxPixels: Int) -> CGImage? {
        make(from: CGImageSourceCreateWithData(data as CFData, nil), maxPixels: maxPixels)
    }
    /// Two pixels per point, for Retina displays.
    static func wrap(_ image: CGImage) -> NSImage {
        NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
    }
    @concurrent static func load(_ url: URL, maxPixels: Int) async -> CGImage? {
        make(from: CGImageSourceCreateWithURL(url as CFURL, nil), maxPixels: maxPixels)
    }
    @concurrent static func load(_ data: Data, maxPixels: Int) async -> CGImage? {
        make(from: data, maxPixels: maxPixels)
    }
}
