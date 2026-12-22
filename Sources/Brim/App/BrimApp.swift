import SwiftUI
import AppKit

@main
@MainActor
enum BrimApp {
    private static let delegate = AppDelegate()
    static func main() {
        // Writing to a helper process that just exited must fail with an error, not terminate Brim.
        signal(SIGPIPE, SIG_IGN)
        let application = NSApplication.shared
        if application.activationPolicy() != .accessory { application.setActivationPolicy(.accessory) }
        application.delegate = delegate
        application.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var statusBar: StatusBarController?
    /// Links that started Brim arrive before it's ready: acting then would fill the shelf and pins ahead of what they
    /// load from disk, and the saved ones would be lost. They wait until the island is up.
    private var ready = false
    private var waitingLinks: [URL] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
        let model = BrimAppModel.shared
        statusBar = StatusBarController(model: model)
        model.start()
        ready = true; follow(waitingLinks); waitingLinks = []
        if AppEnvironment.printsLidDiagnostics {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                await model.login.waitForInitialStatus()
                model.permissions.refresh()
                let values: [String: Any] = ["screenRecording": model.permissions.screenRecording, "captureWorks": await PermissionService.captureWorks(),
                    "screenRecordingPreflight": CGPreflightScreenCaptureAccess(), "accessibility": AXIsProcessTrusted(),
                    "reduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                    "foldEnabled": model.preferences.lidEffectEnabled,
                    "hingeStatus": model.lid.status, "angle": model.lid.angle as Any? ?? NSNull(),
                    "referenceAngle": model.lid.referenceAngle as Any? ?? NSNull(),
                    "readiness": model.lidFoldReadiness.message, "captureCheck": model.lid.captureCheck.title, "launchAtLogin": model.login.status?.enabled ?? false]
                if let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]),
                   let text = String(data: data, encoding: .utf8) { print(text) }
                NSApp.terminate(nil)
            }
            return
        }
        if !AppEnvironment.isSmokeTest { model.updates.setAutomatic(model.preferences.automaticUpdateChecks) }
        if let page = AppEnvironment.reopensSettingsPage.flatMap(SettingsPage.init(rawValue:)) { model.openSettings(page: page) }
        else if !UserDefaults.standard.bool(forKey: "hasLaunched") || AppEnvironment.opensSettings || AppEnvironment.isSmokeTest {
            let firstLaunch = !UserDefaults.standard.bool(forKey: "hasLaunched") && !AppEnvironment.isSmokeTest
            if !AppEnvironment.isSmokeTest { UserDefaults.standard.set(true, forKey: "hasLaunched") }
            model.openSettings(page: firstLaunch ? .welcome : nil)
        }
        #if DEBUG
        if AppEnvironment.isSmokeTest {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                await model.exportSmokeTest()
                NSApp.terminate(nil)
            }
        }
        #endif
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    /// `brim://` links from Shortcuts, scripts or other apps.
    func application(_ application: NSApplication, open urls: [URL]) {
        if ready { follow(urls) } else { waitingLinks += urls }
    }
    private func follow(_ urls: [URL]) {
        for url in urls {
            guard let command = BrimCommand(url: url) else { Log.app.notice("Ignored unknown link \(url.absoluteString, privacy: .private)"); continue }
            BrimAppModel.shared.perform(command)
        }
    }
    func applicationWillTerminate(_ notification: Notification) { BrimAppModel.shared.stop() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        BrimAppModel.shared.openSettings(); return true
    }
}

@MainActor @Observable
final class BrimAppModel {
    static let shared = BrimAppModel()
    let preferences = Preferences(defaults: AppEnvironment.defaults)
    let updates = SoftwareUpdates()
    let permissions = PermissionService()
    let status = SystemStatus()
    let media = MediaService()
    let notch = NotchController()
    let switcher = WindowSwitcher()
    let toolShortcuts = ToolShortcuts()
    let scale = NativeWeighing()
    let lock = LockScreenService()
    let lid = LidEffectService()
    var lidFoldReadiness: LidFoldReadiness {
        .resolve(enabled: preferences.lidEffectEnabled, screenRecording: permissions.screenRecording,
                 reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, angle: lid.angle)
    }
    var lidSetupStatus: LidSetupStatus { .init(readiness: lidFoldReadiness, capture: lid.captureCheck) }
    var page: SettingsPage = .general {
        didSet {
            guard page != oldValue else { return }
            islandSection = nil
            if settingsWindow?.isVisible == true { refreshSettingsPage() }
        }
    }
    /// An Island sub-page, or nil for the page itself.
    var islandSection: IslandSection?
    let login = LoginItem()
    // A window can be shown before AppKit grants the activation request.
    @ObservationIgnored var prepareWindowCommands: (() -> Void)?
    private(set) var settingsWindow: BrimSettingsWindow?
    private(set) var scaleWindow: NSWindow?
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var servicePlan: ServicePlan?
    @ObservationIgnored private var observationGeneration = 0
    private init() {
        lid.hasScreenAccess = { [permissions] in permissions.screenRecording }
        switcher.hasScreenAccess = { [permissions] in permissions.screenRecording }
        permissions.onAccessibilityGranted = { [weak self] in self?.apply() }
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.needsPermissions { self.permissions.refresh() }
                if self.preferences.lidEffectEnabled { self.lid.verifyDesktopCapture() }
                if self.preferences.switcherEnabled { self.switcher.configure(preferences: self.preferences) }
                if self.preferences.calendarPreview { self.notch.calendar.recheckAccess() }
                if self.settingsWindow?.isVisible == true && self.page.showsLogin { self.login.refresh() }
            }
        }
    }
    private var needsPermissions: Bool {
        preferences.switcherEnabled || preferences.lidEffectEnabled ||
            (page.showsPermissions && settingsWindow?.isVisible == true)
    }

    private func refreshSettingsPage() {
        if page.showsLogin { login.refresh() }
        if page.showsPermissions { permissions.refresh() }
    }

    func start() {
        guard !active else { return }
        active = true
        preferences.applyAppearance()
        if AppEnvironment.printsLidDiagnostics { login.refresh() }
        apply()
        if !AppEnvironment.printsLidDiagnostics {
            notch.prepareFirstOpening { [weak self] in
                self?.settingsWindow?.isVisible != true && self?.scaleWindow?.isVisible != true
            }
        }
    }

    /// Observation fires before the first write. Compare the finished preset
    /// next turn. Ignore callbacks left over from an explicit apply or stop.
    func apply(force: Bool = true) {
        observationGeneration += 1
        let generation = observationGeneration
        let next = withObservationTracking {
            ServicePlan(preferences)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.active, self.observationGeneration == generation else { return }
                self.apply(force: false)
            }
        }
        let prior = servicePlan
        if let prior, prior.switcher != nil && prior.switcher != next.switcher { switcher.stop() }
        if let prior, prior.automaticUpdates != next.automaticUpdates && !AppEnvironment.isSmokeTest {
            updates.setAutomatic(next.automaticUpdates)
        }
        configure(next, previous: force ? nil : prior)
    }

    private func configure(_ next: ServicePlan, previous old: ServicePlan?) {
        servicePlan = next
        if needsPermissions && (old == nil || old?.switcher != next.switcher || old?.lid != next.lid) {
            permissions.refresh()
        }
        if old == nil || old?.watchAudio != next.watchAudio {
            if let watch = next.watchAudio { status.start(watchAudio: watch) } else { status.stop() }
        }
        if old == nil || old?.island != next.island {
            if next.island != nil {
                notch.start(preferences: preferences, status: status, media: media,
                            onOpenSettings: { [weak self] in self?.openSettings(page: .notch) })
            } else { notch.turnOff() }
        }
        if old == nil || old?.media != next.media {
            media.playerAccess = next.media?.playerAccess ?? false
            if next.media != nil { media.start() } else { media.stop() }
        }
        if old == nil || old?.shortcuts != next.shortcuts {
            toolShortcuts.configure(enabled: next.shortcuts != nil, sections: preferences.sectionShortcuts,
                                    modifiers: preferences.toolShortcutModifiers) { [weak self] tool in
                self?.notch.openTool(tool, fromKeyboard: true)
            }
        }
        if old == nil || old?.switcher != next.switcher {
            switcher.onVisibilityChanged = { [weak self] visible in self?.notch.setSwitcherOverlayActive(visible) }
            switcher.configure(preferences: preferences)
        }
        if old == nil || old?.lid != next.lid {
            if let style = next.lid { lid.style = style; lid.start() } else { lid.stop() }
        }
        if !next.scale && old?.scale != false { scaleWindow?.close(); scale.stop() }
    }
    func perform(_ command: BrimCommand) {
        let islandReady = preferences.notchEnabled
        switch command {
        case .open(let tool):
            guard islandReady else { openSettings(page: .notch); return }
            if let tool { notch.openTool(tool) } else { notch.openInContext() }
        case .startTimer(let minutes): if islandReady { notch.startTimer(minutes: minutes) }
        case .cancelTimer: notch.countdown.cancel()
        case .startFocus: if islandReady { notch.startFocus() }
        case .pinClipboard: if islandReady { notch.pinClipboard() }
        case .presentation(let enabled): if islandReady { notch.setPresentationMode(enabled ?? !notch.manualPresentation) }
        case .message(let text, let symbol): notch.showFeedback(text, symbol: symbol, tint: .white, seconds: 4)
        case .addToShelf(let url):
            guard islandReady, notch.shows(.files), notch.shelf.add([url]) > 0 else { return }
            notch.openShelfFromMenu()
        case .activity(let id, let title, let symbol, let progress):
            if islandReady { notch.activities.update(id: id, title: title, symbol: symbol, progress: progress) }
        case .endActivity(let id, let title, let finished): notch.activities.end(id: id, title: title, finished: finished)
        case .settings: openSettings()
        }
    }
    func stop() {
        active = false
        servicePlan = nil
        observationGeneration += 1
        updates.setAutomatic(false)
        toolShortcuts.stop(); scale.stop(); lid.stop(); switcher.stop()
        // Timers are saved, not cancelled, so a running countdown picks up again after relaunch.
        notch.clock.stop(); notch.countdown.suspend()
        notch.stop(); status.stop(); media.stop()
        notch.clipboard.flush()
    }
    func openSettings(page: SettingsPage? = nil) {
        if let page { self.page = page }
        // A hidden window keeps its last status. App activation rechecks
        // changes made in System Settings without blocking a warm reopen.
        if settingsWindow?.isVisible != true {
            if self.page.showsLogin && login.status == nil { login.refresh() }
            if self.page.showsPermissions { permissions.refresh() }
        }
        // Ask for foreground scheduling while the initial window is built.
        // AppKit can process the activation request alongside the first layout.
        NSApp.activate()
        if settingsWindow == nil {
            prepareWindowCommands?()
            let window = BrimSettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 690), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = String(localized: "Brim Settings"); window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
            window.minSize = NSSize(width: 820, height: 600); window.isReleasedWhenClosed = false
            let frameName = AppEnvironment.isSmokeTest ? "BrimSmokeSettings" : "SenseSettings"
            // Where it was left; centred only the first time.
            window.setFrameAutosaveName(frameName); if !window.setFrameUsingName(frameName) { window.center() }
            // AppKit already owns the saved frame and minimum size. Avoid
            // measuring every form for intrinsic, minimum and maximum sizes.
            let hosting = NSHostingView(rootView: SettingsView(model: self))
            hosting.sizingOptions = []
            if let bounds = window.contentView?.bounds { hosting.frame = bounds }
            window.contentView = hosting
            window.onDiscard = { [weak self] in
                self?.settingsWindow = nil
                self?.notch.discardIdleSurface()
            }
            settingsWindow = window
        }
        settingsWindow?.present()
    }
    func openScale() {
        guard preferences.scaleEnabled else { return }
        if scaleWindow == nil {
            prepareWindowCommands?()
            let window = ScaleWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 680), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.weighing = scale
            window.title = String(localized: "Trackpad Scale"); window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: NativeScaleView(model: scale))
            window.center(); scaleWindow = window
        }
        scale.start()
        NSApp.activate(); scaleWindow?.makeKeyAndOrderFront(nil)
    }
    /// Screen Recording only takes effect in a new process; Brim reopens Settings on the page that asked.
    func restartForScreenRecording(returningTo page: SettingsPage) {
        do { try restart(returningTo: page) }
        catch { lid.captureMessage = String(localized: "Couldn’t restart Brim. Quit from the menu bar and reopen it.") }
    }
    func restart(returningTo page: SettingsPage) throws {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "for attempt in 1 2 3 4 5 6 7 8 9 10; do /bin/kill -0 \"$1\" 2>/dev/null || exec /usr/bin/open -n \"$2\" --args --reopen-settings \"$3\"; /bin/sleep 0.2; done", "brim-relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path, page.rawValue]
        try process.run()
        NSApp.terminate(nil)
    }
}
