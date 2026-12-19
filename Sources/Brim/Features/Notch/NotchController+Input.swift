import SwiftUI
import AppKit
import Observation
import CoreAudio

/// The pointer, drags, trackpad gestures and the keyboard: how you reach the island.
extension NotchController {
    // MARK: Pointer and drags

    func trackMouseEvent(_ event: NSEvent) {
        guard systemMenuDepth == 0 else { return }
        switch event.type {
        case .leftMouseDown:
            // Read before a drag can start writing to it. Watching for files begins only once the mouse moves:
            // a plain click costs nothing more, and with Files off, nothing at all.
            if shows(.files) { dragStartChangeCount = NSPasteboard(name: .drag).changeCount }
            // With nothing on screen the panel lets clicks through, so a click on the bare notch is noticed here.
            let point = NSEvent.mouseLocation
            if !tracksPointerContinuously && !fileDragActive && !dropTargeted {
                // A normal click elsewhere needs only the drag baseline above.
                guard let displayFrame,
                      IslandPointerRegion(layout: layout, screen: displayFrame, presentation: .hidden).contains(point) else { return }
            }
            if presentation == .hidden, containsPointer(point) { openInContext(); return }
        // Only a shelf can take a file: with Files off, a drag in another app costs nothing.
        case .leftMouseDragged:
            guard shows(.files) else { return }
            startDragPolling()
            // The common-mode timer follows the drag, even inside another app's tracking loop.
            return
        case .leftMouseUp:
            if dragPollTimer != nil || fileDragActive || dropTargeted { endFileDrag(); return }
            if !tracksPointerContinuously { return }
        case .rightMouseDown:
            if !tracksPointerContinuously { return }
        default: break
        }
        updateInteraction()
    }
    private func startDragPolling() {
        guard dragPollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollFileDrag() }
        }
        dragPollTimer = timer
        // Native drag sessions run in event-tracking mode; polling must survive that mode.
        RunLoop.main.add(timer, forMode: .common)
    }
    private func pollFileDrag() {
        guard NSEvent.pressedMouseButtons & 1 != 0 else { endFileDrag(); return }
        guard shows(.files) else { return }
        let board = NSPasteboard(name: .drag)
        guard board.changeCount != dragStartChangeCount,
              board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else { return }
        if !fileDragActive { fileDragActive = true }
        updateInteraction(scheduleHover: false)
        guard let displayFrame else { return }
        let target = layout.frame(on: displayFrame, expanded: false).insetBy(dx: -22, dy: -14)
        if target.contains(NSEvent.mouseLocation) { setDropTargeted(true) }
    }
    private func endFileDrag() {
        dragPollTimer?.invalidate(); dragPollTimer = nil
        fileDragActive = false; dropTargeted = false
        updateInteraction(scheduleHover: false)
        if expanded && !pointerInside { collapseAfterDelay() }
    }
    func setDropTargeted(_ targeted: Bool, clipboard: Bool = false) {
        guard !targeted || shows(clipboard ? .clipboard : .files) else { return }
        if targeted && !dropTargeted { haptic(.open); dropZone = .shelf }
        if targeted { dropIsFiles = !clipboard }
        dropTargeted = targeted
        if targeted { selectedTab = clipboard ? .clipboard : .files; setExpanded(true) }
        else if !pointerInside { collapseAfterDelay() }
    }
    func finishFileDrop(clipboard: Bool = false) {
        haptic(.land)
        dropTargeted = false; fileDragActive = false; selectedTab = clipboard ? .clipboard : .files
        // The shelf stays open only while hovered; retained references survive collapse and Space changes.
        updateInteraction(scheduleHover: false)
        if !pointerInside { collapseAfterDelay() }
    }
    /// Follows a file drag across the expanded island, so the half under the pointer lights up.
    func updateDropZone(x: CGFloat, width: CGFloat) {
        let zone = DropZone.at(x: x, width: width, airDropAvailable: dropIsFiles && airDropAvailable)
        if zone != dropZone { dropZone = zone; haptic(.open) }
    }
    /// Files dropped on the AirDrop half wait on the shelf too, then go straight to the AirDrop picker.
    func airDrop(_ providers: [NSItemProvider]) -> Bool {
        shelf.accept(providers) { [weak self] urls in
            guard let self else { return }
            self.shelf.select(Set(urls))
            // A failed drop must never fall back to the first unrelated shelf item.
            guard !self.shelf.selectedURLs.isEmpty else { return }
            self.shelf.actions.airDrop()
        }
    }
    // MARK: Gestures
    /// The click that ends a Force Click mustn't then also count as an ordinary click on the island.
    var recentlyForceClicked: Bool { ProcessInfo.processInfo.systemUptime - forceClickedAt < 0.8 }
    private var gesturesEnabled: Bool { preferences?.islandGestures == true && !expanded && presentation == .compact }
    private func swipeTarget(at point: CGPoint) -> IslandSwipe.Target? {
        guard systemMenuDepth == 0, !fileDragActive, !dropTargeted, !shelf.systemUIActive,
              media?.holdingScrubber != true, containsPointer(point) else { return nil }
        if presentation == .compact { return hud == nil ? .compact : .notice }
        guard presentation == .expanded else { return nil }
        if feedback != nil { return .notice }
        guard visibleTabs.count > 1, let frame = surfaceFrame, layout.tabStrip(in: frame).contains(point) else { return nil }
        return .tabs
    }

    func handleScroll(_ event: NSEvent, at location: CGPoint) -> Bool {
        guard let panel, event.window === panel, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return false }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            swipe.begin(over: nil)
            return false
        }
        let target = swipeTarget(at: location)
        if event.phase.contains(.began) { swipe.begin(over: target) }
        guard !event.phase.isEmpty else { return false }
        let fingers = IslandGesture.fingers(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, inverted: event.isDirectionInvertedFromDevice)
        if let action = swipe.move(right: fingers.right, up: fingers.up, over: target) {
            haptic(.land)
            switch action {
            case .dismissActivities: dismissActivities()
            case .dismissNotice:
                hudTask?.cancel()
                hud = nil
                clearFeedback()
                if expanded { setExpanded(false) }
                else { updateInteraction(scheduleHover: false) }
            case .next, .previous: stepTab(forward: action == .next)
            }
        }
        return target != nil && abs(fingers.right) > abs(fingers.up)
    }

    private func stepTab(forward: Bool) {
        if let next = IslandSwipe.adjacent(to: selectedTab, in: visibleTabs, forward: forward) {
            selectedTab = next
        }
    }

    /// A Force Click on the compact island opens it on what it's showing, like a long press on iPhone.
    func receivePressure(_ event: NSEvent) {
        defer { pressureStage = event.stage }
        guard event.stage == 2, pressureStage < 2, gesturesEnabled, containsPointer(NSEvent.mouseLocation) else { return }
        forceClickedAt = ProcessInfo.processInfo.systemUptime
        clearFeedback()
        selectActivity(contextTab(at: NSEvent.mouseLocation))
        setExpanded(true)
    }
    // MARK: Keyboard
    func startKeyboardSession() {
        keys.start { [weak self] key in self?.receive(key) }
        extendKeyboardSession()
    }
    /// The arrows keep a session going; Return and Space only play or pause. Typing on in another app, the island
    /// closes and hands its keys back 8 seconds after the last arrow, never later.
    private func extendKeyboardSession() {
        collapseAfterDelay(seconds: 8)
        keyRelease?.cancel()
        keyRelease = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.keys.stop()
        }
    }
    func receive(_ key: IslandKeys.Key) {
        guard expanded else { keys.stop(); return }
        switch key {
        case .escape: setExpanded(false); return
        case .left, .right:
            stepTab(forward: key == .right)
            extendKeyboardSession()
        case .return, .space:
            if displayedTab == .music, media?.source != nil { media?.command("playpause") }
        }
    }
    func openTimerFromMenu() { selectedTab = .timer; openFromMenu() }
    func openTransfersFromMenu() { selectedTab = .transfers; openFromMenu() }
    func openClipboardFromMenu() { selectedTab = .clipboard; openFromMenu() }
    func openShelfFromMenu() { shelfSelected = true; openFromMenu() }
    /// What you asked for comes first: a notice showing in the open island steps aside, rather than covering the
    /// section and then closing the island when its time is up.
    func openFromMenu() { clearFeedback(); setExpanded(true); collapseAfterDelay(seconds: 5) }
    func openSettings() { setExpanded(false); onOpenSettings() }
    func connectTransfers() { preferences?.liveTransfers = true; transfers.start() }
    func connectMedia() {
        preferences?.mediaEnabled = true
        media?.start()
    }
    func allowPlayerAccess() {
        preferences?.playerAccess = true
        media?.playerAccess = true
    }
    func startTimer(minutes: Double) {
        countdown.start(seconds: minutes * 60)
        clock.mode = .timer; selectedTab = .timer
        showHUD(.init(symbol: "timer", tint: .orange, label: String(localized: "Timer started")))
    }
    func startFocus() {
        countdown.startFocus()
        clock.mode = .focus; selectedTab = .timer
        showHUD(.init(symbol: "brain.head.profile", tint: .red, label: String(localized: "Focus started")))
    }
    /// A section that's off takes nothing in, from a link or a script either: it would keep what nobody can see.
    func pinClipboard() {
        if let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            guard shows(.files) else {
                guard shows(.clipboard) else { return }
                clipboard.message = String(localized: "Turn on Files to keep copied files."); selectedTab = .clipboard; openFromMenu(); return
            }
            shelf.add(urls); selectedTab = .files
        } else {
            guard shows(.clipboard) else { return }
            clipboard.pin(); selectedTab = .clipboard
        }
        openFromMenu()
    }
    func configureShelfPersistence(_ keep: Bool) {
        guard let defaults = AppEnvironment.persistentDefaults else { return }
        if keep, shelf.persistence == nil {
            shelf.persistence = defaults
        } else if !keep, shelf.persistence != nil {
            shelf.persistence = nil
        }
        // Clipboard pins follow the same switch; turning it off deletes the saved copies.
        if keep, clipboard.persistence == nil, let store = ClipboardPinStore.standard {
            clipboard.persistence = store
        } else if !keep, clipboard.persistence != nil {
            clipboard.persistence = nil
        }
    }
}
