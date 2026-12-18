import AppKit
import SwiftUI
import Testing
@testable import Brim

@Test @MainActor func theCompactClockOpensItsActiveMode() {
    let island = NotchController()
    defer { island.turnOff() }
    island.clock.toggleStopwatch()
    island.clock.mode = .alarm
    island.selectActivity(island.contextTab())
    #expect(island.selectedTab == .timer && island.clock.mode == .stopwatch)
    island.countdown.start(seconds: 60)
    island.selectActivity(island.contextTab())
    #expect(island.clock.mode == .timer)
    island.countdown.cancel()
    island.countdown.startFocus()
    island.selectActivity(island.contextTab())
    #expect(island.clock.mode == .focus)
}

@Test @MainActor func closingTheIslandDropsPendingAndVisiblePreviews() throws {
    let suite = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    preferences.showFiles = true
    let island = NotchController()
    island.start(preferences: preferences, status: SystemStatus(), media: MediaService(defaults: defaults))
    defer { island.stop() }
    // Enable after start so the test never runs a Spotlight query.
    preferences.screenshotShelf = true
    let file = URL(fileURLWithPath: #filePath)
    island.receiveScreenshot(file)
    let pending = try #require(island.screenshotTask)
    island.showFeedback("Preview", symbol: "photo", content: .screenshot(NSImage(size: .init(width: 8, height: 8)), file))
    #expect(pending.isCancelled)
    #expect(island.feedback?.text == "Preview")
    island.setPresentationMode(true)
    #expect(island.feedback == nil && island.feedbackTask == nil)
    island.showFeedback("Hidden", symbol: "photo", content: .notice((title: "Join", url: file)))
    #expect(island.feedback == nil)
    island.setPresentationMode(false)
    island.receiveScreenshot(file)
    let next = try #require(island.screenshotTask)
    island.stop()
    #expect(next.isCancelled && island.screenshotTask == nil)
}

@Test @MainActor func aTransientReadoutDoesNotLaunchThePlayer() throws {
    let suite = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let island = NotchController()
    let media = MediaService(defaults: defaults)
    media.apply(.init(available: true, title: "Test", source: "brim.test.player", rate: 1))
    island.start(preferences: Preferences(defaults: defaults), status: SystemStatus(), media: media)
    defer { island.turnOff(); media.stop() }
    island.countdown.start(seconds: 60)
    #expect(island.clickOpensApp(.music))
    #expect(island.activityBubble == .countdown)
    island.showHUD(.init(symbol: "wifi", label: "Online"))
    #expect(!island.clickOpensApp(.music))
    #expect(island.activityBubble == nil)
}

private struct PlayerLayout: View {
    let media: MediaService
    @Namespace private var artwork
    var body: some View {
        VStack(spacing: 8) {
            IslandTabBar(selection: .constant(.music),
                         tabs: IslandTabBar.items(for: [.music, .files, .clipboard, .timer, .transfers]))
            NowPlayingPane(media: media, artworkSpace: artwork, allowPlayerAccess: {}, openSettings: {})
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

@Test @MainActor func playerFitsTheOpenIslandAndLiveStreamsUseLessSpace() {
    let layout = IslandLayout(cutoutWidth: 185, menuBarHeight: 32, hasHardwareNotch: true)
    let media = MediaService()
    defer { media.stop() }
    media.apply(.init(available: true, title: String(repeating: "A long title ", count: 8), artist: "Test artist",
                      source: "com.spotify.client", sourceName: "Spotify", rate: 1, duration: 180, position: 15))
    func measure() -> CGFloat {
        let view = PlayerLayout(media: media).frame(width: layout.expandedSize.width - 2 * IslandLayout.paneInset)
        return NSHostingView(rootView: view).fittingSize.height
    }
    let full = measure()
    media.timeline = nil
    let live = measure()
    #expect(full <= IslandLayout.paneMaxHeight)
    #expect(live > 0 && live < full)
}

@Test @MainActor func onlyNewRunsBringDismissedExportsBack() {
    let island = NotchController()
    defer { island.stop() }
    island.activities.update(id: "film", title: "Export", symbol: nil, progress: 0.1)
    island.dismissActivities()
    island.activities.update(id: "film", title: "Encoding", symbol: nil, progress: 0.4)
    island.refreshDismissal()
    #expect(island.presentation == .hidden)
    island.activities.update(id: "audio", title: "Audio", symbol: nil, progress: 0.6)
    island.refreshDismissal()
    #expect(island.presentation == .compact)
    #expect(island.transferProgress == 0.5)
    island.dismissActivities()
    island.activities.end(id: "film", finished: false)
    island.activities.update(id: "film", title: "Export", symbol: nil, progress: 0)
    island.refreshDismissal()
    #expect(!island.activitiesDismissed)
}

@Test @MainActor func repeatedAirDropsHaveDistinctRunsAndUnknownProgressStaysUnknown() {
    let island = NotchController()
    defer { island.stop() }
    island.selectedTab = .transfers
    island.transfers.beginAirDropSend(count: 1)
    #expect(island.singleJob)
    island.dismissActivities()
    island.transfers.cancelAirDropSend()
    island.transfers.beginAirDropSend(count: 1)
    island.refreshDismissal()
    #expect(!island.activitiesDismissed)
    island.activities.update(id: "airdrop-send", title: "Export", symbol: nil, progress: 0.5)
    #expect(!island.singleJob)
    #expect(island.transferProgress == nil)
    island.transfers.cancelAirDropSend()
    #expect(island.transferProgress == 0.5)
}

@Test @MainActor func pointerCachesMenuItemsForOnlyOneVisit() {
    let pointer = IslandPointer()
    let layout = IslandLayout(cutoutWidth: 190, menuBarHeight: 32, hasHardwareNotch: true)
    let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let bubble = layout.bubbleFrame(on: screen)
    var reads = 0
    func visit(_ point: CGPoint) {
        pointer.updateClearance(at: point, layout: layout, displayFrame: screen, eligible: true, hasBubble: true) { _ in
            reads += 1
            return [bubble.minX...bubble.maxX]
        }
    }
    let center = CGPoint(x: bubble.midX, y: bubble.midY)
    visit(center)
    visit(center)
    #expect(pointer.wingsAside && reads == 1)
    visit(.zero)
    #expect(!pointer.wingsAside)
    visit(center)
    #expect(reads == 2)
    pointer.stop()
    #expect(!pointer.wingsAside)
}

@Test @MainActor func displayChangesDetachTheOldPanelAndCannotReviveAStoppedIsland() throws {
    _ = NSApplication.shared
    guard !NSScreen.screens.isEmpty else { return }
    let suite = "BrimDisplay.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    preferences.showOnExternal = true
    preferences.notchEnabled = true
    preferences.bluetoothBatteries = false
    preferences.openWhenIdle = false
    let island = NotchController()
    let media = MediaService(defaults: defaults)
    defer { island.stop(); media.stop() }
    island.previewPointer = CGPoint(x: -9999, y: -9999)
    island.start(preferences: preferences, status: SystemStatus(), media: media)
    let original = try #require(island.panel)
    #expect(original.collectionBehavior.contains(.fullScreenAuxiliary))
    #expect(original.collectionBehavior.contains(.canJoinAllSpaces))
    island.rebuild()
    let replacement = try #require(island.panel)
    #expect(replacement !== original)
    #expect(original.contentView == nil && !original.isVisible)
    #expect(island.ignoresMouseEvents)
    island.stop()
    // A display notification may already have queued a rebuild on the main actor.
    island.rebuild()
    #expect(island.panel == nil && island.displayFrame == nil)
    #expect(replacement.contentView == nil)
}
