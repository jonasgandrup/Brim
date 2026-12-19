import AppKit
import SwiftUI
import ScreenCaptureKit

enum LidFoldReadiness: Equatable {
    case disabled, permissionNeeded, reduceMotion, sensorUnavailable, openLid, ready
    static func resolve(enabled: Bool, screenRecording: Bool, reduceMotion: Bool, angle: Double?) -> Self {
        if !enabled { return .disabled }
        if !screenRecording { return .permissionNeeded }
        if reduceMotion { return .reduceMotion }
        guard let angle, angle.isFinite else { return .sensorUnavailable }
        return angle < 30 ? .openLid : .ready
    }
    var message: String {
        switch self {
        case .disabled: String(localized: "Turn on Lid Fold above.")
        case .permissionNeeded: String(localized: "Screen Recording permission is needed for Brim to fold your desktop.")
        case .reduceMotion: String(localized: "Paused while macOS Reduce Motion is enabled.")
        case .sensorUnavailable: String(localized: "Waiting for a compatible hinge sensor. Check the sensor status above.")
        case .openLid: String(localized: "Open the lid to your normal working angle. Brim calibrates automatically.")
        case .ready: String(localized: "Close the lid slowly to see the fold. Reopening reverses it.")
        }
    }
}

enum LidCaptureCheck: Equatable {
    case unverified, checking, verified, failed(String)
    var title: String {
        switch self {
        case .unverified, .checking: String(localized: "Checking desktop access…")
        case .verified: String(localized: "Ready")
        case .failed: String(localized: "Desktop capture needs attention")
        }
    }
}

struct LidSetupStatus: Equatable {
    let title: String
    let detail: String
    let ready: Bool
    init(readiness: LidFoldReadiness, capture: LidCaptureCheck) {
        ready = readiness == .ready && capture == .verified
        switch readiness {
        case .disabled: title = String(localized: "Off"); detail = String(localized: "Turn on Lid Fold to get started.")
        case .permissionNeeded: title = String(localized: "Allow desktop access"); detail = String(localized: "Allow Screen Recording for Brim so it can fold your desktop.")
        case .reduceMotion: title = String(localized: "Paused by Reduce Motion"); detail = String(localized: "Turn off Reduce Motion in macOS Accessibility settings to use the fold.")
        case .sensorUnavailable: title = String(localized: "Checking the hinge sensor"); detail = String(localized: "A compatible MacBook hinge sensor is required.")
        case .openLid: title = String(localized: "Open your MacBook"); detail = String(localized: "Open the lid normally. Calibration is automatic.")
        case .ready:
            title = capture.title
            switch capture {
            case .unverified, .checking: detail = String(localized: "Checking that Brim can capture the built-in display.")
            case .verified: detail = String(localized: "Close the lid slowly to see the fold. Opening it reverses the effect.")
            case .failed(let message): detail = message
            }
        }
    }
}

@MainActor @Observable
final class LidEffectService {
    /// Injected by the app so every check shares one permission truth (preflight or a real capture probe).
    var hasScreenAccess: @MainActor () -> Bool = { CGPreflightScreenCaptureAccess() }
    var style: LidFoldStyle = .duo
    var angle: Double?
    var referenceAngle: Double?
    var progress: Double = 0
    private(set) var renderedProgress: Double = 0
    private var snapshotReadyAt: Date?
    var status = String(localized: "Off")
    var snapshot: NSImage?
    var captureMessage: String?
    private(set) var captureCheck = LidCaptureCheck.unverified
    private var setupProbeTask: Task<Void, Never>?
    private var probes = 0
    private let reader = LidAngleReader()
    private var task: Task<Void, Never>?
    private var readerCloseTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []
    /// While the Mac is locked or its displays sleep, the hinge isn't read at all; the loop waits here until both end.
    private var suspended: Bool { locked || displaysAsleep }
    @ObservationIgnored private var idleRead: Task<Double?, Never>?
    private var locked = false { didSet { suspensionChanged() } }
    private var displaysAsleep = false { didSet { suspensionChanged() } }
    private func suspensionChanged() {
        if suspended { idleRead?.cancel() } else { wakeReader() }
    }
    private var resume: CheckedContinuation<Void, Never>?
    private func wakeReader() { resume?.resume(); resume = nil }
    private var captureAttempted = false
    private var captureRetryAfter = Date.distantPast
    private var generation = 0
    private var lastSeenAngle: Double?
    private var lastMovedAt = Date()

    func start() {
        guard task == nil else { return }
        generation += 1
        let currentGeneration = generation
        status = String(localized: "Checking hinge sensor…")
        // A sensor that couldn't be opened leaves them in place for the next try; they're installed once.
        if observers.isEmpty { installObservers() }
        let closing = readerCloseTask
        task = Task { [weak self, reader] in
            await closing?.value
            guard !Task.isCancelled else { return }
            if let error = await reader.open() {
                guard !Task.isCancelled, self?.generation == currentGeneration else { return }
                self?.status = error; self?.task = nil; return
            }
            var lastAngle: Double?
            var movingUntil = Date.distantPast
            var failures = 0
            var restingAngle: Double?
            while !Task.isCancelled {
                guard let self, self.generation == currentGeneration else { break }
                if self.suspended {
                    await withCheckedContinuation { self.resume = $0 }
                    continue
                }
                let sample: Double?
                if let resting = restingAngle {
                    restingAngle = nil
                    let read = Task { await reader.waitForMovement(from: resting) }
                    self.idleRead = read
                    sample = await read.value
                    guard !Task.isCancelled, self.generation == currentGeneration else { break }
                    self.idleRead = nil
                    if read.isCancelled { continue }
                } else {
                    sample = await reader.read()
                }
                guard !Task.isCancelled, self.generation == currentGeneration else { break }
                guard !self.suspended else { continue }
                if let angle = sample {
                    failures = 0
                    if let lastAngle, abs(angle - lastAngle) >= 0.5 { movingUntil = Date().addingTimeInterval(0.8) }
                    lastAngle = angle
                    self.update(angle: angle)
                } else {
                    failures += 1
                    if failures >= 8 {
                        self.progress = 0; self.panel?.orderOut(nil)
                        self.angle = nil; self.status = String(localized: "Hinge readings unavailable. Effect paused.")
                        self.snapshot = nil; self.captureAttempted = false; self.captureTask?.cancel()
                    }
                }
                // Quick only when there's a fold to draw; without Screen Recording or with Reduce Motion, a slow read
                // still keeps the angle in Settings live.
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, access = self.hasScreenAccess()
                let canFold = access && !reduceMotion
                let moving = Date() < movingUntil
                if canFold, !moving, let sample, self.atRest(angle: sample) {
                    restingAngle = sample
                } else {
                    let interval: Duration = !canFold ? .seconds(1) : moving ? .seconds(1.0 / 60) : HingeMotion.restingInterval
                    try? await Task.sleep(for: interval)
                }
            }
        }
    }
    func stop() {
        // An unopened reader needs no asynchronous close on each settings edit.
        guard task != nil || !observers.isEmpty else { return }
        setupProbeTask?.cancel(); setupProbeTask = nil; captureCheck = .unverified
        idleRead?.cancel(); idleRead = nil
        generation += 1; task?.cancel(); task = nil; locked = false; displaysAsleep = false; wakeReader()
        captureTask?.cancel(); captureTask = nil
        panel?.orderOut(nil); panel = nil; progress = 0; snapshot = nil
        angle = nil; referenceAngle = nil; status = String(localized: "Off"); captureAttempted = false
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        readerCloseTask = Task { [reader] in await reader.close() }
    }
    /// Verify the same real desktop capture used by the fold, without drawing an overlay.
    /// The image is discarded immediately; an API permission flag alone never means Ready.
    func verifyDesktopCapture(force: Bool = false) {
        guard task != nil, !suspended, angle != nil, hasScreenAccess(),
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !AppEnvironment.isSmokeTest, setupProbeTask == nil,
              force || captureCheck == .unverified else { return }
        let ticket = generation
        probes += 1
        let probe = probes
        captureCheck = .checking
        setupProbeTask = Task { [weak self] in
            guard let self else { return }
            // Only this probe's own handle: one cancelled while another began mustn't let go of the new one.
            defer { if self.probes == probe { self.setupProbeTask = nil } }
            do {
                _ = try await self.desktopImage()
                guard !Task.isCancelled, self.generation == ticket else { return }
                // Finished as the displays slept: asked again on wake rather than left spinning.
                guard !self.suspended else { self.captureCheck = .unverified; return }
                self.captureCheck = .verified; self.captureMessage = nil
            } catch {
                guard !Task.isCancelled, self.generation == ticket else { return }
                self.captureCheck = .failed(error.localizedDescription)
            }
        }
    }
    // A held partial fold still needs calibration, capture retries and animation.
    // After wake, referenceAngle is nil until a fresh reading establishes it.
    private func atRest(angle: Double) -> Bool {
        self.angle == angle && referenceAngle == angle && progress == 0 &&
            snapshot == nil && !captureAttempted
    }

    func update(angle: Double, now: Date = Date()) {
        if atRest(angle: angle) {
            if captureCheck == .unverified { verifyDesktopCapture() }
            return
        }
        if self.angle != angle {
            self.angle = angle
            status = String(localized: "Live hinge · \(Int(angle))°")
        }
        if lastSeenAngle.map({ abs($0 - angle) >= 1 }) ?? true { lastSeenAngle = angle; lastMovedAt = now }
        // Establish the real resting angle before drawing anything. Never start with a frozen overlay.
        let peak = HingeMotion.openReference(angle: angle, previous: referenceAngle)
        let reference = HingeMotion.settledReference(angle: angle, reference: peak, stillFor: now.timeIntervalSince(lastMovedAt))
        if referenceAngle != reference { referenceAngle = reference }
        let next = HingeMotion.progress(angle: angle, reference: reference)
        verifyDesktopCapture()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            progress = 0; panel?.orderOut(nil); snapshot = nil; captureAttempted = false
            captureTask?.cancel(); return
        }
        guard !AppEnvironment.isSmokeTest else { return }
        if progress != next { progress = next }
        // Enter from an exactly flat snapshot if capture arrives after the lid has begun moving.
        // Subsequent sensor samples catch up smoothly, rather than jumping to an already folded pose.
        if let snapshotReadyAt, snapshot != nil {
            renderedProgress = next * min(1, max(0, Date().timeIntervalSince(snapshotReadyAt) / 0.12))
        } else { renderedProgress = 0 }
        let movingClosed = (referenceAngle ?? angle) - angle > 2
        if !movingClosed {
            panel?.orderOut(nil); snapshot = nil; captureAttempted = false
            captureTask?.cancel(); return
        }
        guard !suspended else { return }
        // A real desktop transform requires a captured image. Never substitute a blur-only imitation.
        guard hasScreenAccess() else {
            panel?.orderOut(nil); snapshot = nil
            captureMessage = String(localized: "Enable Screen Recording for Brim in macOS System Settings → Privacy & Security → Screen & System Audio Recording.")
            return
        }
        if panel == nil { makePanel() }
        if !captureAttempted && Date() >= captureRetryAfter { captureAttempted = true; captureDesktop() }
        let visible = next > 0.001 && snapshot != nil
        if let panel, panel.isVisible != visible {
            if visible { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
        }
    }
    private var builtInScreen: NSScreen? {
        NSScreen.screens.first { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return CGDisplayIsBuiltin(id) != 0
        }
    }
    private func makePanel() {
        guard let screen = builtInScreen else { return }
        let panel = FloatingPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false
        panel.ignoresMouseEvents = true; panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let view = NSHostingView(rootView: LidEffectView(service: self))
        view.sizingOptions = []; panel.contentView = view; panel.setFrame(screen.frame, display: true)
        self.panel = panel
    }
    private enum CaptureFailure: LocalizedError {
        case noBuiltInDisplay
        var errorDescription: String? { String(localized: "The built-in display is unavailable. Open your MacBook and try again.") }
    }
    private func desktopImage() async throws -> NSImage {
        guard let screen = builtInScreen,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { throw CaptureFailure.noBuiltInDisplay }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureFailure.noBuiltInDisplay }
        try Task.checkCancellation()
        let ownOverlayIDs = Set(NSApp.windows.filter { $0.level.rawValue >= NSWindow.Level.statusBar.rawValue }.compactMap(\.windowID))
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { ownOverlayIDs.contains($0.windowID) })
        let config = SCStreamConfiguration()
        // SCDisplay measures in points; the image needs the panel's pixels to stay sharp when the fold starts flat.
        config.width = min(Int(CGFloat(display.width) * screen.backingScaleFactor), 3840)
        config.height = Int(Double(config.width) * Double(display.height) / Double(max(display.width, 1)))
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return NSImage(cgImage: image, size: screen.frame.size)
    }
    private func captureDesktop() {
        let currentGeneration = generation
        captureTask?.cancel()
        captureTask = Task { [weak self] in
            guard let self else { return }
            do {
                let image = try await self.desktopImage()
                guard !Task.isCancelled, self.generation == currentGeneration, !self.suspended, hasScreenAccess() else { return }
                self.renderedProgress = 0; self.snapshotReadyAt = Date()
                self.snapshot = image; self.captureCheck = .verified; self.captureMessage = nil
                if self.progress > 0.001 { self.panel?.orderFrontRegardless() }
            } catch {
                guard !Task.isCancelled, self.generation == currentGeneration else { return }
                self.captureAttempted = false; self.captureRetryAfter = Date().addingTimeInterval(3)
                self.captureCheck = .failed(error.localizedDescription)
                self.captureMessage = String(localized: "Desktop capture failed. Check the setup status above.")
                self.panel?.orderOut(nil)
            }
        }
    }
    private func installObservers() {
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            observers.append(DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] note in
                let locked = note.name.rawValue.hasSuffix("IsLocked")
                Task { @MainActor in self?.locked = locked; self?.resetVisuals() }
            })
        }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let asleep = note.name == NSWorkspace.screensDidSleepNotification
                Task { @MainActor in self?.displaysAsleep = asleep }
            })
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.resetVisuals() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.resetVisuals(); self?.panel = nil }
        })
    }
    private func resetVisuals() {
        idleRead?.cancel()
        // A check that already has its answer keeps it: locking or waking doesn't need the whole desktop captured
        // again just for Settings. A real fold capture updates it anyway.
        if captureCheck == .checking { captureCheck = .unverified }
        setupProbeTask?.cancel(); setupProbeTask = nil
        progress = 0; renderedProgress = 0; snapshotReadyAt = nil; referenceAngle = nil; snapshot = nil; captureAttempted = false; captureRetryAfter = .distantPast
        captureTask?.cancel(); panel?.orderOut(nil)
    }
}

private struct LidEffectView: View {
    let service: LidEffectService
    var body: some View {
        Group {
            if let snapshot = service.snapshot {
                DesktopFoldView(snapshot: snapshot, progress: service.renderedProgress, style: service.style)
            }
        }.animation(.smooth(duration: 0.09, extraBounce: 0), value: service.renderedProgress)
            .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}
