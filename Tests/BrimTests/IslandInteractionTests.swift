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
    #expect(island.feedback == nil && !island.feedbackExpiry.pending)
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
    var body: some View {
        VStack(spacing: 8) {
            IslandTabBar(selection: .constant(.music),
                         tabs: IslandTabBar.items(for: [.music, .files, .clipboard, .timer, .transfers]))
            NowPlayingPane(media: media, allowPlayerAccess: {}, openSettings: {})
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
    #expect(!island.paneMounted && !original.isVisible)
    island.prepareIslandSurface()
    let prepared = try #require(original.contentView)
    island.prepareIslandSurface()
    #expect(original.contentView === prepared)
    #expect(prepared.frame.size == original.contentLayoutRect.size)
    #expect(!island.paneMounted && !original.isVisible && island.ignoresMouseEvents)
    #expect(!island.tracksPointerContinuously)
    island.discardIdleSurface()
    #expect(island.panel === original && original.contentView == nil)
    island.setExpanded(true)
    let opened = try #require(original.contentView)
    island.discardIdleSurface()
    #expect(opened !== prepared)
    #expect(island.paneMounted && island.tracksPointerContinuously && original.contentView === opened)
    island.setExpanded(false)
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

@Test @MainActor func onlyVisibleSwitchersReleaseTheIsland() async {
    let island = NotchController()
    let switcher = WindowSwitcher()
    defer { island.stop(); switcher.stop() }
    var releases = 0
    switcher.onVisibilityChanged = { visible in
        if !visible { releases += 1 }
        island.setSwitcherOverlayActive(visible)
    }
    island.setSwitcherOverlayActive(true)
    switcher.stop()
    #expect(releases == 0)
    #expect(island.tuckedAway)
    island.setAway(.desktopMoving, true)
    switcher.visible = true
    switcher.dismiss(activate: false)
    switcher.dismiss(activate: false)
    #expect(releases == 1)
    #expect(island.tuckedAway)
    island.setAway(.desktopMoving, false)
    island.setSwitcherOverlayActive(true)
    try? await Task.sleep(for: .milliseconds(150))
    #expect(island.tuckedAway)
    island.setSwitcherOverlayActive(false)
    for _ in 0..<50 where island.transitionPhase != .settled { try? await Task.sleep(for: .milliseconds(20)) }
    #expect(island.transitionPhase == .settled)
}

@Test @MainActor func selectionNormalizesTheSamePathsAsInsertion() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let alias = url.deletingLastPathComponent().appendingPathComponent("./" + url.lastPathComponent)
    let shelf = FileShelf()
    shelf.add([url])
    shelf.select([alias])
    #expect(shelf.selectedURLs == [url.standardizedFileURL])
}

@Test func musicArtworkAndBarsClearCameraAndLandInPlayerRow() {
    for hardware in [true, false] {
        let layout = IslandLayout(cutoutWidth: hardware ? 185 : 0, menuBarHeight: 32, hasHardwareNotch: hardware)
        let width = layout.compactSize.width
        let compact = PlayerGeometry(layout: layout, width: width, expanded: false, tabs: true)
        let wing = (width - layout.cutoutWidth) / 2
        #expect(compact.coverOrigin.x + PlayerGeometry.cover * compact.scale <= wing)
        #expect(compact.barsCenter.x - 10.5 >= width - wing)
        #expect(compact.coverOrigin.y + PlayerGeometry.compactCover / 2 == compact.barsCenter.y)
        for tabs in [true, false] {
            let open = layout.fittedSize(nil, singleJob: !tabs)
            let geometry = PlayerGeometry(layout: layout, width: open.width, expanded: true, tabs: tabs)
            #expect(geometry.coverOrigin.x == IslandLayout.paneInset)
            #expect(geometry.coverOrigin.y == layout.headerHeight + IslandLayout.paneTopGap + (tabs ? IslandLayout.tabHeight + IslandLayout.tabGap : 0))
            #expect(geometry.coverOrigin.y + PlayerGeometry.cover / 2 == geometry.barsCenter.y)
            #expect(geometry.barsCenter.x == open.width - IslandLayout.paneInset - PlayerGeometry.menuWidth / 2)
        }
    }
}

@Test @MainActor func clicksAndDragsAreLimitedToTheFeaturesThatNeedThem() throws {
    let suite = "BrimPointer.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    preferences.openWhenIdle = false
    preferences.showFiles = false
    preferences.showOnExternal = true
    let island = NotchController()
    let media = MediaService(defaults: defaults)
    defer { island.stop(); media.stop() }
    island.previewPointer = CGPoint(x: -9999, y: -9999)
    func configure() { island.start(preferences: preferences, status: SystemStatus(), media: media) }
    configure()
    #expect(island.globalMouseEvents.isEmpty)
    guard island.panel != nil else { return }
    preferences.openWhenIdle = true
    configure()
    #expect(island.globalMouseEvents == [.leftMouseDown])
    island.setExpanded(true)
    #expect(island.globalMouseEvents.contains(.rightMouseDown))
    #expect(island.globalMouseEvents.contains(.mouseMoved))
    #expect(!island.globalMouseEvents.contains(.leftMouseDragged))
    island.setExpanded(false)
    #expect(island.globalMouseEvents == [.leftMouseDown])
    preferences.showFiles = true
    configure()
    let dragEvents: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
    #expect(island.globalMouseEvents == dragEvents)
    island.setExpanded(true)
    #expect(island.globalMouseEvents == dragEvents.union([.rightMouseDown, .mouseMoved]))
    preferences.showFiles = false
    configure()
    #expect(island.globalMouseEvents == [.leftMouseDown, .leftMouseUp, .rightMouseDown, .mouseMoved])
    preferences.showFiles = true
    configure()
    island.setExpanded(false)
    #expect(island.globalMouseEvents == dragEvents)
    island.setPresentationMode(true)
    #expect(island.globalMouseEvents.isEmpty)
    island.setPresentationMode(false)
    #expect(island.globalMouseEvents.contains(.leftMouseDragged))
    island.stop()
    #expect(island.globalMouseEvents.isEmpty)
}

@Test @MainActor func coldOpeningSupportsImmediateReversalAndReleasesHiddenContent() async throws {
    _ = NSApplication.shared
    guard !NSScreen.screens.isEmpty else { return }
    let suite = "BrimEntrance.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    preferences.showOnExternal = true
    preferences.bluetoothBatteries = false
    preferences.openWhenIdle = true
    let island = NotchController()
    let media = MediaService(defaults: defaults)
    defer { island.stop(); media.stop() }
    island.previewPointer = CGPoint(x: -9999, y: -9999)
    island.start(preferences: preferences, status: SystemStatus(), media: media)
    let panel = try #require(island.panel)
    let frame = panel.frame
    island.setExpanded(true)
    let content = try #require(panel.contentView)
    #expect(island.expanded && panel.isVisible && island.paneMounted)
    #expect(panel.ignoresMouseEvents)
    #expect(content is NSHostingView<IslandView>)
    #expect(content.frame.size == frame.size)
    island.setExpanded(false)
    island.setExpanded(true)
    try await Task.sleep(for: .milliseconds(520))
    #expect(panel.contentView === content)
    #expect(island.expanded && island.paneMounted && panel.isVisible)
    #expect(panel.frame == frame)
    island.setExpanded(false)
    try await Task.sleep(for: .milliseconds(750))
    #expect(!island.paneMounted && !island.tracksPointerContinuously && !panel.isVisible)
    if !ProcessInfo.processInfo.isLowPowerModeEnabled {
        #expect(island.preparingOverview)
    }
    #expect(panel.contentView === content)
    island.discardIdleSurface()
    #expect(panel.contentView == nil && !panel.isVisible)
    #expect(!island.paneMounted && !island.preparingOverview)
    island.setExpanded(true)
    panel.contentView?.layoutSubtreeIfNeeded()
    #expect(island.expanded && island.paneMounted && !island.preparingOverview)
    #expect(panel.contentView !== content && panel.isVisible && panel.frame == frame)
    #expect(island.displayedTab == .music)
}

@Test @MainActor func leavingDuringDwellDoesNotOpenOrRetainTheOverview() async throws {
    _ = NSApplication.shared
    guard !NSScreen.screens.isEmpty else { return }
    let suite = "BrimDwell.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    preferences.showOnExternal = true
    preferences.bluetoothBatteries = false
    preferences.openWhenIdle = true
    let island = NotchController()
    let media = MediaService(defaults: defaults)
    defer { island.stop(); media.stop() }
    island.previewPointer = CGPoint(x: -9999, y: -9999)
    island.start(preferences: preferences, status: SystemStatus(), media: media)
    let screen = try #require(island.displayFrame)
    let region = island.layout.idleHoverFrame(on: screen)
    island.previewPointer = CGPoint(x: region.midX, y: region.midY)
    island.updateInteraction()
    try await Task.sleep(for: .milliseconds(210))
    island.previewPointer = CGPoint(x: screen.midX, y: screen.midY)
    island.updateInteraction()
    try await Task.sleep(for: .milliseconds(200))
    #expect(!island.preparingOverview && !island.expanded && !island.paneMounted)
    #expect(island.panel?.isVisible == false)
    #expect(island.ignoresMouseEvents && !island.tracksPointerContinuously)
}

@Test @MainActor func islandNotificationsStopAndRestartWithoutDuplicatingMenuEvents() {
    // Synthetic menu closes must not collapse islands in parallel tests.
    let menuCenter = NotificationCenter()
    let events = IslandNotifications()
    var deltas: [Int] = []
    func start() {
        events.start(menuCenter: menuCenter) { event in
            if case .menuDepthChanged(let delta) = event { deltas.append(delta) }
        }
    }
    start()
    start()
    menuCenter.post(name: NSMenu.didBeginTrackingNotification, object: nil)
    events.stop()
    menuCenter.post(name: NSMenu.didEndTrackingNotification, object: nil)
    start()
    menuCenter.post(name: NSMenu.didEndTrackingNotification, object: nil)
    events.stop()
    #expect(deltas == [1, -1])
}

@Test @MainActor func closingDuringTabTransitionDiscardsTheOldTarget() async throws {
    let pane = IslandPaneState()
    pane.setExpanded(true)
    pane.show(.clipboard, animated: true)
    pane.show(.timer)
    pane.setExpanded(false)
    pane.setExpanded(true)
    try await Task.sleep(for: .milliseconds(650))
    #expect(pane.mounted && pane.displayed == .timer && pane.opacity == 1)
}

@Test @MainActor func pendingToolsAreLatestOnlyAndExpireWhileAway() throws {
    let queue = IslandToolRequests()
    defer { queue.cancel() }
    func submit(_ tool: ToolShortcuts.Tool, keyboard: Bool = false) {
        queue.submit(tool, fromKeyboard: keyboard, now: 10) { Issue.record("Superseded delivery") }
    }
    submit(.clock)
    submit(.files, keyboard: true)
    #expect(queue.take(hasPanel: true, availability: .locked, now: 11) == nil)
    #expect(queue.take(hasPanel: true, availability: .desktopMoving, now: 12) == nil)
    let request = try #require(queue.take(hasPanel: true, availability: .ready, now: 14))
    #expect(request.tool == .files && request.fromKeyboard)
    #expect(queue.take(hasPanel: true, availability: .ready, now: 14) == nil)
    submit(.nowPlaying)
    #expect(queue.take(hasPanel: true, availability: .ready, now: 15) == nil)
    submit(.transfers)
    #expect(queue.take(hasPanel: false, availability: .ready, now: 11) == nil)
    #expect(queue.take(hasPanel: true, availability: .ready, now: 12) == nil)
    submit(.island)
    #expect(queue.take(hasPanel: true, availability: .hiddenByUser, now: 11) == nil)
    #expect(queue.take(hasPanel: true, availability: .ready, now: 12) == nil)
}

@Test @MainActor func detachedPaneCannotFinishAnEarlierCrossfade() async throws {
    let pane = IslandPaneState()
    pane.setExpanded(true)
    pane.show(.clipboard, animated: true)
    pane.setExpanded(false)
    pane.reset(to: .timer)
    #expect(!pane.mounted && pane.opacity == 1 && pane.displayed == .timer)
    pane.setExpanded(true)
    try await Task.sleep(for: .milliseconds(120))
    #expect(pane.mounted && pane.displayed == .timer && pane.opacity == 1)
}

@Test @MainActor func oldStatusCannotShowFeedbackAfterReplacementOrStop() throws {
    let suite = "BrimStatus.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    preferences.systemChanges = true
    preferences.smallNotices = true
    preferences.bluetoothBatteries = false
    let island = NotchController()
    let media = MediaService(defaults: defaults)
    let old = SystemStatus(), current = SystemStatus()
    let output = AudioOutput(id: 1, name: "Display", transport: 0)
    island.start(preferences: preferences, status: old, media: media)
    island.start(preferences: preferences, status: current, media: media)
    old.onOutputChange(output)
    #expect(island.hud == nil)
    current.onOutputChange(output)
    #expect(island.hud != nil)
    island.stop()
    current.onOutputChange(output)
    #expect(island.hud == nil && !island.hudExpiry.pending)
}

@Test @MainActor func hiddenContentReleaseCanBeCancelledOrRearmedFromACallback() {
    let eviction = HiddenContentRelease()
    var seen: [Int] = []
    eviction.schedule(after: .seconds(60)) { seen.append(0) }
    eviction.cancel()
    eviction.releaseNow()
    #expect(seen.isEmpty && !eviction.pending)

    eviction.schedule(after: .seconds(60)) {
        seen.append(1)
        eviction.schedule(after: .seconds(60)) { seen.append(2) }
    }
    eviction.releaseNow()
    #expect(seen == [1] && eviction.pending)
    eviction.releaseNow()
    eviction.releaseNow()
    #expect(seen == [1, 2] && !eviction.pending)
}

@Test @MainActor func openingBeforePreparationNeverReplacesTheLiveHost() async throws {
    _ = NSApplication.shared
    guard !NSScreen.screens.isEmpty else { return }
    let suite = "BrimEarlyOpening.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    preferences.showOnExternal = true
    preferences.bluetoothBatteries = false
    let island = NotchController()
    let media = MediaService(defaults: defaults)
    defer { island.stop(); media.stop() }
    island.previewPointer = CGPoint(x: -9999, y: -9999)
    island.start(preferences: preferences, status: SystemStatus(), media: media)
    island.prepareFirstOpening { Issue.record("Preparation survived first opening"); return true }
    island.setExpanded(true)
    let view = try #require(island.panel?.contentView)
    try await Task.sleep(for: .milliseconds(350))
    #expect(island.panel?.contentView === view && island.paneMounted && island.expanded)
    island.rebuild()
    #expect(!island.paneMounted && !island.expanded && island.panel?.isVisible == false)
}

@Test @MainActor func openPointerHitsFollowImmediateGeometryAndVisibilityChanges() throws {
    _ = NSApplication.shared
    guard !NSScreen.screens.isEmpty else { return }
    let suite = "BrimHits.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    preferences.showOnExternal = true
    preferences.notchEnabled = true
    preferences.openWhenIdle = false
    preferences.bluetoothBatteries = false
    let island = NotchController()
    let media = MediaService(defaults: defaults)
    defer { island.stop(); media.stop() }
    island.previewPointer = CGPoint(x: -9999, y: -9999)
    island.start(preferences: preferences, status: SystemStatus(), media: media)
    island.selectedTab = .transfers
    island.setExpanded(true)
    island.receivePaneHeight(170)
    let frame = try #require(island.surfaceFrame)
    let low = CGPoint(x: frame.midX, y: frame.minY + 10)
    let side = CGPoint(x: frame.maxX - 10, y: frame.maxY - 40)
    #expect(island.containsPointer(low))
    #expect(island.containsPointer(side))
    island.receivePaneHeight(60)
    #expect(!island.containsPointer(low))
    #expect(island.containsPointer(side))
    island.transfers.beginAirDropSend(count: 1)
    #expect(!island.containsPointer(side))
    island.transfers.cancelAirDropSend()
    #expect(island.containsPointer(side))
    island.suspended = true
    #expect(!island.containsPointer(side))
    island.suspended = false
    #expect(island.containsPointer(side))
    island.setExpanded(false)
    #expect(!island.containsPointer(side))
}

@Test @MainActor func onlyLightweightIdleSurfacesReceiveLongerRetention() {
    #expect(IslandWindowHost.retention(unusedLaunch: true, keepsOverview: false, lowPower: false) == .seconds(120))
    #expect(IslandWindowHost.retention(unusedLaunch: false, keepsOverview: true, lowPower: false) == .seconds(180))
    #expect(IslandWindowHost.retention(unusedLaunch: false, keepsOverview: false, lowPower: false) == .seconds(15))
    #expect(IslandWindowHost.retention(unusedLaunch: false, keepsOverview: true, lowPower: true) == .seconds(15))
}
