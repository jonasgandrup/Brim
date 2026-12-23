import CoreGraphics
import Foundation

/// The switcher's key tap, on a thread of its own. Every key pressed on the Mac passes through it, so while the
/// switcher is closed everything but its shortcut goes straight on, without waiting for Brim's main thread.
final class SwitcherKeyTap: @unchecked Sendable {
    /// Handed between the tap's thread and the main thread while the other one waits, so never touched by both at once.
    private struct Handoff<Value>: @unchecked Sendable { let value: Value }
    /// Tab with the switcher's modifier, and no other modifier.
    static func isTrigger(code: Int64, flags: CGEventFlags, modifier: CGEventFlags) -> Bool {
        code == 48 && flags.contains(modifier)
            && ![CGEventFlags.maskCommand, .maskAlternate, .maskControl].contains { $0 != modifier && flags.contains($0) }
    }
    private let lock = NSLock()
    private var engaged = false
    private var modifier = CGEventFlags.maskCommand
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    /// On the main thread: the shortcut, and every key while the switcher is in use.
    private let handler: @MainActor (CGEventType, CGEvent) -> Bool
    private let onDisabled: @MainActor () -> Void
    init(handler: @escaping @MainActor (CGEventType, CGEvent) -> Bool, onDisabled: @escaping @MainActor () -> Void) {
        self.handler = handler; self.onDisabled = onDisabled
    }
    var running: Bool { lock.withLock { port != nil } }
    func update(engaged: Bool, modifier: CGEventFlags) { lock.withLock { self.engaged = engaged; self.modifier = modifier } }

    /// False when macOS refuses the tap (Accessibility or Input Monitoring is off).
    func start() -> Bool {
        guard !running else { return true }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            return Unmanaged<SwitcherKeyTap>.fromOpaque(context).takeUnretainedValue().receive(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask), callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else { return false }
        lock.withLock { self.port = port }
        let ready = DispatchSemaphore(value: 0)
        let handoff = Handoff(value: (port, source))
        let thread = Thread { [self] in
            let (port, source) = handoff.value
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, source, .commonModes)
            lock.withLock { runLoop = loop }
            ready.signal()
            CGEvent.tapEnable(tap: port, enable: true)
            // Returns once the tap is invalidated and its source leaves the run loop.
            CFRunLoopRun()
        }
        thread.name = "Brim key tap"; thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }
    func stop() {
        let (port, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer { self.port = nil; self.runLoop = nil }
            return (self.port, self.runLoop)
        }
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        if let loop { CFRunLoopStop(loop) }
    }
    private func receive(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = lock.withLock({ port }) { CGEvent.tapEnable(tap: port, enable: true) }
            DispatchQueue.main.async { [onDisabled] in MainActor.assumeIsolated { onDisabled() } }
            return false
        }
        let (engaged, modifier) = lock.withLock { (self.engaged, self.modifier) }
        guard engaged || (type == .keyDown && Self.isTrigger(code: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags, modifier: modifier)) else { return false }
        let handoff = Handoff(value: event)
        return DispatchQueue.main.sync { MainActor.assumeIsolated { handler(type, handoff.value) } }
    }
}
