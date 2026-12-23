import ApplicationServices

/// What the switcher asks of the chosen window, off the main thread: an app that hangs keeps each question waiting for
/// its whole timeout, and that must hold up neither the island nor the keys the switcher is still handling.
/// Nothing here changes once made, and Accessibility elements can be used from any thread.
struct SwitcherWindowActions: @unchecked Sendable {
    private let window: AXUIElement
    private let application: AXUIElement
    init(window: AXUIElement, pid: pid_t) {
        self.window = window; application = AXUIElementCreateApplication(pid)
        // Brief, not the six-second default.
        AXUIElementSetMessagingTimeout(window, 0.25); AXUIElementSetMessagingTimeout(application, 0.25)
    }
    /// Stops between questions once another window has been chosen instead.
    @concurrent func bringForward(restoring minimized: Bool) async {
        if minimized { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        guard !Task.isCancelled else { return }
        AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        raise()
    }
    /// True when the window already has the focus; otherwise raises it again.
    @concurrent func raiseUnlessFocused() async -> Bool {
        if let focused = AXAttributes.read(application, kAXFocusedWindowAttribute), CFEqual(focused, window) { return true }
        raise()
        return false
    }
    @concurrent func close() async {
        guard let button = AXAttributes.element(window, kAXCloseButtonAttribute) else { return }
        // The button is an element of its own, with a timeout of its own.
        AXUIElementSetMessagingTimeout(button, 0.25)
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }
    private func raise() {
        guard !Task.isCancelled else { return }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }
}
