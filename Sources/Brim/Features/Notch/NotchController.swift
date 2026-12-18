import SwiftUI
import AppKit
import Observation
import CoreAudio

@MainActor @Observable
final class NotchController {
    /// Every path that collapses the island ends a keyboard session, so no key stays captured.
    var expanded = false {
        didSet {
            if !expanded { keys.stop(); clearFeedback() }
            guard expanded != oldValue else { return }
            paneUnmountTask?.cancel()
            if expanded { if !paneMounted { paneMounted = true; paneMountedAt = ProcessInfo.processInfo.systemUptime } } else {
                // Keep the content through the closing animation, then let it go.
                paneUnmountTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(600))
                    guard !Task.isCancelled, let self, !self.expanded else { return }
                    self.paneMounted = false
                }
            }
        }
    }
    /// Whether the open island's content is laid out. Only while open or closing: hidden, a pane would keep redrawing
    /// its live parts (a timer's ring, a clock) every second for nobody.
    private(set) var paneMounted = false
    @ObservationIgnored private var paneUnmountTask: Task<Void, Never>?
    @ObservationIgnored private var paneMountedAt: TimeInterval = -.infinity
    let shelf = FileShelf()
    var selectedTab: IslandTab = .music { didSet { if oldValue != selectedTab { transitionPane() } } }
    private(set) var displayedTab: IslandTab = .music
    private(set) var paneOpacity = 1.0
    private(set) var surfaceReveal = 1.0
    var systemMenuDepth = 0
    private var paneTask: Task<Void, Never>?
    private func transitionPane() {
        paneTask?.cancel()
        guard expanded, !tuckedAway, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            displayedTab = selectedTab; paneOpacity = 1; return
        }
        withAnimation(.easeOut(duration: 0.07)) { paneOpacity = 0 }
        paneTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled, let self else { return }
            self.displayedTab = self.selectedTab
            withAnimation(.easeOut(duration: 0.12)) { self.paneOpacity = 1 }
        }
    }
    var shelfSelected: Bool {
        get { selectedTab == .files }
        set { selectedTab = newValue ? .files : .music }
    }
    let clipboard = ClipboardShelf()
    let countdown = IslandTimer(defaults: AppEnvironment.persistentDefaults)
    let clock = ClockTools()
    let calendar = CalendarPeek()
    let transfers = TransferTracker()
    let activities = ScriptActivities()
    private let moments = SystemMoments()
    let bluetooth = BluetoothBatteries()
    var powerFeedback = PowerFeedbackTracker()
    var dropTargeted = false
    /// Whether the drag over the island carries files (which can go to the shelf or AirDrop) or clipboard content.
    var dropIsFiles = false
    var dropZone = DropZone.shelf
    /// Whether this Mac has AirDrop at all, which doesn't change while Brim runs. Asked once: the island reads it on every
    /// redraw and through every moment of a drag.
    private static let hasAirDrop = NSSharingService(named: .sendViaAirDrop) != nil
    var airDropAvailable: Bool { Self.hasAirDrop }
    var fileDragActive = false
    var dragPollTimer: Timer?
    var dragStartChangeCount = 0

    // MARK: Feedback

    var feedback: IslandFeedback?
    @ObservationIgnored var feedbackTask: Task<Void, Never>?
    @ObservationIgnored var screenshotTask: Task<Void, Never>?
    var hud: IslandHUD?
    var hudTask: Task<Void, Never>?

    private let screenshots = ScreenshotWatcher()
    private(set) var layout = IslandLayout(cutoutWidth: 190, menuBarHeight: 32, hasHardwareNotch: true)
    private(set) var panel: NSPanel?
    private(set) var displayFrame: CGRect?
    private var idleHideTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    private var hoverTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var keyMonitor: Any?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    @ObservationIgnored private var sensor: PointerSensor?
    @ObservationIgnored private var edge: PointerEdge?
    /// Follows the mouse everywhere, but only while it's on the island or the island is open or stepping aside.
    @ObservationIgnored private var pointerWatch: Any?
    private var pressureMonitor: Any?
    private var observationGeneration = 0
    private var observingActivity = false
    @ObservationIgnored private var systemUIWasActive = false
    @ObservationIgnored private var scrubberWasHeld = false
    /// Hands the keys borrowed for a keyboard session back, even if the island stays open under a resting pointer.
    @ObservationIgnored var keyRelease: Task<Void, Never>?
    private(set) var preferences: Preferences?
    private(set) var status: SystemStatus?
    private(set) var media: MediaService?
    /// Whether media holds the compact island now. The smoke test sets it to preview playing and paused.
    var mediaVisible = false
    /// The app in front, so its own Now Playing can step aside. Brim counts too: its windows don't show the player.
    var frontApp: String?
    private var dismissal = ActivityDismissal()
    var activitiesDismissed: Bool { dismissal.active }
    private var activityKinds: Set<String> {
        var kinds: Set<String> = []
        if mediaVisible, let source = media?.source { kinds.insert("media:" + source) }
        if countdown.active { kinds.insert("timer") }
        if clock.stopwatch.running { kinds.insert("stopwatch") }
        if clock.ringing { kinds.insert("alarm") }
        if transfers.hasRunning || !activities.running.isEmpty { kinds.insert("transfers") }
        if media?.sleepTimer.schedule != nil { kinds.insert("sleep") }
        if shelfHasFiles { kinds.insert("files") }
        if clipboardHasPins { kinds.insert("clipboard") }
        return kinds
    }
    func dismissActivities() {
        hoverTask?.cancel(); hoverTask = nil
        hudTask?.cancel(); hud = nil
        dismissal.dismiss(activityKinds)
        updateInteraction(scheduleHover: false)
    }
    func clickOpensApp(_ tab: IslandTab) -> Bool {
        hud == nil && compactActivities.primary == .media && IslandClick.opensApp(tab: tab, hoverOpensIsland: preferences?.hoverToExpand == true, hasPlayer: media?.source != nil)
    }
    func clickCompactActivity(_ tab: IslandTab) {
        guard clickOpensApp(tab) else { openCompactActivity(tab); return }
        guard !presentationMode, !recentlyForceClicked else { return }
        hoverTask?.cancel(); hoverTask = nil
        media?.openPlayer()
    }
    /// What the open island's contents measure. Nil until they've been laid out, which means the full island.
    private(set) var paneHeight: CGFloat?
    private var paneResizedAt: TimeInterval = -.infinity
    /// Drop zones fill whatever room there is, so they're the one thing with no height of their own.
    var paneFitsContent: Bool { !(dropTargeted && dropIsFiles && airDropAvailable) }
    func receivePaneHeight(_ height: CGFloat) {
        // Unmounting the content after a collapse mustn't teach the next opening a height of zero.
        guard expanded, height.isFinite, height > 0 else { return }
        guard paneHeight.map({ abs($0 - height) > 0.5 }) ?? true else { return }
        paneHeight = height
        // Content that has just been laid out for opening is taking its size, not changing it under the pointer.
        let now = ProcessInfo.processInfo.systemUptime
        if now - paneMountedAt > 0.15 { paneResizedAt = now }
        updateInteraction(scheduleHover: false)
    }
    /// True while the pointer is reaching for a menu or status icon under the compact island.
    private(set) var wingsAside = false
    /// Read as the pointer arrives over a wing and kept until it leaves, so moving around there asks nothing further.
    @ObservationIgnored private var coveredByWings: [ClosedRange<CGFloat>]?
    var menuBarItemsReader: @MainActor (CGRect) -> [ClosedRange<CGFloat>] = { MenuBarClearance.itemSpans(on: $0) }
    private var lastMediaInput: MediaVisibilityInput?
    private var mediaExitTask: Task<Void, Never>?
    var onOpenSettings: () -> Void = {}
    /// Checked on every mouse move anywhere, so it's only written when it changes: each write redraws the island.
    var pointerInside = false
    @ObservationIgnored private var hoverIntent = HoverIntent()
    /// Replaces the real pointer location while the smoke test drives the island.
    var previewPointer: CGPoint?
    var suspended = false
#if DEBUG
    var smoke = NotchSmokeChecks()
#endif

    // MARK: Presentation mode

    /// Hidden from the menu bar (Hide Island).
    private(set) var manualPresentation = false
    var presentationMode: Bool { manualPresentation }
    func setPresentationMode(_ enabled: Bool) {
        guard enabled != manualPresentation else { return }
        manualPresentation = enabled
        presentationChanged()
    }
    private func presentationChanged() {
        toolOpenTask?.cancel(); pendingTool = nil
        hoverTask?.cancel(); hoverTask = nil
        collapseTask?.cancel()
        if presentationMode {
            expanded = false
            pointerInside = false
            hudTask?.cancel(); hud = nil
            paneTask?.cancel(); displayedTab = selectedTab; paneOpacity = 1
        }
        updateInteraction(scheduleHover: false)
    }

    // MARK: Compact activities

    private var mediaStepsAside: Bool { media?.stepsAside(forFrontApp: frontApp) == true }
    /// Media hidden only because its own app is in front. The bare notch stays a hover or click away from it.
    private var mediaHiddenForItsApp: Bool { preferences?.mediaEnabled == true && media?.playing == true && mediaStepsAside }
    var compactActivities: CompactActivities {
        CompactActivities(media: mediaVisible, countdown: countdown.active, stopwatch: clock.stopwatch.running,
                          alarm: clock.ringing, transfers: transfers.hasRunning || !activities.running.isEmpty,
                          files: shelfHasFiles, clipboard: clipboardHasPins, sleep: media?.sleepTimer.schedule != nil,
                          dragging: fileDragActive, selection: selectedTab)
    }
    var transferProgress: Double? {
        transfers.hasRunning ? TransferScan.combinedFraction(transfers.running) : activities.combinedProgress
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
        case .transfers: transfers.hasRunning || !activities.running.isEmpty || preferences?.liveTransfers == true || selectedTab == .transfers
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

    // MARK: Desktop transitions

    private(set) var transitionPhase = DesktopTransitionPhase.settled
    var tuckedAway: Bool { transitionPhase == .tucked }
    var preparingAfterTransition: Bool { transitionPhase == .preparing }
    /// True while tucked or before growing back out: the island must stay out of the way.
    var transitioning: Bool { transitionPhase == .tucked || transitionPhase == .preparing }
    /// Tucking in animates as usual; coming back is the reveal spring alone.
    var surfaceAnimationsSuppressed: Bool { transitionPhase == .preparing || transitionPhase == .revealing }
    private var awayReasons: Set<IslandAwayReason> = []
    private let desktopMotion = DesktopMotionMonitor()
    private var restoreTask: Task<Void, Never>?
    private var lastScreenPreferences: [Bool]?
    var panelFrame: CGRect? { panel?.frame }
    #if DEBUG
    var transitionDiagnostics: [String: Bool] {
        ["switcher": awayReasons.contains(.switcher), "desktopMoving": awayReasons.contains(.desktopMoving), "feelsTrackpad": desktopMotion.listening,
         "tucked": tuckedAway, "suspended": suspended, "panelVisible": panel?.isVisible ?? false]
    }
    #endif
    var presentation: IslandPresentation {
        if suspended || transitioning || presentationMode { return .hidden }
        if wingsAside && !expanded { return .hidden }
        return .resolve(expanded: expanded, activities: compactActivities,
                        hasFeedback: hud != nil || feedback != nil, dismissed: dismissal.active)
    }
    /// Feedback that's only words: pictures and accessory cards still get the full island.
    var showsNotice: Bool {
        guard expanded, case .notice = feedback?.content else { return false }
        return true
    }
    var surfaceFrame: CGRect? {
        guard presentation != .hidden, let displayFrame else { return nil }
        return layout.frame(on: displayFrame, expanded: expanded, notice: showsNotice, paneHeight: paneHeight)
    }
    var ignoresMouseEvents: Bool { panel?.ignoresMouseEvents ?? true }

    // State used by the input and events extensions, which can't hold stored properties themselves.
    var swipeTravel: CGFloat = 0
    var swipeFired = false
    var pressureStage = 0
    var forceClickedAt: TimeInterval = -.infinity
    /// Opened from the keyboard, the island takes ←, →, Return, Space and Escape until it closes, without
    /// activating Brim or taking focus from the app you're in.
    let keys = IslandKeys()
    private var panelKeyObserver: NSObjectProtocol?
    var toolOpenTask: Task<Void, Never>?
    /// A tool asked for while the island was away (tucked into the camera, or the Mac locked), opened when it's back.
    @ObservationIgnored var pendingTool: (tool: ToolShortcuts.Tool, fromKeyboard: Bool, at: TimeInterval)?

    // MARK: Lifecycle

    func start(preferences: Preferences, status: SystemStatus, media: MediaService, onOpenSettings: @escaping () -> Void = {}) {
        self.preferences = preferences; self.status = status; self.media = media; self.onOpenSettings = onOpenSettings
        status.onPowerSample = { [weak self] sample in self?.receivePower(sample) }
        receivePower(PowerSample(percent: status.battery, externalPower: status.externalPower))
        configureCallbacks()
        if observers.isEmpty { installObservers() }
        let screenPreferences = [preferences.showOnExternal, preferences.followActiveDisplay]
        if panel == nil || lastScreenPreferences != screenPreferences { rebuild() }
        lastScreenPreferences = screenPreferences
        desktopMotion.start { [weak self] moving in self?.setAway(.desktopMoving, moving) }
        if preferences.calendarPreview { calendar.start() } else { calendar.stop() }
        shelf.actions.transfers = transfers
        if preferences.liveTransfers { transfers.start() } else { transfers.stop() }
        if preferences.screenshotShelf && shows(.files) {
            screenshots.start()
        } else {
            screenshots.stop()
            cancelScreenshot()
        }
        if preferences.bluetoothBatteries { bluetooth.start() } else { bluetooth.stop() }
        if preferences.systemChanges { moments.start { [weak self] moment in self?.receive(moment) } } else { moments.stop() }
        configureShelfPersistence(preferences.keepShelf)
        syncMediaVisibility()
        if !observingActivity { observingActivity = true; observeActivity() }
        updateInteraction(scheduleHover: false)
    }
    private func configureCallbacks() {
        clock.onAlarm = { [weak self] in
            guard let self else { return }
            self.selectedTab = .timer
            self.haptic(.finish)
            self.showFeedback(String(localized: "Alarm"), symbol: "alarm.fill", tint: .orange)
        }
        countdown.onFinish = { [weak self] in
            guard let self else { return }
            let focus = self.countdown.focus
            self.selectedTab = .timer
            self.clock.mode = focus == nil ? .timer : .focus
            self.haptic(.finish)
            self.showFeedback(self.countdown.finishedTitle, symbol: focus == nil ? "timer" : "brain.head.profile",
                              tint: focus.map { $0.phase == .focus ? Color.red : .green } ?? .orange)
            if AppEnvironment.allowsAlerts {
                if let sound = NSSound(named: focus == nil ? "Glass" : "Hero") { sound.play() } else { NSSound.beep() }
            }
        }
        screenshots.onScreenshot = { [weak self] url in self?.receiveScreenshot(url) }
        calendar.onSoon = { [weak self] event in
            let action = event.meetingURL.map { (title: String(localized: "Join"), url: $0) }
            self?.showFeedback(String(localized: "\(event.title) · \(event.relative(at: Date()))"), symbol: "calendar", tint: .red, content: .notice(action), seconds: action == nil ? 5 : 8)
        }
        transfers.onFinished = { [weak self] activity in self?.transferFinished(activity) }
        bluetooth.onConnected = { [weak self] device in self?.deviceConnected(device) }
        status?.onOutputChange = { [weak self] output in self?.outputChanged(output) }
        activities.onFinish = { [weak self] activity in
            self?.haptic(.finish)
            self?.showFeedback(activity.title, symbol: "checkmark.circle.fill", tint: .green, seconds: 2.5)
        }
    }
    private func installObservers() {
        for (name, delta) in [(NSMenu.didBeginTrackingNotification, 1), (NSMenu.didEndTrackingNotification, -1)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.systemMenuDepth = max(0, self.systemMenuDepth + delta)
                    self.collapseTask?.cancel()
                    if self.systemMenuDepth == 0 {
                        self.updateInteraction(scheduleHover: false)
                        if self.expanded && !self.pointerInside { self.collapseAfterDelay() }
                    }
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rebuild() }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // A slide that came from the trackpad is over; the island grows back out once it settles.
            // One from the keyboard or the Dock gives no warning, so an open island just closes.
            Task { @MainActor in
                guard let self else { return }
                self.desktopMotion.spaceDidChange()
                guard !self.transitioning else { return }
                if self.expanded && self.previewPointer == nil { self.setExpanded(false) }
                self.followActiveDisplayIfNeeded()
            }
        })
        frontApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        observers.append(workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundle = activated?.bundleIdentifier
            Task { @MainActor in self?.frontApp = bundle }
            guard activated?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            Task { @MainActor in
                guard let self, !self.transitioning else { return }
                // Switching apps must not retract/recreate the camera cover.
                if self.expanded && self.previewPointer == nil { self.setExpanded(false) }
                self.followActiveDisplayIfNeeded()
            }
        })
        // Cosmetic visibility only; loginwindow remains responsible for security.
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            observers.append(DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] note in
                let locked = note.name.rawValue.hasSuffix("IsLocked")
                Task { @MainActor in
                    self?.suspended = locked
                    if locked {
                        self?.clearFeedback()
                        self?.hudTask?.cancel(); self?.hud = nil
                        self?.setExpanded(false)
                    }
                    // Locked, this also lets go of the pointer sensor and the trackpad.
                    self?.updateInteraction(scheduleHover: false)
                    if !locked { self?.openPendingTool() }
                }
            })
        }
        // Clicks and drags elsewhere still matter (a click outside closes the island; a file drag wakes it). Mouse
        // moves and scrolls in other apps don't: the pointer sensor says when the pointer reaches the island.
        // While the smoke test drives a pretend pointer, the real one doesn't get a say.
        sensor = PointerSensor { [weak self] point in self?.updateInteraction(at: self?.previewPointer == nil ? point : nil) }
        edge = PointerEdge { [weak self] point in self?.updateInteraction(at: self?.previewPointer == nil ? point : nil) }
        let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                // A click outside the island (in another app) dismisses it.
                if event.type == .leftMouseDown || event.type == .rightMouseDown, self.clickDismisses(at: NSEvent.mouseLocation) {
                    self.setExpanded(false)
                }
                self.trackMouseEvent(event)
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents.union([.mouseMoved, .scrollWheel])) { [weak self] event in
            let used = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                let location = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
                if event.type == .scrollWheel, self.handleScroll(event, at: location) { return true }
                self.trackMouseEvent(event)
                if event.type == .leftMouseDown || event.type == .rightMouseDown, self.clickDismisses(at: location) { self.setExpanded(false) }
                return false
            }
            return used ? nil : event
        }
        pressureMonitor = NSEvent.addLocalMonitorForEvents(matching: .pressure) { [weak self] event in
            MainActor.assumeIsolated { self?.receivePressure(event) }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                if self?.shelf.actions.previewVisible == true { return false }
                // Only the island's own: Escape in a Brim dialog (Rename, a save panel) is that dialog's.
                if event.keyCode == 53, self?.expanded == true, event.window === self?.panel { self?.setExpanded(false); return true }
                return false
            }
            return handled ? nil : event
        }
    }
    private func clickDismisses(at location: CGPoint) -> Bool {
        // While the smoke test drives the island, a real click somewhere else on this Mac isn't meant for it.
        expanded && previewPointer == nil && !shelf.systemUIActive && systemMenuDepth == 0 && !containsPointer(location)
    }
    private func observeActivity() {
        let generation = observationGeneration
        withObservationTracking {
            _ = preferences?.mediaEnabled
            _ = media?.playing
            _ = media?.source
            _ = media?.sleepTimer.schedule
            _ = media?.holdingScrubber
            _ = frontApp
            _ = shelf.files
            _ = shelf.systemUIActive
            _ = clipboard.pins
            _ = transfers.running
            _ = activities.running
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
                guard let self, self.observingActivity, self.observationGeneration == generation else { return }
                if let status = self.status { self.receivePower(PowerSample(percent: status.battery, externalPower: status.externalPower)) }
                self.syncMediaVisibility()
                self.dismissal.update(self.activityKinds)
                // An activity appearing under a still pointer isn't the pointer coming to rest on it.
                self.updateInteraction(scheduleHover: false)
                // Closing Quick Look or a share sheet hands the island back, as does a seek once it lands: both held it
                // open after the pointer left. Anything else that changes (a notice arriving, a download ticking along)
                // must not cut short an island that was opened on purpose.
                let systemUIEnded = self.systemUIWasActive && !self.shelf.systemUIActive
                self.systemUIWasActive = self.shelf.systemUIActive
                let scrubEnded = self.scrubberWasHeld && self.media?.holdingScrubber != true
                self.scrubberWasHeld = self.media?.holdingScrubber == true
                if (systemUIEnded || scrubEnded) && self.expanded && !self.pointerInside { self.collapseAfterDelay() }
                self.observeActivity()
            }
        }
    }
    private func syncMediaVisibility() {
        let input = MediaVisibilityInput(enabled: preferences?.mediaEnabled == true, playing: media?.playing == true, hasSource: media?.source != nil, stepsAside: mediaStepsAside)
        guard input != lastMediaInput else { return }
        lastMediaInput = input
        mediaExitTask?.cancel()
        guard input.eligible else { mediaVisible = false; return }
        if input.playing { mediaVisible = true; return }
        guard mediaVisible else { return }
        // Pausing settles the bars into dots and the island folds away a few seconds later, so a track change or a
        // stream catching up, which stop for a moment, never fold it away and back.
        mediaExitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            // Nothing left showing ends a swipe-away, as it would for anything else that stops.
            self.mediaVisible = false; self.dismissal.update(self.activityKinds); self.updateInteraction(scheduleHover: false)
        }
    }
    /// With nothing showing, the bare camera housing can still be hovered or clicked to open the island.
    private var idleHoverAllowed: Bool {
        !suspended && !transitioning && !presentationMode && (preferences?.openWhenIdle != false || mediaHiddenForItsApp || dismissal.active)
    }
    func containsPointer(_ point: CGPoint) -> Bool {
        if presentation == .hidden {
            guard idleHoverAllowed, let displayFrame else { return false }
            return IslandHitRegion.contains(point, frame: layout.idleHoverFrame(on: displayFrame), radius: 0, roundedTop: false)
        }
        if let bubble = bubbleFrame, IslandHitRegion.containsBubble(point, frame: bubble) { return true }
        guard let frame = surfaceFrame else { return false }
        return IslandHitRegion.contains(point, frame: frame, radius: expanded ? 34 : layout.compactSize.height / 2, roundedTop: !layout.hasHardwareNotch)
    }
    private func syncPanelVisibility() {
        guard let panel else { return }
        if suspended || presentationMode {
            idleHideTask?.cancel(); idleHideTask = nil
            panel.alphaValue = 0; panel.orderOut(nil)
        } else if presentation != .hidden {
            idleHideTask?.cancel(); idleHideTask = nil
            if !panel.isVisible { panel.alphaValue = 1; panel.orderFrontRegardless() }
        } else if panel.isVisible && idleHideTask == nil {
            // Finish the opaque 180 ms retraction, then remove the unnecessary software camera cover. Tucking in
            // for a moving desktop ends the same way, so no camera-shaped window is left to slide with it.
            idleHideTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self, self.presentation == .hidden else { return }
                self.panel?.orderOut(nil); self.idleHideTask = nil
            }
        }
    }
    private func updateWingClearance(at point: CGPoint) {
        guard layout.hasHardwareNotch, let displayFrame, !expanded, !fileDragActive, wingsAside || presentation == .compact else {
            if wingsAside { wingsAside = false }
            coveredByWings = nil
            return
        }
        let frame = layout.frame(on: displayFrame, expanded: false)
        var wings = MenuBarClearance.wings(of: frame, cutoutWidth: layout.cutoutWidth)
        // The circle can cover a status item too. Its footprint must stay known even while aside.
        if hud == nil, compactActivities.bubble != nil {
            let bubble = layout.bubbleFrame(on: displayFrame)
            wings.append(bubble.minX...bubble.maxX)
        }
        // The very top of the screen counts: that's where a pointer thrown at the menu bar lands.
        guard point.y >= frame.minY, point.y <= frame.maxY, wings.contains(where: { $0.contains(point.x) }) else {
            if wingsAside { wingsAside = false }
            coveredByWings = nil
            return
        }
        let covered = coveredByWings ?? menuBarItemsReader(displayFrame)
        coveredByWings = covered
        let aside = MenuBarClearance.stepsAside(aside: wingsAside, x: point.x, wings: wings, covered: covered)
        if aside != wingsAside { wingsAside = aside }
    }
    func updateInteraction(scheduleHover: Bool = true, at location: CGPoint? = nil) {
        let point = location ?? previewPointer ?? NSEvent.mouseLocation
        updateWingClearance(at: point)
        syncPanelVisibility()
        guard let panel else { watchPointer(false); sensor?.place(nil, below: nil); desktopMotion.setWanted(false); return }
        let inside = !suspended && !presentationMode && !transitioning && containsPointer(point)
        if !inside { hoverIntent.left() }
        // The window never resizes. Transparent space outside the animated surface passes through.
        let ignores = presentation == .hidden || !inside
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
        if scheduleHover && (inside != pointerInside || (inside && !expanded)) { hover(inside, at: point) }
        // A pointer found gone here has still left: the island closes as it would for the mouse event that's queued,
        // which will then find nothing changed.
        else if pointerInside != inside { if inside { pointerInside = true } else { hover(false) } }
        watchPointer(pointerInside || expanded || wingsAside)
        sensor?.place(sensorFrame, below: panel)
        // Only an island on screen has anything to tuck away when the desktop slides.
        desktopMotion.setWanted(!suspended && !presentationMode && (presentation != .hidden || transitioning))
    }
    /// Where the pointer can reach the island: the camera housing while it's hidden, otherwise the island itself.
    private var sensorFrame: CGRect? {
        guard !suspended, !presentationMode, !transitioning, let displayFrame else { return nil }
        if presentation == .hidden { return idleHoverAllowed ? layout.idleHoverFrame(on: displayFrame) : nil }
        guard let frame = surfaceFrame else { return nil }
        return bubbleFrame.map(frame.union) ?? frame
    }
    private func watchPointer(_ needed: Bool) {
        if needed, pointerWatch == nil {
            pointerWatch = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateInteraction() }
            }
        } else if !needed, let watch = pointerWatch {
            NSEvent.removeMonitor(watch); pointerWatch = nil
        }
    }
    func stop() {
        screenshots.stop(); calendar.stop(); transfers.stop()
        bluetooth.stop(); moments.stop(); activities.clear()
        toolOpenTask?.cancel(); toolOpenTask = nil; pendingTool = nil; keys.stop(); keyRelease?.cancel(); keyRelease = nil
        if let panelKeyObserver { NotificationCenter.default.removeObserver(panelKeyObserver); self.panelKeyObserver = nil }
        idleHideTask?.cancel(); idleHideTask = nil
        shelf.actions.closePreview()
        systemMenuDepth = 0
        observingActivity = false; observationGeneration += 1
        desktopMotion.stop(); awayReasons = []
        restoreTask?.cancel(); restoreTask = nil
        transitionPhase = .settled; surfaceReveal = 1
        paneTask?.cancel(); displayedTab = selectedTab; paneOpacity = 1
        mediaExitTask?.cancel(); mediaVisible = false; lastMediaInput = nil
        wingsAside = false; coveredByWings = nil; dismissal.reset()
        dragPollTimer?.invalidate(); dragPollTimer = nil; fileDragActive = false; dropTargeted = false
        collapseTask?.cancel(); hoverTask?.cancel(); hudTask?.cancel(); hud = nil
        panel?.orderOut(nil); panel = nil; displayFrame = nil
        expanded = false; pointerInside = false; suspended = false; hoverIntent.left()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        observers.removeAll()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let pressureMonitor { NSEvent.removeMonitor(pressureMonitor) }
        keyMonitor = nil; globalMouseMonitor = nil; localMouseMonitor = nil; pressureMonitor = nil
        watchPointer(false); sensor?.remove(); sensor = nil; edge = nil
    }
    /// Turning the island off stops its clock tools. A paused stopwatch keeps its laps.
    /// Quitting only stops the island, so a timer picks up again on relaunch.
    func turnOff() {
        stop()
        if countdown.active { countdown.cancel() }
        if clock.stopwatch.running { clock.toggleStopwatch() }
        if clock.alarmDate != nil || clock.ringing { clock.cancelAlarm() }
    }

    // MARK: Panel

    /// The notched built-in display by default. With "Show on displays without a notch", the main display,
    /// or — when following the active display — whichever display holds the frontmost window.
    private func targetScreen() -> NSScreen? {
        guard let preferences else { return nil }
        let notched = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        guard preferences.showOnExternal else { return notched }
        if preferences.followActiveDisplay, NSScreen.screens.count > 1, let active = ActiveDisplay.current() { return active }
        return notched ?? NSScreen.main
    }
    private func followActiveDisplayIfNeeded() {
        guard preferences?.showOnExternal == true, preferences?.followActiveDisplay == true, NSScreen.screens.count > 1,
              !expanded, let screen = targetScreen(), screen.frame != displayFrame else { return }
        Log.island.debug("Moving the island to the active display")
        rebuild()
    }
    func rebuild() {
        idleHideTask?.cancel(); idleHideTask = nil
        hoverTask?.cancel(); hoverTask = nil; hoverIntent.left()
        wingsAside = false; coveredByWings = nil
        panel?.orderOut(nil); panel = nil; expanded = false; pointerInside = false
        guard let preferences, let status, let media, preferences.notchEnabled, let screen = targetScreen() else {
            // No display to show on: nothing should go on hit-testing or listening for the one that went away.
            displayFrame = nil; updateInteraction(scheduleHover: false); return
        }
        displayFrame = screen.frame
        let hasNotch = screen.safeAreaInsets.top > 0
        let cutout: CGFloat
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            cutout = max(160, right.minX - left.maxX)
        } else { cutout = 190 }
        layout = IslandLayout(cutoutWidth: cutout, menuBarHeight: max(28, screen.safeAreaInsets.top), hasHardwareNotch: hasNotch)
        let panel = IslandPanel(contentRect: layout.panelFrame(on: screen.frame), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.animationBehavior = .none
        // Status-bar level keeps the narrow activity wings visible above the menu-bar background.
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovable = false; panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true; panel.ignoresMouseEvents = true
        self.panel = panel
        // Clicking into the island (say, the clipboard search field) gives typing back to the panel.
        if let panelKeyObserver { NotificationCenter.default.removeObserver(panelKeyObserver) }
        // Any Brim window taking the keyboard (the island, Quick Look, a Rename dialog) ends a keyboard session.
        panelKeyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keys.stop() }
        }
        let hosting = NSHostingView(rootView: IslandView(controller: self, preferences: preferences, status: status, media: media))
        // SwiftUI's intrinsic minimum must not enlarge the collapsed NSPanel.
        hosting.sizingOptions = []
        panel.contentView = hosting
        edge?.watch(hosting)
        panel.setFrame(layout.panelFrame(on: screen.frame), display: true)
        updateInteraction(scheduleHover: false)
    }
    func setExpanded(_ value: Bool) {
        collapseTask?.cancel(); hoverTask?.cancel(); hoverTask = nil
        guard panel != nil, !(transitioning || presentationMode || suspended) || !value, value != expanded else { return }
        // One SwiftUI animation owns the shape, content and opacity. No NSWindow animator or I/O here.
        if !value { paneTask?.cancel(); displayedTab = selectedTab; paneOpacity = 1 }
        if value { hudTask?.cancel(); hud = nil }
        // A section that was turned off can't be opened; go to what's happening instead.
        if value && !visibleTabs.contains(selectedTab) { selectedTab = contextTab() }
        if !value { hoverIntent.spend() } else { dismissal.reset() }
        expanded = value
        updateInteraction(scheduleHover: false)
    }
    func hover(_ inside: Bool, at point: CGPoint? = nil) {
        if pointerInside != inside { pointerInside = inside }
        collapseTask?.cancel()
        guard inside else {
            hoverTask?.cancel(); hoverTask = nil
            // Starting a timer can shrink the island out from under the pointer, which isn't the pointer leaving.
            if expanded { collapseAfterDelay(seconds: ProcessInfo.processInfo.systemUptime - paneResizedAt < 0.9 ? 0.9 : 0.06) }
            return
        }
        // A held button means a selection or a dragged tab that happens to pass by, not a pause on the island.
        guard !presentationMode, !transitioning, !suspended, preferences?.hoverToExpand == true, !expanded, NSEvent.pressedMouseButtons == 0 else {
            hoverTask?.cancel(); hoverTask = nil
            return
        }
        guard hoverIntent.moved(to: point ?? previewPointer ?? NSEvent.mouseLocation) else { return }
        hoverTask?.cancel()
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: HoverIntent.dwell)
            guard !Task.isCancelled, let self else { return }
            self.hoverTask = nil
            let point = self.previewPointer ?? NSEvent.mouseLocation
            guard !self.expanded, !self.suspended, self.preferences?.hoverToExpand == true,
                  NSEvent.pressedMouseButtons == 0, self.containsPointer(point) else { return }
            self.selectActivity(self.contextTab(at: point))
            self.setExpanded(true)
        }
    }
    func collapseAfterDelay(seconds: Double = 0.06) {
        collapseTask?.cancel()
        collapseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !self.pointerInside, !self.dropTargeted, !self.shelf.systemUIActive,
                  self.media?.holdingScrubber != true, self.systemMenuDepth == 0 else { return }
            self.setExpanded(false)
        }
    }
    func setSwitcherOverlayActive(_ active: Bool) {
        // Choosing a window activates its app; let that settle before growing back out.
        setAway(.switcher, active, settle: .milliseconds(300))
    }
    /// While the screen moves under it, the island tucks into the camera instead of travelling with the desktop,
    /// then grows back out once everything is still, the way it goes in and out of the camera on iPhone.
    func setAway(_ reason: IslandAwayReason, _ away: Bool, settle: Duration = .zero) {
        let wasAway = !awayReasons.isEmpty
        if away { awayReasons.insert(reason) } else { awayReasons.remove(reason) }
        if away, !wasAway || transitionPhase != .tucked { tuckIn() }
        else if !away, wasAway, awayReasons.isEmpty { growOut(after: settle) }
    }
    private func tuckIn() {
        restoreTask?.cancel(); collapseTask?.cancel()
        hoverTask?.cancel(); hoverTask = nil
        paneTask?.cancel(); displayedTab = selectedTab; paneOpacity = 1
        transitionPhase = .tucked
        expanded = false; pointerInside = false
        // The hidden presentation retracts into the camera with its usual animation; the window leaves after.
        surfaceReveal = 0
        updateInteraction(scheduleHover: false)
    }
    private func growOut(after settle: Duration) {
        restoreTask?.cancel()
        restoreTask = Task { [weak self] in
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled, let self, self.awayReasons.isEmpty else { return }
            // Lay out the compact island while it's still tucked in, at camera size.
            self.transitionPhase = .preparing
            self.followActiveDisplayIfNeeded()
            self.panel?.contentView?.layoutSubtreeIfNeeded()
            self.panel?.contentView?.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(34))
            guard !Task.isCancelled, self.awayReasons.isEmpty, self.transitionPhase == .preparing else { return }
            self.transitionPhase = .revealing
            self.updateInteraction(scheduleHover: false)
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            self.transitionPhase = .settled
            withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.22, extraBounce: 0)) { self.surfaceReveal = 1 }
            self.openPendingTool()
        }
    }

}
