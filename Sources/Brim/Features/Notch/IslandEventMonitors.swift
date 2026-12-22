import AppKit

/// Own the AppKit tokens for one island session. Only local events can
/// be consumed. A new global subscription invalidates queued callbacks.
@MainActor final class IslandEventMonitors {
    private var local: Any?
    // File drag tracking spans both presentations. Keep those events on
    // one monitor so opening and closing only change the interaction mask.
    private static let dragMask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
    private let files = GlobalMonitor()
    private let interaction = GlobalMonitor()
    var mouseEvents: NSEvent.EventTypeMask { files.events.union(interaction.events) }
    var tracksMovement: Bool { interaction.installed && interaction.events.contains(.mouseMoved) }

    func start(handle: @escaping @MainActor (NSEvent) -> Bool) {
        guard local == nil else { return }
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .leftMouseDragged,
                                            .leftMouseUp, .mouseMoved, .scrollWheel, .pressure, .keyDown]
        local = NSEvent.addLocalMonitorForEvents(matching: events) { event in
            let consumed = MainActor.assumeIsolated { handle(event) }
            return consumed ? nil : event
        }
    }

    /// Files need to see drag starts, an expanded island needs outside clicks,
    /// and an invisible island can only be opened by a left click.
    static func mouseEvents(files: Bool, expanded: Bool, bareNotch: Bool) -> NSEvent.EventTypeMask {
        var events: NSEvent.EventTypeMask = []
        if files { events.formUnion(dragMask) }
        if expanded { events.formUnion([.leftMouseDown, .rightMouseDown, .leftMouseUp]) }
        if bareNotch { events.insert(.leftMouseDown) }
        return events
    }

    func monitor(_ events: NSEvent.EventTypeMask, handle: @escaping @MainActor (NSEvent) -> Void) {
        let persistent = events.contains(.leftMouseDragged) ? events.intersection(Self.dragMask) : []
        files.update(persistent, handle: handle)
        interaction.update(events.subtracting(persistent), handle: handle)
    }

    func stop() {
        files.stop()
        interaction.stop()
        if let local { NSEvent.removeMonitor(local) }
        local = nil
    }

    @MainActor private final class GlobalMonitor {
        private var token: Any?
        private var generation = 0
        private(set) var events: NSEvent.EventTypeMask = []
        var installed: Bool { token != nil }

        func update(_ mask: NSEvent.EventTypeMask, handle: @escaping @MainActor (NSEvent) -> Void) {
            guard mask != events else { return }
            stop()
            guard !mask.isEmpty else { return }
            let session = generation
            token = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                MainActor.assumeIsolated {
                    if self?.generation == session { handle(event) }
                }
            }
            events = mask
        }

        func stop() {
            generation += 1
            if let token { NSEvent.removeMonitor(token) }
            token = nil
            events = []
        }
    }
}
