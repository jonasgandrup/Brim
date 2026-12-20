import AppKit

/// One set of registrations per island run. Menu tracking changes are
/// synchronous. Queued workspace events expire when this run stops.
@MainActor final class IslandNotifications {
    enum Event: Sendable {
        case menuDepthChanged(Int)
        case screensChanged
        case spaceChanged
        case activated(bundle: String?, isBrim: Bool)
        case screenLocked(Bool)
    }

    private var registrations: [(NotificationCenter, NSObjectProtocol)] = []
    private var generation = 0
    var active: Bool { !registrations.isEmpty }

    func start(menuCenter: NotificationCenter = .default, receive: @escaping @MainActor @Sendable (Event) -> Void) {
        guard !active else { return }
        let session = generation
        let post: @Sendable (Event) -> Void = { [weak self] event in
            Task { @MainActor in
                guard let self, self.generation == session else { return }
                receive(event)
            }
        }
        for (name, delta) in [(NSMenu.didBeginTrackingNotification, 1), (NSMenu.didEndTrackingNotification, -1)] {
            observe(menuCenter, name) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard self?.generation == session else { return }
                    receive(.menuDepthChanged(delta))
                }
            }
        }
        observe(.default, NSApplication.didChangeScreenParametersNotification) { _ in post(.screensChanged) }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { _ in post(.spaceChanged) }
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            post(.activated(bundle: app?.bundleIdentifier, isBrim: app?.processIdentifier == ProcessInfo.processInfo.processIdentifier))
        }
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            observe(DistributedNotificationCenter.default(), .init(name)) { _ in
                post(.screenLocked(name == "com.apple.screenIsLocked"))
            }
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         using handler: @escaping @Sendable (Notification) -> Void) {
        registrations.append((center, center.addObserver(forName: name, object: nil, queue: .main, using: handler)))
    }

    func stop() {
        generation += 1
        for (center, token) in registrations { center.removeObserver(token) }
        registrations.removeAll()
    }
}
