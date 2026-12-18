import AppKit

extension NSWindow {
    /// The window server's ID, or nil before the window has one. `windowNumber` is negative until a
    /// window is first shown, and converting that to `CGWindowID` traps.
    var windowID: CGWindowID? { windowNumber > 0 ? CGWindowID(exactly: windowNumber) : nil }
}

class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class IslandPanel: FloatingPanel {
    override var canBecomeKey: Bool { true }
}

/// Selects the display whose window the user is working in, from on-screen window bounds.
/// Bounds need no Screen Recording permission; titles and contents are never read.
enum ActiveDisplay {
    static func frontWindowBounds(pid: pid_t) -> CGRect? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid, (window[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 40, rect.height > 40 else { continue }
            return rect
        }
        return nil
    }
    /// Converts a Quartz window rectangle (top-left origin) to AppKit space and picks the display it covers most.
    static func frame(for windowBounds: CGRect, in frames: [CGRect]) -> CGRect? {
        guard let primary = frames.first else { return nil }
        let flipped = CGRect(x: windowBounds.minX, y: primary.maxY - windowBounds.maxY, width: windowBounds.width, height: windowBounds.height)
        let best = frames.max { $0.intersection(flipped).area < $1.intersection(flipped).area }
        return best.flatMap { $0.intersects(flipped) ? $0 : nil }
    }
    static func current() -> NSScreen? {
        let screens = NSScreen.screens
        if let app = NSWorkspace.shared.frontmostApplication, let bounds = frontWindowBounds(pid: app.processIdentifier),
           let frame = frame(for: bounds, in: screens.map(\.frame)) { return screens.first { $0.frame == frame } }
        let mouse = NSEvent.mouseLocation
        return screens.first { $0.frame.contains(mouse) }
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
