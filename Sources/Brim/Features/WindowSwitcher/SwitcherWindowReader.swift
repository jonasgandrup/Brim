import AppKit
import ApplicationServices

/// Accessibility has no public window number, so previews used to be matched by title and position,
/// which fails whenever an app reports a different title to each API. `_AXUIElementGetWindow` is the
/// long-standing call window managers use for this; it's looked up at runtime and simply skipped if absent.
enum AXWindowNumber {
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let function: GetWindow? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: GetWindow.self) }
    static func of(_ element: AXUIElement) -> CGWindowID? {
        guard let function else { return nil }
        var id: CGWindowID = 0
        return function(element, &id) == .success && id != 0 ? id : nil
    }
}

extension SwitcherOrder {
    /// Reading window numbers and their stacking order needs no permission.
    nonisolated static func currentStack() -> [CGWindowID: Int] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        var stack: [CGWindowID: Int] = [:]
        for window in list where window[kCGWindowLayer as String] as? Int == 0 {
            if let id = window[kCGWindowNumber as String] as? CGWindowID, stack[id] == nil { stack[id] = stack.count }
        }
        return stack
    }
}

enum SwitcherWindowReader {
    /// Plain window data read off the main thread; Accessibility calls can stall on unresponsive apps.
    struct RawWindow: @unchecked Sendable {
        let element: AXUIElement
        let pid: pid_t
        let title: String?
        let frame: CGRect
        let minimized: Bool
        let windowID: CGWindowID?
    }

    private static let fields = [kAXSubroleAttribute, kAXMinimizedAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute]

    private static func scan(pids: [pid_t], includeMinimized: Bool) -> [RawWindow] {
        var result: [RawWindow] = []
        for pid in pids {
            guard !Task.isCancelled else { return [] }
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, 0.06)
            guard let elements = AXAttributes.read(application, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for element in elements {
                guard !Task.isCancelled else { return [] }
                AXUIElementSetMessagingTimeout(element, 0.06)
                guard let window = AXAttributes(element, fields) else { continue }
                let subrole = window[kAXSubroleAttribute] as? String
                guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { continue }
                let minimized = window[kAXMinimizedAttribute] as? Bool ?? false
                if minimized && !includeMinimized { continue }
                let origin = window.point(kAXPositionAttribute) ?? .zero, size = window.size(kAXSizeAttribute) ?? .zero
                guard size.width > 80, size.height > 50 else { continue }
                result.append(RawWindow(element: element, pid: pid, title: window[kAXTitleAttribute] as? String,
                                        frame: CGRect(origin: origin, size: size), minimized: minimized, windowID: AXWindowNumber.of(element)))
            }
        }
        return result
    }
    /// One immutable ordering snapshot for the entire scan. Only the creation of
    /// observable window models and interaction with NSRunningApplication need the main actor.
    @concurrent static func read(pids: [pid_t], order: SwitcherOrder, includeMinimized: Bool) async -> [RawWindow] {
        let sorted = pids.sorted { order.rank($0) < order.rank($1) }
        let raw = scan(pids: sorted, includeMinimized: includeMinimized)
        guard !Task.isCancelled, !raw.isEmpty else { return [] }
        let positions = SwitcherOrder.positions(windowIDs: raw.map(\.windowID), appRanks: raw.map { order.rank($0.pid) },
                                                stack: SwitcherOrder.currentStack())
        return positions.map { raw[$0] }
    }
}
