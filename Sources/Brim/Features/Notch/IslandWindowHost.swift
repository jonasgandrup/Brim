import SwiftUI
import AppKit

/// The nonactivating island should respond to the first click even when another app has focus.
private final class IslandHostingView: NSHostingView<IslandView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A cold, direct opening has no hover dwell in which to lay out the
/// collapsed tree. Let Core Animation start at the hardware cutout while
/// SwiftUI builds the actual pane once, at its expanded size.
private final class IslandEntrance: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func begin(on panel: NSPanel, layout: IslandLayout) {
        wantsLayer = true
        panel.contentView = self
        guard let layer else { return }
        let aperture = CALayer()
        aperture.backgroundColor = NSColor.black.cgColor
        aperture.anchorPoint = CGPoint(x: 0.5, y: 1)
        aperture.position = CGPoint(x: bounds.midX, y: bounds.maxY)
        aperture.bounds = bounds
        aperture.cornerRadius = 34
        aperture.cornerCurve = .continuous
        aperture.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer.mask = aperture
        layer.backgroundColor = NSColor.black.cgColor
        let opening = CASpringAnimation(keyPath: "bounds.size")
        opening.fromValue = NSValue(size: layout.surfaceSize(for: .hidden))
        opening.toValue = NSValue(size: layout.expandedSize)
        opening.stiffness = 340
        opening.damping = 31
        opening.duration = 0.38
        aperture.add(opening, forKey: "opening")
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        CATransaction.flush()
    }

    func install(_ view: NSView) {
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        // The real surface now supplies the opaque black and the fitted
        // corners. Leave no persistent mask or offscreen rendering pass.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = nil
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.layer?.mask = nil
        }
    }
}

/// Owns the native panel and its display geometry. A new display never inherits the
/// previous window's delayed hide or key observer.
@MainActor @Observable final class IslandWindowHost {
    private(set) var layout = IslandLayout(cutoutWidth: 190, menuBarHeight: 32, hasHardwareNotch: true)
    private(set) var panel: NSPanel?
    private(set) var displayFrame: CGRect?
    @ObservationIgnored private var eviction: Task<Void, Never>?
    @ObservationIgnored private var idleHideTask: Task<Void, Never>?
    @ObservationIgnored private(set) var hasContent = false
    @ObservationIgnored private var panelKeyObserver: NSObjectProtocol?

    func detach() {
        cancelEviction()
        idleHideTask?.cancel()
        idleHideTask = nil
        if let panelKeyObserver { NotificationCenter.default.removeObserver(panelKeyObserver) }
        panelKeyObserver = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        hasContent = false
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

    func beginDirectOpening() -> Bool {
        guard !hasContent, layout.hasHardwareNotch, let panel, !panel.isVisible,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }
        IslandEntrance(frame: CGRect(origin: .zero, size: panel.frame.size)).begin(on: panel, layout: layout)
        return true
    }

    /// Keep a stable panel for geometry and pointer routing, but don't build a
    /// SwiftUI tree for an island that has never been displayed on this screen.
    func mount(edge: PointerEdge?, content: () -> IslandView) {
        guard !hasContent, let panel, let displayFrame else { return }
        hasContent = true
        let hosting = IslandHostingView(rootView: content())
        // SwiftUI's intrinsic minimum must not enlarge the collapsed NSPanel.
        hosting.sizingOptions = []
        if let entrance = panel.contentView as? IslandEntrance {
            entrance.install(hosting)
        } else {
            panel.contentView = hosting
        }
        edge?.watch(hosting)
        let frame = layout.panelFrame(on: displayFrame)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        hosting.layoutSubtreeIfNeeded()
        // A hover may be cancelled before the panel ever becomes visible.
        if !panel.isVisible { scheduleEviction() }
    }

    private func cancelEviction() {
        eviction?.cancel()
        eviction = nil
    }

    private func scheduleEviction() {
        guard hasContent, eviction == nil else { return }
        eviction = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            self?.eviction = nil
            self?.discardHiddenContent()
        }
    }

    /// Release only the view tree. Keep the screen geometry, pointer
    /// routing and key observer so a later interaction can mount it again.
    func discardHiddenContent() {
        guard hasContent, let panel, !panel.isVisible else { return }
        cancelEviction()
        panel.contentView = nil
        hasContent = false
    }

    func update(_ presentation: IslandPresentation, hideImmediately: Bool) {
        guard let panel else { return }
        if hideImmediately {
            idleHideTask?.cancel(); idleHideTask = nil
            panel.alphaValue = 0; panel.orderOut(nil)
            scheduleEviction()
        } else if presentation != .hidden {
            cancelEviction()
            idleHideTask?.cancel(); idleHideTask = nil
            if !panel.isVisible { panel.alphaValue = 1; panel.orderFrontRegardless() }
        } else if panel.isVisible && idleHideTask == nil {
            // Finish the opaque 180 ms retraction, then remove the unnecessary software camera cover. Tucking in
            // for a moving desktop ends the same way, so no camera-shaped window is left to slide with it.
            idleHideTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self else { return }
                self.panel?.orderOut(nil); self.idleHideTask = nil
                self.scheduleEviction()
            }
        }
    }
}
