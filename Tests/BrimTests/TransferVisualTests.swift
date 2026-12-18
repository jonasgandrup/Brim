import AppKit
import SwiftUI
import Testing
import Observation
import os
@testable import Brim

/// A full screenshot diff is sensitive to small SF Symbol and font updates.
/// Instead check the actual pixels in the progress track, away from the icon.
@Test @MainActor func renderedProgressTrackGrowsWithTheReportedFraction() throws {
    let transfers = TransferTracker()
    let scripts = ScriptActivities()
    defer { scripts.clear() }

    func blueArea(_ progress: Double) throws -> Int {
        scripts.update(id: "render", title: "Video", symbol: "film", progress: progress)
        let view = TransfersPaneView(transfers: transfers, activities: scripts, enabled: true,
                                     enable: {}, addToShelf: nil, showsTabs: false)
            .frame(width: 300).background(Color.black).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == 300 && image.height == 52)
        var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let rendered = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        try #require(rendered)
        var count = 0
        for offset in stride(from: 0, to: rgba.count, by: 4) {
            let x = offset / 4 % image.width
            if (42..<260).contains(x), Int(rgba[offset + 2]) - Int(rgba[offset]) > 75 { count += 1 }
        }
        return count
    }

    let empty = try blueArea(0)
    let quarter = try blueArea(0.25)
    let threeQuarters = try blueArea(0.75)
    #expect(empty < 8)
    #expect(quarter > 100 && quarter < 300)
    #expect(threeQuarters > 2 * quarter && threeQuarters < 4 * quarter)
}

@Test @MainActor func progressUpdatesDoNotReevaluateTheIslandLifecycle() {
    let island = NotchController()
    defer { island.stop() }
    island.activities.update(id: "film", title: "Video", symbol: "film", progress: 0)
    let change = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
        _ = island.compactActivities
        _ = island.activityIdentities
    } onChange: {
        change.withLock { $0 = true }
    }
    for i in 1...99 {
        island.activities.update(id: "film", title: nil, symbol: nil, progress: Double(i) / 100)
    }
    #expect(island.transferProgress == 0.99)
    let changedDuringProgress = change.withLock { $0 }
    #expect(!changedDuringProgress)
    island.activities.update(id: "audio", title: nil, symbol: nil, progress: 0)
    let changedOnArrival = change.withLock { $0 }
    #expect(changedOnArrival)
}
