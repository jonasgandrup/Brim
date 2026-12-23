#if DEBUG
import AppKit
import SwiftUI

/// A moving droplet and live colors can't be judged from one screenshot of a settled island, so the smoke test draws them.
@MainActor enum IslandMotionPreview {
    static func image() -> Data? {
        let side: CGFloat = 32, gap = IslandLayout.bubbleGap
        let content = VStack(alignment: .leading, spacing: 14) {
            ForEach([0.15, 0.3, 0.45, 0.6, 0.8, 1.0], id: \.self) { progress in
                RoundedRectangle(cornerRadius: side / 2, style: .continuous).fill(.black).frame(width: 160, height: side)
                    .background(alignment: .topTrailing) {
                        ActivitySplit(progress: progress, side: side, gap: gap).offset(x: side + gap)
                    }
            }
            HStack(spacing: 14) {
                ForEach(Array([NSColor.systemRed, .systemBlue, .systemYellow, .systemPurple, NSColor(white: 0.5, alpha: 1)].enumerated()), id: \.offset) { _, color in
                    PlaybackBars(activity: 1, time: 1, tint: ArtworkTint.rgb(of: ArtworkTint.swatch(color)))
                        .frame(width: 24, height: 18).padding(8).background(.black, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }.padding(16).padding(.trailing, 60).background(.white)
        let renderer = ImageRenderer(content: content); renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }
}
#endif
