import SwiftUI
import AppKit
import Darwin

/// The nonactivating island should respond to the first click even when another app has focus.
private final class IslandHostingView: NSHostingView<IslandView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the native panel and its display geometry. A new display never inherits the
/// previous window's delayed hide or key observer.
@MainActor @Observable final class IslandWindowHost {
    private(set) var layout = IslandLayout(cutoutWidth: 190, menuBarHeight: 32, hasHardwareNotch: true)
    private(set) var panel: NSPanel?
    private(set) var displayFrame: CGRect?
    // Reuse a recently closed idle overview only for the lifetime of the
    // existing offscreen host. Never create it just to populate the cache.
    var keepsOverview = false
    private let eviction = HiddenContentRelease()
    private let firstOpening = MainActorDelay()
    private let idleHide = MainActorDelay()
    @ObservationIgnored private(set) var hasContent = false
    @ObservationIgnored private var panelKeyObserver: NSObjectProtocol?

    func detach() {
        firstOpening.cancel()
        eviction.cancel()
        idleHide.cancel()
        if let panelKeyObserver { NotificationCenter.default.removeObserver(panelKeyObserver) }
        panelKeyObserver = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        hasContent = false
        keepsOverview = false
        panel = nil
        displayFrame = nil
    }

    /// The notched built-in display by default. With "Show on displays without a notch", the main display,
    /// or — when following the active display — whichever display holds the frontmost window.
    func targetScreen(for preferences: Preferences) -> NSScreen? {
        let notched = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        guard preferences.showOnExternal else { return notched }
        if preferences.followActiveDisplay, NSScreen.screens.count > 1, let active = ActiveDisplay.current() { return active }
        return notched ?? NSScreen.main
    }

    func attach(to screen: NSScreen, onKeyWindow: @escaping @MainActor @Sendable () -> Void) {
        displayFrame = screen.frame
        let hasNotch = screen.safeAreaInsets.top > 0
        let cutout: CGFloat
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            cutout = max(160, right.minX - left.maxX)
        } else { cutout = 190 }
        layout = IslandLayout(cutoutWidth: cutout, menuBarHeight: max(28, screen.safeAreaInsets.top), hasHardwareNotch: hasNotch)
        let panel = IslandPanel(contentRect: layout.panelFrame(on: screen.frame), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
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
        // Any Brim window taking the keyboard (the island, Quick Look, a Rename dialog) ends a keyboard session.
        panelKeyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onKeyWindow() }
        }
    }

    /// One delayed opportunity per app launch. Any real mount or display
    /// change supersedes it, even if the user immediately closes again.
    func prepareFirstOpening(_ prepare: @escaping @MainActor () -> Void) {
        guard panel != nil, !hasContent, !firstOpening.pending else { return }
        firstOpening.schedule(after: .milliseconds(250), perform: prepare)
    }

    func mount(edge: PointerEdge?, content: () -> IslandView) {
        guard !hasContent, let panel, let displayFrame else { return }
        firstOpening.cancel()
        hasContent = true
        let hosting = IslandHostingView(rootView: content())
        // SwiftUI's intrinsic minimum must not enlarge the collapsed NSPanel.
        hosting.sizingOptions = []
        // The panel has a fixed size. Start with its final proposal instead
        // of asking SwiftUI to lay out an empty frame during attachment.
        hosting.frame = CGRect(origin: .zero, size: panel.frame.size)
        panel.contentView = hosting
        edge?.watch(hosting)
        let frame = layout.panelFrame(on: displayFrame)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        hosting.layoutSubtreeIfNeeded()
    }

    /// Direct opens will show the panel immediately. Only speculative mounts
    /// and panels that actually left the screen need an eviction deadline.
    func scheduleEviction(unusedLaunch: Bool = false) {
        guard hasContent, panel?.isVisible == false, !eviction.pending else { return }
        // Give an unused launch host only one menu-opening interval. A pane
        // the user actually opened gets the longer quick-reopen grace period.
        let delay: Duration = unusedLaunch ? .seconds(5) : .seconds(15)
        eviction.schedule(after: delay) { [weak self] in self?.discardHiddenContent() }
    }

    /// Release only the view tree. Keep the screen geometry, pointer
    /// routing and key observer so a later interaction can mount it again.
    func discardHiddenContent() {
        firstOpening.cancel()
        guard hasContent, let panel, !panel.isVisible else { return }
        eviction.cancel()
        panel.contentView = nil
        hasContent = false
        keepsOverview = false
        // The hosting tree is gone. Give malloc a chance to return unused
        // pages after AppKit drains this event, off the animation path.
        DispatchQueue.main.async { [weak self] in
            guard self?.hasContent == false else { return }
            DispatchQueue.global(qos: .utility).async {
                _ = malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    func update(_ presentation: IslandPresentation, hideImmediately: Bool) {
        guard let panel else { return }
        if keepsOverview && (hideImmediately || presentation != .hidden) { keepsOverview = false }
        if hideImmediately {
            idleHide.cancel()
            panel.alphaValue = 0; panel.orderOut(nil)
            scheduleEviction()
        } else if presentation != .hidden {
            eviction.cancel()
            idleHide.cancel()
            if !panel.isVisible { panel.alphaValue = 1; panel.orderFrontRegardless() }
        } else if panel.isVisible && !idleHide.pending {
            // Finish the opaque 180 ms retraction, then remove the unnecessary software camera cover. Tucking in
            // for a moving desktop ends the same way, so no camera-shaped window is left to slide with it.
            idleHide.schedule(after: .milliseconds(220)) { [weak self] in
                guard let self else { return }
                self.panel?.orderOut(nil)
                self.scheduleEviction()
            }
        }
    }
}
