import Foundation
import Observation
import ServiceManagement

/// Service Management can take tens of milliseconds to answer. Start the
/// read before laying out Settings and share it with activation callbacks.
@MainActor @Observable
final class LoginItem {
    struct Status: Equatable, Sendable {
        let enabled: Bool
        let requiresApproval: Bool

        static func current() -> Self {
            let status = SMAppService.mainApp.status
            return Self(enabled: status == .enabled, requiresApproval: status == .requiresApproval)
        }
    }

    private(set) var status: Status?
    private(set) var message: String?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let read: @Sendable () -> Status

    init(read: @escaping @Sendable () -> Status = { Status.current() }) {
        self.read = read
    }

    func refresh() {
        guard pending == nil else { return }
        let query = Task.detached(priority: .userInitiated) { [read] in read() }
        pending = Task { [weak self] in
            let value = await query.value
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.apply(value)
        }
    }

    func waitForInitialStatus() async {
        if status == nil { await pending?.value }
    }

    func setEnabled(_ enabled: Bool) {
        // An older activation read must never undo a newer user choice.
        pending?.cancel()
        pending = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            let value = read()
            apply(value)
            if value.requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { apply(read(), error: error.localizedDescription) }
    }

    private func apply(_ value: Status, error: String? = nil) {
        status = value
        message = error ?? (value.requiresApproval ? String(localized: "Approve Brim in System Settings → General → Login Items.") : nil)
    }
}
