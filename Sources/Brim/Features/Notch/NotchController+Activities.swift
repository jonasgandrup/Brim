import Foundation
import Observation

/// Observation callbacks and delayed exits belong to one run of the island.
@MainActor @Observable final class IslandActivityLifecycle {
    var dismissal = ActivityDismissal()
    var mediaVisible = false
    @ObservationIgnored var observationGeneration = 0
    @ObservationIgnored var observingActivity = false
    @ObservationIgnored var heldOpen = false
    @ObservationIgnored var lastMediaInput: MediaVisibilityInput?
    @ObservationIgnored var mediaExitTask: Task<Void, Never>?

    func stop() {
        observationGeneration += 1
        observingActivity = false
        heldOpen = false
        mediaExitTask?.cancel()
        mediaExitTask = nil
        mediaVisible = false
        lastMediaInput = nil
        dismissal.reset()
    }
}

extension NotchController {
    func startObservingActivities() {
        syncMediaVisibility()
        guard !activityLifecycle.observingActivity else { return }
        activityLifecycle.observingActivity = true
        observeActivity()
    }

    func refreshDismissal() {
        guard activitiesDismissed else { return }
        var updated = activityLifecycle.dismissal
        updated.update(activityIdentities)
        if updated != activityLifecycle.dismissal { activityLifecycle.dismissal = updated }
    }

    var activityIdentities: Set<ActivityIdentity> {
        var kinds: Set<ActivityIdentity> = []
        if mediaVisible, let source = media?.source { kinds.insert(.media(source)) }
        if countdown.active { kinds.insert(.timer) }
        if clock.stopwatch.running { kinds.insert(.stopwatch) }
        if clock.ringing { kinds.insert(.alarm) }
        for id in transfers.runIDs { kinds.insert(.job(id)) }
        for id in activities.runIDs { kinds.insert(.job(id)) }
        if media?.sleepTimer.schedule != nil { kinds.insert(.sleep) }
        if shelfHasFiles { kinds.insert(.files) }
        if clipboardHasPins { kinds.insert(.clipboard) }
        return kinds
    }

    // MARK: Compact activities

    private var mediaStepsAside: Bool { media?.stepsAside(forFrontApp: frontApp) == true }
    /// Media hidden only because its own app is in front. The bare notch stays a hover or click away from it.
    var mediaHiddenForItsApp: Bool { preferences?.mediaEnabled == true && media?.playing == true && mediaStepsAside }
    var compactActivities: CompactActivities {
        CompactActivities(media: mediaVisible, countdown: countdown.active, stopwatch: clock.stopwatch.running,
                          alarm: clock.ringing, transfers: transfers.hasRunning || !activities.runIDs.isEmpty,
                          files: shelfHasFiles, clipboard: clipboardHasPins, sleep: media?.sleepTimer.schedule != nil,
                          dragging: fileDragActive, selection: selectedTab)
    }
    var transferProgress: Double? {
        let downloads = transfers.running
        let scripts = activities.running
        if downloads.isEmpty { return activities.combinedProgress }
        if scripts.isEmpty { return TransferScan.combinedFraction(downloads) }
        guard let files = TransferScan.combinedFraction(downloads), let jobs = activities.combinedProgress else { return nil }
        return (files * Double(downloads.count) + jobs * Double(scripts.count)) / Double(downloads.count + scripts.count)
    }
    var compactTab: IslandTab { compactActivities.primary?.tab ?? .music }
    var activityBubble: CompactActivities.Bubble? {
        guard presentation == .compact, hud == nil else { return nil }
        return compactActivities.bubble
    }
    var showsActivityBubble: Bool { activityBubble != nil }
    var bubbleFrame: CGRect? {
        guard showsActivityBubble, let displayFrame else { return nil }
        return layout.bubbleFrame(on: displayFrame)
    }
    /// A small swell under the pointer says the compact island can be clicked.
    var hoverSwell: Bool { pointerInside && !expanded && presentation == .compact }
    /// Whether a section is offered. The first one is the island's home and always is; whatever is running
    /// stays reachable even with its section off, so a timer you started can still be stopped.
    func shows(_ tab: IslandTab) -> Bool {
        return switch tab {
        case .music: true
        case .files: preferences?.showFiles != false
        case .clipboard: preferences?.showClipboard != false
        case .timer: countdown.active || clock.active || clock.alarmDate != nil || preferences?.showClock != false
        case .transfers: transfers.hasRunning || !activities.runIDs.isEmpty || preferences?.liveTransfers == true || selectedTab == .transfers
        }
    }
    var visibleTabs: [IslandTab] {
        [.music, .files, .clipboard, .timer, .transfers].filter(shows)
    }
    /// Shelf files and clipboard pins are kept while their section is off, just not shown.
    var shelfHasFiles: Bool { shows(.files) && !shelf.files.isEmpty }
    var clipboardHasPins: Bool { shows(.clipboard) && !clipboard.pins.isEmpty }
    /// What a plain open shows: the activity under the pointer, otherwise whatever is happening now.
    func contextTab(at location: CGPoint? = nil) -> IslandTab {
        if let location, let frame = bubbleFrame, IslandHitRegion.containsBubble(location, frame: frame),
           let bubble = activityBubble { return bubble.tab }
        return compactTab
    }
    /// Opens the island at what's happening now, rather than wherever it was last left.
    func openInContext() {
        guard !presentationMode else { return }
        if !expanded { selectActivity(contextTab()) }
        openFromMenu()
    }
    func openCompactActivity(_ tab: IslandTab) {
        guard !presentationMode, !recentlyForceClicked else { return }
        selectActivity(tab); openFromMenu()
    }
    /// The clock can have been left on a different mode while the timer kept running.
    func selectActivity(_ tab: IslandTab) {
        if tab == .timer {
            if clock.ringing { clock.mode = .alarm }
            else if countdown.active { clock.mode = countdown.focus == nil ? .timer : .focus }
            else if clock.stopwatch.running { clock.mode = .stopwatch }
        }
        selectedTab = tab
    }

    private func observeActivity() {
        let generation = activityLifecycle.observationGeneration
        withObservationTracking {
            _ = preferences?.mediaEnabled
            _ = media?.playing
            // The foreground app can only displace a real media session.
            // Keep the source observed so starting playback re-arms this read.
            if media?.source != nil { _ = frontApp }
            _ = media?.sleepTimer.schedule
            _ = media?.holdingScrubber
            _ = shelf.files
            _ = shelf.systemUIActive
            _ = clipboard.pins
            _ = transfers.runIDs
            _ = activities.runIDs
            _ = countdown.state
            _ = clock.stopwatch.running
            _ = clock.ringing
            _ = hud
            _ = feedback
            _ = preferences?.chargingFeedback
            _ = preferences?.chargeTarget
            _ = preferences?.lowBatteryAlert
            _ = preferences?.openWhenIdle
            _ = preferences?.showFiles
            _ = preferences?.showClipboard
            _ = preferences?.showClock
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.activityLifecycle.observingActivity, self.activityLifecycle.observationGeneration == generation else { return }
                if let status = self.status { self.receivePower(PowerSample(percent: status.battery, externalPower: status.externalPower)) }
                self.syncMediaVisibility()
                self.refreshDismissal()
                // An activity appearing under a still pointer isn't the pointer coming to rest on it.
                self.updateInteraction(scheduleHover: false)
                // Closing Quick Look or a share sheet hands the island back, as does a seek once it lands: both held it
                // open after the pointer left. Anything else that changes (a notice arriving, a download ticking along)
                // must not cut short an island that was opened on purpose.
                let held = self.shelf.systemUIActive || self.media?.holdingScrubber == true
                if self.activityLifecycle.heldOpen && !held && self.expanded && !self.pointerInside { self.collapseAfterDelay() }
                self.activityLifecycle.heldOpen = held
                self.observeActivity()
            }
        }
    }
    private func syncMediaVisibility() {
        let input = MediaVisibilityInput(enabled: preferences?.mediaEnabled == true, playing: media?.playing == true, hasSource: media?.source != nil, stepsAside: mediaStepsAside)
        guard input != activityLifecycle.lastMediaInput else { return }
        activityLifecycle.lastMediaInput = input
        activityLifecycle.mediaExitTask?.cancel()
        guard input.eligible else { mediaVisible = false; return }
        if input.playing { mediaVisible = true; return }
        guard mediaVisible else { return }
        // Pausing settles the bars into dots and the island folds away a few seconds later, so a track change or a
        // stream catching up, which stop for a moment, never fold it away and back.
        activityLifecycle.mediaExitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            // Nothing left showing ends a swipe-away, as it would for anything else that stops.
            self.mediaVisible = false; self.refreshDismissal(); self.updateInteraction(scheduleHover: false)
        }
    }
}
