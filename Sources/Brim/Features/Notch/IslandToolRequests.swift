import Foundation

/// A menu action or shortcut runs on the next main actor turn. Keep only the
/// latest request during a desktop transition or lock, and consume it once.
@MainActor final class IslandToolRequests {
    struct Request {
        let tool: ToolShortcuts.Tool
        let fromKeyboard: Bool
        fileprivate let expires: TimeInterval
    }

    private var pending: Request?
    private var delivery: Task<Void, Never>?

    func submit(_ tool: ToolShortcuts.Tool, fromKeyboard: Bool,
                now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                deliver: @escaping @MainActor () -> Void) {
        cancel()
        pending = Request(tool: tool, fromKeyboard: fromKeyboard, expires: now + 5)
        delivery = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.delivery = nil
            deliver()
        }
    }

    func take(hasPanel: Bool, availability: IslandAvailability,
              now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Request? {
        guard let pending else { return nil }
        guard hasPanel, availability != .hiddenByUser, now < pending.expires else {
            cancel()
            return nil
        }
        guard availability == .ready else { return nil }
        cancel()
        return pending
    }

    func cancel() {
        delivery?.cancel()
        delivery = nil
        pending = nil
    }
}
