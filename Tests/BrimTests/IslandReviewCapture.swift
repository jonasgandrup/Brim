#if DEBUG
import AppKit
import SwiftUI
import Testing
@testable import Brim

/// One-time visual review using the repository's existing sample player and a synthetic export.
/// The runner only captures this test window. No system media, screenshot library or desktop is read.
@Test @MainActor func renderIslandReviewSamples() async throws {
    guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else { return }
    _ = NSApplication.shared
    let suite = "BrimReview.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    let media = MediaService(defaults: defaults)
    let status = SystemStatus()
    let controller = NotchController()
    defer { controller.stop(); media.stop() }
    media.apply(.init(available: true, title: "Poker Face", artist: "Lady Gaga",
                      source: "brim.sample", sourceName: "Spotify", rate: 1, duration: 236, position: 40))
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("docs/images/player.png")
    if let image = NSBitmapImageRep(data: try Data(contentsOf: fixture))?.cgImage {
        if let cover = image.cropping(to: CGRect(x: 186, y: 196, width: 104, height: 104)) {
            media.artwork = NSImage(cgImage: cover, size: NSSize(width: 52, height: 52))
        }
        if let icon = image.cropping(to: CGRect(x: 580, y: 134, width: 52, height: 52)) {
            media.sourceIcon = NSImage(cgImage: icon, size: NSSize(width: 26, height: 26))
        }
    }
    controller.start(preferences: preferences, status: status, media: media)
    controller.mediaVisible = true
    controller.previewPointer = CGPoint(x: -9999, y: -9999)
    let frame = CGRect(x: 80, y: 100, width: 550, height: 262)
    let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.hasShadow = false
    window.appearance = NSAppearance(named: .darkAqua)
    defer { window.orderOut(nil) }
    func capture(_ name: String, height: CGFloat) async throws {
        let size = CGSize(width: frame.width, height: height)
        let content = IslandView(controller: controller, preferences: preferences, status: status, media: media)
            .frame(width: size.width, height: height, alignment: .top)
            .background(LinearGradient(colors: [Color(red: 0.18, green: 0.30, blue: 0.63),
                                                Color(red: 0.82, green: 0.40, blue: 0.54)],
                                       startPoint: .leading, endPoint: .trailing))
        let view = NSHostingView(rootView: content)
        view.sizingOptions = []
        window.contentView = view
        window.setContentSize(size)
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(850))
        let result = await SmokeCapture.png(of: window)
        let data = try #require(result)
        print("BrimReview \(name) \(data.count) bytes, pane \(controller.paneHeight ?? 0)")
        for (i, start) in stride(from: 0, to: data.count, by: 3000).enumerated() {
            print("BrimPNG-\(name)-\(i) " + data[start..<min(start + 3000, data.count)].base64EncodedString())
        }
        window.orderOut(nil)
    }
    controller.expanded = true
    preferences.showFiles = true
    preferences.showClipboard = true
    preferences.showClock = true
    controller.activities.update(id: "sample", title: "Exporting video", symbol: "film", progress: 0.4)
    try await capture("player", height: 262)
    controller.expanded = false
    controller.selectedTab = .transfers
    controller.expanded = true
    try await capture("job", height: 174)
    controller.activities.update(id: "audio", title: "Rendering audio", symbol: "waveform", progress: 0.75)
    try await capture("queue", height: 238)
    controller.transfers.onFinished = { _ in }
    for count in 1...3 {
        controller.transfers.beginAirDropSend(count: count)
        controller.transfers.endAirDropSend(error: nil)
    }
    try await capture("history", height: 262)
    controller.activities.clear()
    try await capture("airdrop", height: 262)
    controller.feedback = IslandFeedback(text: "Export complete", symbol: "checkmark", tint: .green, content: .notice(nil))
    try await capture("short", height: 120)
    controller.feedback = IslandFeedback(text: "Your video has finished exporting to Downloads", symbol: "film", tint: .blue, content: .notice(nil))
    try await capture("long", height: 120)
}
#endif
