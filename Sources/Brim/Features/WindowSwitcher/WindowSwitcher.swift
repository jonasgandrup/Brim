import AppKit
import SwiftUI
import ApplicationServices
import ScreenCaptureKit

@MainActor @Observable
final class SwitcherWindow: Identifiable {
    let id = UUID()
    private let element: AXUIElement
    let app: NSRunningApplication
    let title: String
    let frame: CGRect
    let minimized: Bool
    /// The window server's number for this window, which pairs it exactly with its screen image.
    let windowID: CGWindowID?
    var thumbnail: NSImage?
    /// Read once, not each time the tile is drawn.
    @ObservationIgnored lazy var icon = app.icon
    @ObservationIgnored lazy var actions = SwitcherWindowActions(window: element, pid: app.processIdentifier)
    @ObservationIgnored lazy var searchText = SwitcherFilter.Text(title: title, app: app.localizedName ?? "")
    init(element: AXUIElement, app: NSRunningApplication, title: String, frame: CGRect, minimized: Bool, windowID: CGWindowID? = nil) {
        self.element = element; self.app = app; self.title = title; self.frame = frame; self.minimized = minimized; self.windowID = windowID
    }
}

@MainActor @Observable
final class WindowSwitcher {
    var windows: [SwitcherWindow] = [] { didSet { filterWindows() } }
    /// Type-to-search: `/` or F while the switcher is open. The modifier can then be released.
    private(set) var query = "" { didSet { filterWindows() } }
    private(set) var searching = false { didSet { syncKeyTap() } }
    // Selection moves and thumbnail arrivals can redraw the panel without changing the search.
    private(set) var shown: [SwitcherWindow] = []
    private func filterWindows() {
        guard !query.isEmpty else { shown = windows; return }
        let filter = SwitcherFilter(query: query)
        shown = windows.filter { filter.matches($0.searchText) }
    }
    var onVisibilityChanged: (Bool) -> Void = { _ in }
    var selected = 0
    var visible = false { didSet { syncKeyTap(); syncClickWatch() } }
    var status = String(localized: "Off")
    private var panel: NSPanel?
    @ObservationIgnored private var keyTap: SwitcherKeyTap?
    private var captureTask: Task<Void, Never>?
    /// Bringing the last chosen window forward. A newer choice ends it, so a slow app can't come up over it later.
    @ObservationIgnored private var raiseTask: Task<Void, Never>?
    private var preferences: Preferences?
    /// Keys whose press the switcher kept, so their release is kept from the app too, and no other release is.
    private var swallowedKeys: Set<Int64> = [] { didSet { syncKeyTap() } }
    @ObservationIgnored private var presentationTask: Task<Void, Never>?
    private var awaitingPresentation = false { didSet { syncKeyTap() } }
    private var activateWhenReady = false
    private var pendingSteps = 0
    /// Same source of truth as the rest of the app, so a stale preflight flag can't hide thumbnails.
    var hasScreenAccess: @MainActor () -> Bool = { CGPreflightScreenCaptureAccess() }
    /// Most recently activated first, so one Tab always reaches the previous app.
    private var recentApps: [pid_t] = []
    private var activationObserver: NSObjectProtocol?
    private func noteActivated(_ pid: pid_t) { recentApps.removeAll { $0 == pid }; recentApps.insert(pid, at: 0); if recentApps.count > 64 { recentApps.removeLast() } }

    private var modifier: CGEventFlags {
        switch preferences?.shortcut ?? .command { case .option: .maskAlternate; case .control: .maskControl; case .command: .maskCommand }
    }
    /// The tap reads only these two things, so it can let every other key through on its own.
    private func syncKeyTap() { keyTap?.update(engaged: visible || searching || awaitingPresentation || !swallowedKeys.isEmpty, modifier: modifier) }
    /// A click in another app puts the switcher away. Searching outlives the modifier, and would hold every key.
    @ObservationIgnored private var clickWatch: Any?
    private func syncClickWatch() {
        if visible, clickWatch == nil {
            clickWatch = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss(activate: false) }
            }
        } else if !visible, let watch = clickWatch { NSEvent.removeMonitor(watch); clickWatch = nil }
    }
    func configure(preferences: Preferences) {
        self.preferences = preferences
        guard preferences.switcherEnabled else { stop(); status = String(localized: "Off"); return }
        guard AXIsProcessTrusted() else { stop(); status = String(localized: "Accessibility permission required"); return }
        syncKeyTap()
        // Already listening: a problem shown earlier, such as thumbnails failing once, is asked about afresh next time.
        guard keyTap?.running != true else { status = String(localized: "Ready"); return }
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, recentApps.isEmpty { noteActivated(front) }
        if activationObserver == nil {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier else { return }
                MainActor.assumeIsolated { self?.noteActivated(pid) }
            }
        }
        let keyTap = keyTap ?? SwitcherKeyTap(handler: { [weak self] type, event in self?.handle(type: type, event: event) ?? false },
                                              onDisabled: { [weak self] in self?.reset() })
        self.keyTap = keyTap
        syncKeyTap()
        guard keyTap.start() else { status = String(localized: "Could not intercept shortcut. Check Accessibility and Input Monitoring."); return }
        status = String(localized: "Ready")
    }
    func stop() {
        reset(); keyTap?.stop()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }
    /// Back to waiting for the shortcut. Also when macOS turned the tap off for a slow answer: the keys in between went
    /// to apps, so nothing that was under way can be trusted to finish, and a switcher showing without its modifier
    /// would act on the next Shift.
    private func reset() {
        presentationTask?.cancel(); presentationTask = nil
        awaitingPresentation = false; activateWhenReady = false; pendingSteps = 0
        dismiss(activate: false); swallowedKeys.removeAll()
    }
    func handle(type: CGEventType, event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp { return swallowedKeys.remove(code) != nil }
        let swallowed = handleKey(type: type, code: code, event: event)
        if swallowed && type == .keyDown { swallowedKeys.insert(code) }
        return swallowed
    }
    private func handleKey(type: CGEventType, code: Int64, event: CGEvent) -> Bool {
        let modifier = self.modifier
        let otherHeld = [CGEventFlags.maskCommand, .maskAlternate, .maskControl].filter { $0 != modifier }.contains { event.flags.contains($0) }
        let held = event.flags.contains(modifier)
        if type == .flagsChanged {
            if !held && !searching {
                if awaitingPresentation { activateWhenReady = true }
                else if visible { Task { @MainActor in self.dismiss(activate: true) } }
            }
            return false
        }
        guard type == .keyDown else { return false }
        if code == 48 && held && !otherHeld {
            let backwards = event.flags.contains(.maskShift)
            if awaitingPresentation { pendingSteps += backwards ? -1 : 1 }
            else if !visible {
                awaitingPresentation = true; activateWhenReady = false; pendingSteps = 0
                // Accessibility IPC and capture setup must never run inside an event-tap callback.
                presentationTask = Task { @MainActor in
                    guard !Task.isCancelled, self.awaitingPresentation else { return }
                    await self.present(backwards: backwards)
                    guard !Task.isCancelled else { return }
                    self.presentationTask = nil
                    self.awaitingPresentation = false
                    if self.activateWhenReady { self.dismiss(activate: true) }
                }
            } else { move(backwards: backwards) }
            return true
        }
        if visible && searching { return handleSearchKey(code: code, event: event) }
        if visible && held {
            switch code {
            case 44, 3: searching = true; query = ""; selected = 0; return true   // "/" or F
            case 12: closeSelected(app: true); return true                          // Q quits the app
            case 13: closeSelected(app: false); return true                         // W closes the window
            case 4: hideSelectedApp(); return true                                  // H hides the app
            default: break
            }
        }
        if awaitingPresentation && code == 53 {
            presentationTask?.cancel(); presentationTask = nil
            awaitingPresentation = false; activateWhenReady = false; return true
        }
        guard visible else { return false }
        switch code {
        case 53: dismiss(activate: false); return true
        case 36: dismiss(activate: true); return true
        case 123, 126: move(backwards: true); return true
        case 124, 125: move(backwards: false); return true
        default: return false
        }
    }
    private func handleSearchKey(code: Int64, event: CGEvent) -> Bool {
        switch code {
        case 53:
            // Escape clears the search first, then closes the switcher.
            if query.isEmpty { dismiss(activate: false) } else { query = ""; selected = 0 }
        case 36: dismiss(activate: true)
        case 51: if !query.isEmpty { query.removeLast(); selected = 0 }
        case 48, 125, 124: move(backwards: event.flags.contains(.maskShift))
        case 126, 123: move(backwards: true)
        default:
            var length = 0
            var characters = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &characters)
            let typed = String(utf16CodeUnits: characters, count: length)
            if let first = typed.unicodeScalars.first, first.value >= 32, first.value != 127 { query += typed; selected = 0 }
        }
        return true
    }
    private func closeSelected(app: Bool) {
        let list = shown
        guard list.indices.contains(selected) else { return }
        let target = list[selected]
        if app {
            target.app.terminate()
            windows.removeAll { $0.app.processIdentifier == target.app.processIdentifier }
        } else {
            let actions = target.actions
            Task { await actions.close() }
            windows.removeAll { $0.id == target.id }
        }
        afterRemoval()
    }
    private func hideSelectedApp() {
        let list = shown
        guard list.indices.contains(selected) else { return }
        let target = list[selected]
        target.app.hide()
        windows.removeAll { $0.app.processIdentifier == target.app.processIdentifier }
        afterRemoval()
    }
    private func afterRemoval() {
        if windows.isEmpty { dismiss(activate: false); return }
        selected = min(selected, max(0, shown.count - 1))
        refitPanel()
    }
    private func enumerate() async -> [SwitcherWindow] {
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != ownPID }
        let byPID = Dictionary(apps.lazy.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let order = SwitcherOrder(frontmost: frontmost, recent: recentApps)
        let raw = await SwitcherWindowReader.read(pids: apps.map(\.processIdentifier), order: order,
                                                  includeMinimized: preferences?.includeMinimized != false)
        guard !Task.isCancelled else { return [] }
        return raw.compactMap { window in
            guard let app = byPID[window.pid] else { return nil }
            let title = window.title.flatMap { $0.isEmpty ? nil : $0 } ?? app.localizedName ?? String(localized: "Untitled")
            return SwitcherWindow(element: window.element, app: app, title: title, frame: window.frame, minimized: window.minimized, windowID: window.windowID)
        }
    }
    func present(backwards: Bool = false) async {
        guard AXIsProcessTrusted() else { status = String(localized: "Accessibility permission required"); return }
        let found = await enumerate()
        // Escape (or the tap being torn down) while windows were loading cancels the presentation.
        guard !Task.isCancelled, awaitingPresentation else { return }
        windows = found
        guard !windows.isEmpty else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let firstIsCurrent = windows.first.map { $0.app.processIdentifier == frontmost && !$0.minimized } ?? false
        selected = SwitcherSelection.initial(count: windows.count, firstIsCurrent: firstIsCurrent, backwards: backwards)
        if !windows.isEmpty { selected = ((selected + pendingSteps) % windows.count + windows.count) % windows.count }
        visible = true; onVisibilityChanged(true)
        if activateWhenReady { return }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let screen else { dismiss(activate: false); return }
        let panel = makePanel(on: screen)
        self.panel = panel; panel.orderFrontRegardless()
        captureTask?.cancel()
        captureTask = Task { await loadThumbnails() }
    }
    private func makePanel(on screen: NSScreen) -> NSPanel {
        let size = SwitcherLayout.panelSize(count: windows.count, available: screen.visibleFrame.width - 64)
        let frame = NSRect(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.midY - size.height / 2, width: size.width, height: size.height)
        let panel = FloatingPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.level = .popUpMenu; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: SwitcherView(controller: self))
        hosting.sizingOptions = []
        panel.contentView = hosting
        return panel
    }
    /// Closing a window narrows the panel around its middle, so the row stays where you're looking.
    private func refitPanel() {
        guard let panel, let screen = panel.screen else { return }
        let size = SwitcherLayout.panelSize(count: windows.count, available: screen.visibleFrame.width - 64)
        panel.setFrame(NSRect(x: panel.frame.midX - size.width / 2, y: panel.frame.midY - size.height / 2, width: size.width, height: size.height), display: true)
    }
    private func loadThumbnails() async {
        guard !Task.isCancelled, visible, hasScreenAccess() else { return }
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) }
        catch {
            if !Task.isCancelled && visible { status = String(localized: "Thumbnails unavailable. Window switching still works.") }
            return
        }
        guard !Task.isCancelled, visible else { return }
        let byID = Dictionary(content.windows.lazy.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        // A window number usually resolves directly, without reading any titles or frames.
        lazy var fallback = Dictionary(grouping: content.windows.map {
            ThumbnailMatch.Candidate(windowID: $0.windowID, pid: $0.owningApplication?.processID ?? 0, title: $0.title, frame: $0.frame)
        }, by: \.pid)
        let order = PreviewQueue.positions(count: windows.count, selection: selected)
        let jobs: [(SwitcherWindow, SCWindow)] = order.compactMap { index in
            let window = windows[index]
            guard !window.minimized else { return nil }
            if let id = window.windowID, let captured = byID[id] { return (window, captured) }
            let pid = window.app.processIdentifier
            guard let candidates = fallback[pid],
                  let id = ThumbnailMatch.pick(windowID: nil, pid: pid, title: window.title, frame: window.frame, from: candidates),
                  let captured = byID[id] else { return nil }
            return (window, captured)
        }
        await PreviewQueue.run(count: jobs.count, limit: 4) { index in
            guard !Task.isCancelled, self.visible else { return }
            let (window, captured) = jobs[index]
            await self.capture(captured, into: window)
        }
    }
    private func capture(_ captured: SCWindow, into window: SwitcherWindow) async {
        let frame = window.frame
        let configuration = SCStreamConfiguration()
        // Twice the tile size so previews stay sharp on Retina displays.
        let scale = min(2, min(SwitcherLayout.tile.width / max(frame.width, 1), SwitcherLayout.tile.height / max(frame.height, 1)) * 2)
        configuration.width = max(1, Int(frame.width * scale))
        configuration.height = max(1, Int(frame.height * scale))
        configuration.showsCursor = false; configuration.ignoreShadowsSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: captured), configuration: configuration),
              !Task.isCancelled, visible else { return }
        window.thumbnail = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
    }
    func move(backwards: Bool) { selected = SwitcherSelection.next(selected, count: shown.count, backwards: backwards) }
    func choose(_ index: Int) { selected = index; dismiss(activate: true) }
    func dismiss(activate: Bool) {
        let list = shown
        let target = activate && list.indices.contains(selected) ? list[selected] : nil
        query = ""; searching = false
        // Reconfiguring a disabled switcher must not release another transition's hold.
        if visible { visible = false; onVisibilityChanged(false) }
        panel?.orderOut(nil); panel = nil; captureTask?.cancel(); windows.removeAll()
        if let target { bringForward(target) }
    }
    /// Since macOS 14 an app in the background can have `activate()` declined, so the app is also asked to come
    /// forward through Accessibility. It can then put its own last window on top, so that's checked once it settles.
    private func bringForward(_ target: SwitcherWindow) {
        let app = target.app, actions = target.actions
        raiseTask?.cancel()
        raiseTask = Task { @MainActor in
            if app.isHidden { app.unhide() }
            await actions.bringForward(restoring: target.minimized)
            guard !Task.isCancelled else { return }
            app.activate()
            for delay in [80, 200] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled else { return }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { continue }
                if await actions.raiseUnlessFocused() { return }
            }
        }
    }
}

#if DEBUG
/// The real panel with sample windows, so the smoke test can show it without Accessibility access or anyone's window titles.
extension WindowSwitcher {
    /// A drawn stand-in for a window: a title bar, a sidebar and some content, never anything from the screen.
    private static func sampleThumbnail(hue: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: 150, height: 94), flipped: true) { rect in
            NSColor(white: 0.97, alpha: 1).setFill(); rect.fill()
            NSColor(white: 0.9, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: rect.width, height: 11).fill()
            for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                color.setFill(); NSBezierPath(ovalIn: NSRect(x: 5 + CGFloat(index) * 6, y: 3.5, width: 4, height: 4)).fill()
            }
            NSColor(hue: hue, saturation: 0.1, brightness: 0.93, alpha: 1).setFill(); NSRect(x: 0, y: 11, width: 36, height: rect.height - 11).fill()
            NSColor(hue: hue, saturation: 0.45, brightness: 0.85, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: 44, y: 19, width: 98, height: 34), xRadius: 3, yRadius: 3).fill()
            NSColor(white: 0.82, alpha: 1).setFill()
            for row in 0..<4 { NSBezierPath(roundedRect: NSRect(x: 44, y: 59 + CGFloat(row) * 7, width: row == 3 ? 58 : 98, height: 3), xRadius: 1.5, yRadius: 1.5).fill() }
            for row in 0..<6 { NSBezierPath(roundedRect: NSRect(x: 5, y: 18 + CGFloat(row) * 8, width: 24, height: 3), xRadius: 1.5, yRadius: 1.5).fill() }
            return true
        }
    }
    func exportPreviews(to directory: URL) async -> [String] {
        guard let screen = NSScreen.main else { return [] }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        guard !apps.isEmpty else { return [] }
        let element = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let titles = ["com.apple.finder": "Downloads", "com.spotify.client": "Poker Face", "com.apple.Music": "Poker Face", "com.google.Chrome": "Trip to Copenhagen",
                      "com.apple.Safari": "Trip to Copenhagen", "com.apple.Notes": "Meeting Notes", "com.apple.Terminal": "brim — zsh", "com.anthropic.claudefordesktop": "Brim"]
        func samples(_ count: Int, previews: Bool) -> [SwitcherWindow] {
            (0..<count).map { index in
                let app = apps[index % apps.count]
                let title = titles[app.bundleIdentifier ?? ""] ?? app.localizedName ?? "Window"
                let window = SwitcherWindow(element: element, app: app, title: title, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), minimized: !previews && index == 2)
                if previews { window.thumbnail = Self.sampleThumbnail(hue: (CGFloat(index) * 0.17 + 0.55).truncatingRemainder(dividingBy: 1)) }
                return window
            }
        }
        var rendered: [String] = []
        func capture(_ name: String, _ list: [SwitcherWindow], selected index: Int, searching isSearching: Bool = false, query text: String = "") async {
            windows = list; selected = index; searching = isSearching; query = text; visible = true
            let panel = makePanel(on: screen)
            // Follows the system when it's in use. Fixed here so the pictures don't depend on the time of day.
            panel.appearance = NSAppearance(named: .darkAqua)
            self.panel = panel; panel.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(350))
            if let data = await SmokeCapture.png(of: panel), (try? data.write(to: directory.appendingPathComponent(name))) != nil { rendered.append(name) }
            panel.orderOut(nil); self.panel = nil; visible = false; windows.removeAll(); query = ""; searching = false; selected = 0
        }
        await capture("switcher-previews.png", samples(5, previews: true), selected: 1)
        await capture("switcher-one-window.png", samples(1, previews: true), selected: 0)
        await capture("switcher-icons-only.png", samples(5, previews: false), selected: 1)
        await capture("switcher-many-windows.png", samples(24, previews: true), selected: 23)
        await capture("switcher-searching.png", samples(5, previews: true), selected: 0, searching: true, query: "Sample")
        return rendered
    }
}
#endif

#if DEBUG
extension WindowSwitcher {
    /// Exercises the shortcut handler and real Accessibility enumeration. No keys are posted
    /// to the system and no window titles or thumbnails are saved.
    func checkLiveWindows() async -> [String: Bool] {
        var result = ["accessibility": AXIsProcessTrusted()]
        guard AXIsProcessTrusted() else { return result }
        defer { dismiss(activate: false) }
        func key(_ code: CGKeyCode) {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
                event.flags = modifier
                _ = handle(type: down ? .keyDown : .keyUp, event: event)
            }
        }
        key(48); key(53)
        try? await Task.sleep(for: .milliseconds(150))
        result["earlyEscape"] = !visible && !awaitingPresentation
        key(48)
        for _ in 0..<150 where awaitingPresentation { try? await Task.sleep(for: .milliseconds(20)) }
        result["presented"] = visible && !windows.isEmpty && panel?.isVisible == true
        guard visible else { return result }
        let first = selected
        key(48)
        result["cycle"] = selected == SwitcherSelection.next(first, count: windows.count, backwards: false)
        if hasScreenAccess() {
            for _ in 0..<100 where windows.allSatisfy({ $0.thumbnail == nil }) { try? await Task.sleep(for: .milliseconds(20)) }
            result["preview"] = windows.contains { $0.thumbnail != nil }
        }
        key(3)
        result["search"] = searching
        key(53)
        result["dismissed"] = !visible && windows.isEmpty && !searching && swallowedKeys.isEmpty
        return result
    }
}
#endif
