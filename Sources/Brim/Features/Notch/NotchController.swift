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
            resizeAnchor = nil
            if expanded { paneMounted = true } else {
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
    private let windowHost = IslandWindowHost()
    var layout: IslandLayout { windowHost.layout }
    var panel: NSPanel? { windowHost.panel }
    var displayFrame: CGRect? { windowHost.displayFrame }
    private var collapseTask: Task<Void, Never>?
    private(set) var quickOpen = false
    private var hoverTask: Task<Void, Never>? {
        didSet { if preparingHover { preparingHover = false } }
    }
    private var preparingHover = false
    var preparingOverview: Bool {
        preparingHover && !expanded && displayedTab == .music && feedback == nil && !dropTargeted
    }
    private var observers: [NSObjectProtocol] = []
    private var keyMonitor: Any?
    @ObservationIgnored private var globalMouseMonitor: Any?
    @ObservationIgnored private(set) var globalMouseEvents: NSEvent.EventTypeMask = []
    private var localMouseMonitor: Any?
    private var pressureMonitor: Any?
    /// Hands the keys borrowed for a keyboard session back, even if the island stays open under a resting pointer.
    @ObservationIgnored var keyRelease: Task<Void, Never>?
    private(set) var preferences: Preferences?
    private(set) var status: SystemStatus?
    private(set) var media: MediaService?
    let activityLifecycle = IslandActivityLifecycle()
    /// Whether media holds the compact island now. The smoke test sets it to preview playing and paused.
    var mediaVisible: Bool {
        get { activityLifecycle.mediaVisible }
        set { activityLifecycle.mediaVisible = newValue }
    }
    /// The app in front, so its own Now Playing can step aside. Brim counts too: its windows don't show the player.
    var frontApp: String?
    var activitiesDismissed: Bool { activityLifecycle.dismissal.active }
    func dismissActivities() {
        hoverTask?.cancel(); hoverTask = nil
        hudTask?.cancel(); hud = nil
        activityLifecycle.dismissal.dismiss(activityIdentities)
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
    @ObservationIgnored private var resizeAnchor: CGPoint?
    /// Drop zones fill whatever room there is, so they're the one thing with no height of their own.
    var paneFitsContent: Bool { !(dropTargeted && dropIsFiles && airDropAvailable) }
    func receivePaneHeight(_ height: CGFloat) {
        // Unmounting the content after a collapse mustn't teach the next opening a height of zero.
        guard expanded || preparingOverview, height.isFinite, height > 0 else { return }
        guard paneHeight.map({ abs($0 - height) > 0.5 }) ?? true else { return }
        if !expanded {
            paneHeight = height
            return
        }
        // Only a shrink that actually strands a stationary pointer warrants extra time.
        let point = previewPointer ?? NSEvent.mouseLocation
        let wasInside = pointerInside && containsPointer(point)
        paneHeight = height
        if wasInside && !containsPointer(point) { resizeAnchor = point }
        updateInteraction(scheduleHover: false)
    }
    private let pointer = IslandPointer()
    var wingsAside: Bool { pointer.wingsAside }
    var menuBarItemsReader: @MainActor (CGRect) -> [ClosedRange<CGFloat>] = { MenuBarClearance.itemSpans(on: $0) }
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
    var availability: IslandAvailability {
        IslandAvailability(locked: suspended, hiddenByUser: presentationMode, transitioning: transitioning)
    }
    var presentation: IslandPresentation { resolvePresentation(compactActivities) }
    func resolvePresentation(_ current: @autoclosure () -> CompactActivities) -> IslandPresentation {
        guard availability == .ready else { return .hidden }
        if wingsAside && !expanded { return .hidden }
        return .resolve(expanded: expanded, activities: current(),
                        hasFeedback: hud != nil || feedback != nil, dismissed: activitiesDismissed)
    }
    /// Feedback that's only words: pictures and accessory cards still get the full island.
    var showsNotice: Bool {
        guard expanded, case .notice = feedback?.content else { return false }
        return true
    }
    /// Only a single running job gets the narrower pane. A queue needs the full list width.
    var singleJob: Bool {
        displayedTab == .transfers && feedback == nil && !dropTargeted && transfers.recent.isEmpty
            && transfers.runIDs.count + activities.runIDs.count == 1
    }
    var expansion: IslandExpansion {
        if expanded, let width = feedback?.noticeWidth { return .notice(width: width) }
        return .pane(height: paneHeight, singleJob: singleJob)
    }
    var surfaceFrame: CGRect? {
        guard presentation != .hidden, let displayFrame else { return nil }
        return layout.frame(on: displayFrame, expanded: expanded, expansion: expansion)
    }
    var ignoresMouseEvents: Bool { panel?.ignoresMouseEvents ?? true }

    // State used by the input and events extensions, which can't hold stored properties themselves.
    @ObservationIgnored var swipe = IslandSwipe()
    var pressureStage = 0
    var forceClickedAt: TimeInterval = -.infinity
    /// Opened from the keyboard, the island takes ←, →, Return, Space and Escape until it closes, without
    /// activating Brim or taking focus from the app you're in.
    let keys = IslandKeys()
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
        startObservingActivities()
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
            let isBrim = activated?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            Task { @MainActor in
                guard let self, !self.observers.isEmpty else { return }
                self.frontApp = bundle
                guard !isBrim, !self.transitioning else { return }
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
        pointer.start { [weak self] point in
            guard let self, self.previewPointer == nil else { return }
            // Nothing about routing changes while moving within the open
            // pane. Boundary, drag and resize events still use the full path.
            if let point, self.expanded, self.pointerInside, self.resizeAnchor == nil,
               !self.fileDragActive, !self.dropTargeted, self.availability == .ready,
               self.pointerRegion(for: .expanded, hasBubble: false)?.contains(point) == true { return }
            self.updateInteraction(at: point)
        }
        let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp]
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents.union([.mouseMoved, .scrollWheel])) { [weak self] event in
            let used = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                // The edge sensor reports entry and the panel reports movement. Other
                // windows only need to track a pointer already interacting with us.
                let onPanel = self.panel != nil && event.window === self.panel
                if event.type == .mouseMoved {
                    if onPanel && self.pointer.edge != nil { return false }
                    if !onPanel && !self.tracksPointerContinuously { return false }
                }
                if event.type == .scrollWheel && !onPanel { return false }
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
    /// With nothing showing, the bare camera housing can still be hovered or clicked to open the island.
    private var idleHoverAllowed: Bool {
        availability == .ready && (preferences?.openWhenIdle != false || mediaHiddenForItsApp || activitiesDismissed)
    }
    func containsPointer(_ point: CGPoint) -> Bool {
        pointerRegion(for: presentation, hasBubble: hud == nil && compactActivities.bubble != nil)?.contains(point) == true
    }
    private func pointerRegion(for mode: IslandPresentation, hasBubble: @autoclosure () -> Bool) -> IslandPointerRegion? {
        guard let displayFrame, mode != .hidden || idleHoverAllowed else { return nil }
        return IslandPointerRegion(layout: layout, screen: displayFrame, presentation: mode,
                                   expansion: mode == .expanded ? expansion : .pane(),
                                   hasBubble: mode == .compact && hasBubble())
    }
    /// Other apps' clicks only matter for opening the bare notch or dismissing an open panel.
    /// Drag tracking belongs exclusively to Files. A compact player needs neither monitor.
    static func mouseEvents(files: Bool, expanded: Bool, bareNotch: Bool) -> NSEvent.EventTypeMask {
        var events: NSEvent.EventTypeMask = []
        if files { events.formUnion([.leftMouseDown, .leftMouseDragged, .leftMouseUp]) }
        if expanded { events.formUnion([.leftMouseDown, .rightMouseDown, .leftMouseUp]) }
        if bareNotch { events.insert(.leftMouseDown) }
        return events
    }

    private func monitorMouse(_ events: NSEvent.EventTypeMask) {
        guard events != globalMouseEvents else { return }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        globalMouseMonitor = nil
        globalMouseEvents = events
        if !events.contains(.leftMouseDragged) {
            dragPollTimer?.invalidate(); dragPollTimer = nil
            if fileDragActive { fileDragActive = false; dropTargeted = false }
        }
        guard !events.isEmpty else { return }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .leftMouseDown || event.type == .rightMouseDown {
                    if self.expanded && self.clickDismisses(at: NSEvent.mouseLocation) { self.setExpanded(false) }
                }
                self.trackMouseEvent(event)
            }
        }
    }

    var tracksPointerContinuously: Bool { pointerInside || expanded || wingsAside }

    func updateInteraction(scheduleHover: Bool = true, at location: CGPoint? = nil) {
        let point = location ?? previewPointer ?? NSEvent.mouseLocation
        let interactive = availability == .ready
        let listening = interactive && panel != nil && !observers.isEmpty
        // Clearance can hide or restore the wings. Resolve hit geometry only after that change.
        lazy var current = self.compactActivities
        let eligible = interactive && !expanded && !fileDragActive && (wingsAside || resolvePresentation(current) == .compact)
        lazy var hasBubble = self.hud == nil && current.bubble != nil
        pointer.updateClearance(at: point, layout: layout, displayFrame: displayFrame,
                                eligible: eligible, hasBubble: eligible && hasBubble, readItems: menuBarItemsReader)
        let mode = resolvePresentation(current)
        monitorMouse(listening ? Self.mouseEvents(files: shows(.files), expanded: expanded,
                     bareNotch: mode == .hidden && idleHoverAllowed) : [])
        if mode != .hidden { mountIslandIfNeeded() }
        windowHost.update(mode, hideImmediately: availability.hideImmediately)
        guard let panel else { pointer.reset(); desktopMotion.setWanted(false); return }
        let region = interactive ? pointerRegion(for: mode, hasBubble: hasBubble) : nil
        let inside = region?.contains(point) == true
        if inside { resizeAnchor = nil }
        if let anchor = resizeAnchor, hypot(point.x - anchor.x, point.y - anchor.y) > 5 {
            resizeAnchor = nil
            if expanded && !inside { collapseAfterDelay() }
        }
        if !inside { hoverIntent.left() }
        // The window never resizes. Transparent space outside the animated surface passes through.
        let ignores = mode == .hidden || !inside
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
        if scheduleHover && (inside != pointerInside || (inside && !expanded)) { hover(inside, at: point) }
        // A pointer found gone here has still left: the island closes as it would for the mouse event that's queued,
        // which will then find nothing changed.
        else if pointerInside != inside { if inside { pointerInside = true } else { hover(false) } }
        pointer.track(region?.sensorFrame, below: panel, continuous: interactive && tracksPointerContinuously)
        // Only an island on screen has anything to tuck away when the desktop slides.
        desktopMotion.setWanted(!availability.hideImmediately && (mode != .hidden || transitioning))
    }
    func stop() {
        screenshots.stop(); calendar.stop(); transfers.stop()
        bluetooth.stop(); moments.stop(); activities.clear()
        toolOpenTask?.cancel(); toolOpenTask = nil; pendingTool = nil; keys.stop(); keyRelease?.cancel(); keyRelease = nil
        swipe.begin(over: nil)
        windowHost.detach()
        shelf.actions.closePreview()
        systemMenuDepth = 0
        activityLifecycle.stop()
        desktopMotion.stop(); awayReasons = []
        restoreTask?.cancel(); restoreTask = nil
        transitionPhase = .settled; surfaceReveal = 1
        paneTask?.cancel(); displayedTab = selectedTab; paneOpacity = 1
        pointer.stop()
        dragPollTimer?.invalidate(); dragPollTimer = nil; fileDragActive = false; dropTargeted = false
        collapseTask?.cancel(); hoverTask?.cancel(); hoverTask = nil; hudTask?.cancel(); hud = nil
        expanded = false; pointerInside = false; suspended = false; hoverIntent.left()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        observers.removeAll()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        monitorMouse([])
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let pressureMonitor { NSEvent.removeMonitor(pressureMonitor) }
        keyMonitor = nil; localMouseMonitor = nil; pressureMonitor = nil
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

    private func followActiveDisplayIfNeeded() {
        guard let preferences, preferences.showOnExternal, preferences.followActiveDisplay, NSScreen.screens.count > 1,
              !expanded, let screen = windowHost.targetScreen(for: preferences), screen.frame != displayFrame else { return }
        Log.island.debug("Moving the island to the active display")
        rebuild()
    }
    func rebuild() {
        // Screen notifications enqueue work on the main actor. stop() may have run since.
        guard !observers.isEmpty else { return }
        swipe.begin(over: nil)
        windowHost.detach()
        hoverTask?.cancel(); hoverTask = nil; hoverIntent.left()
        pointer.reset()
        expanded = false; pointerInside = false
        guard let preferences, status != nil, media != nil, preferences.notchEnabled, let screen = windowHost.targetScreen(for: preferences) else {
            // No display to show on: nothing should go on hit-testing or listening for the one that went away.
            updateInteraction(scheduleHover: false); return
        }
        windowHost.attach(to: screen) { [weak self] in self?.keys.stop() }
        updateInteraction(scheduleHover: false)
    }
    /// Prepare closed geometry during hover dwell without mounting live panes.
    func prepareIslandSurface() {
        guard availability == .ready, panel != nil else { return }
        mountIslandIfNeeded()
    }

    func discardIdleSurface() {
        guard !expanded, !paneMounted, !pointerInside, !transitioning,
              !fileDragActive, presentation == .hidden else { return }
        windowHost.discardHiddenContent()
    }

    private func mountIslandIfNeeded() {
        guard !windowHost.hasContent, let preferences, let status, let media else { return }
        windowHost.mount(edge: pointer.edge) {
            IslandView(controller: self, preferences: preferences, status: status, media: media)
        }
    }
    func setExpanded(_ value: Bool, fastApproach: Bool = false) {
        collapseTask?.cancel(); hoverTask?.cancel(); hoverTask = nil
        guard panel != nil, availability == .ready || !value, value != expanded else { return }
        // One SwiftUI animation owns the shape, content and opacity. No NSWindow animator or I/O here.
        if !value { paneTask?.cancel(); displayedTab = selectedTab; paneOpacity = 1 }
        if value {
            // A warm or compact island already has its own SwiftUI spring.
            // Keep it for notices, drop targets and accessibility as well.
            if feedback != nil || dropTargeted || fileDragActive || presentation != .hidden ||
                surfaceAnimationsSuppressed || !windowHost.beginDirectOpening() {
                mountIslandIfNeeded()
            }
            hudTask?.cancel(); hud = nil
        }
        // A section that was turned off can't be opened; go to what's happening instead.
        if value && !shows(selectedTab) { selectedTab = contextTab() }
        if !value { hoverIntent.spend() } else { activityLifecycle.dismissal.reset() }
        quickOpen = value && fastApproach
        expanded = value
        updateInteraction(scheduleHover: false)
    }
    func hover(_ inside: Bool, at point: CGPoint? = nil) {
        if pointerInside != inside { pointerInside = inside }
        collapseTask?.cancel()
        guard inside else {
            hoverTask?.cancel(); hoverTask = nil
            if expanded { collapseAfterDelay(seconds: resizeAnchor == nil ? 0.06 : 0.9) }
            return
        }
        // A held button means a selection or a dragged tab that happens to pass by, not a pause on the island.
        guard availability == .ready, systemMenuDepth == 0, preferences?.hoverToExpand == true, !expanded, NSEvent.pressedMouseButtons == 0 else {
            hoverTask?.cancel(); hoverTask = nil
            return
        }
        guard hoverIntent.moved(to: point ?? previewPointer ?? NSEvent.mouseLocation) else { return }
        hoverTask?.cancel()
        // Measure the dwell from pointer entry. A cold host can spend much
        // of this interval on its first layout before the task can start.
        let deadline = ContinuousClock.now + hoverIntent.delay
        let fast = hoverIntent.fastApproach
        let target = contextTab(at: point ?? previewPointer ?? NSEvent.mouseLocation)
        // Prepare the first view during the hover dwell instead of making
        // the opening animation wait for SwiftUI after the dwell has elapsed.
        prepareIslandSurface()
        hoverTask = Task { [weak self] in
            // Only prepare a likely overview after the pointer has settled.
            // Other panes can register observers or start work on appearance.
            if target == .music {
                do { try await Task.sleep(until: deadline - .milliseconds(130), clock: .continuous) }
                catch { return }
                if let self, self.pointerInside, !self.expanded, self.availability == .ready,
                   self.systemMenuDepth == 0, NSEvent.pressedMouseButtons == 0, !self.paneMounted {
                    self.preparingHover = true
                }
            }
            try? await Task.sleep(until: deadline, tolerance: .milliseconds(2), clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.hoverTask = nil
            let point = self.previewPointer ?? NSEvent.mouseLocation
            guard !self.expanded, self.availability == .ready, self.systemMenuDepth == 0, self.preferences?.hoverToExpand == true,
                  NSEvent.pressedMouseButtons == 0, self.containsPointer(point), self.contextTab(at: point) == target else {
                self.hoverIntent.left()
                return
            }
            self.selectActivity(target)
            self.setExpanded(true, fastApproach: fast)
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
