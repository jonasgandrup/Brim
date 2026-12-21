import AppKit

/// Own the AppKit tokens for one island session. Only local events can
/// be consumed. A new global subscription invalidates queued callbacks.
@MainActor final class IslandEventMonitors {
    private var local: Any?
    private var global: Any?
    var tracksMovement: Bool { global != nil && mouseEvents.contains(.mouseMoved) }
    private var generation = 0
    private(set) var mouseEvents: NSEvent.EventTypeMask = []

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
        if files { events.formUnion([.leftMouseDown, .leftMouseDragged, .leftMouseUp]) }
        if expanded { events.formUnion([.leftMouseDown, .rightMouseDown, .leftMouseUp]) }
        if bareNotch { events.insert(.leftMouseDown) }
        return events
    }

    func monitor(_ events: NSEvent.EventTypeMask, handle: @escaping @MainActor (NSEvent) -> Void) {
        guard events != mouseEvents else { return }
        removeGlobal()
        guard !events.isEmpty else { return }
        let session = generation
        global = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated {
                if self?.generation == session { handle(event) }
            }
        }
        mouseEvents = events
    }

    private func removeGlobal() {
        generation += 1
        if let global { NSEvent.removeMonitor(global) }
        global = nil
        mouseEvents = []
    }

    func stop() {
        removeGlobal()
        if let local { NSEvent.removeMonitor(local) }
        local = nil
    }
}
