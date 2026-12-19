import SwiftUI
import AppKit
import ServiceManagement

@main
@MainActor
enum BrimApp {
    private static let delegate = AppDelegate()
    static func main() {
        // Writing to a helper process that just exited must fail with an error, not terminate Brim.
        signal(SIGPIPE, SIG_IGN)
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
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
                model.permissions.refresh()
                let values: [String: Any] = ["screenRecording": model.permissions.screenRecording, "captureWorks": await PermissionService.captureWorks(),
                    "screenRecordingPreflight": CGPreflightScreenCaptureAccess(), "accessibility": AXIsProcessTrusted(),
                    "reduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                    "foldEnabled": model.preferences.lidEffectEnabled,
                    "hingeStatus": model.lid.status, "angle": model.lid.angle as Any? ?? NSNull(),
                    "referenceAngle": model.lid.referenceAngle as Any? ?? NSNull(),
                    "readiness": model.lidFoldReadiness.message, "captureCheck": model.lid.captureCheck.title, "launchAtLogin": model.loginEnabled]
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
    /// A Island sub-page, or nil for the page itself.
    var islandSection: IslandSection?
    var loginEnabled = false
    var loginMessage: String?
    private(set) var settingsWindow: BrimSettingsWindow?
    private(set) var scaleWindow: NSWindow?
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var active = false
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
                if self.settingsWindow?.isVisible == true && self.page.showsLogin { self.refreshLogin() }
            }
        }
    }
    private var needsPermissions: Bool {
        preferences.switcherEnabled || preferences.lidEffectEnabled ||
            (page.showsPermissions && settingsWindow?.isVisible == true)
    }

    private func refreshSettingsPage() {
        if page.showsLogin { refreshLogin() }
        if page.showsPermissions { permissions.refresh() }
    }

    func start() {
        guard !active else { return }
        active = true
        preferences.applyAppearance()
        if AppEnvironment.printsLidDiagnostics { refreshLogin() }
        observeServices()
        apply()
    }

    /// A preference preset changes several switches synchronously. Observation
    /// fires once before the first write. Apply the finished preset next turn,
    /// even if the Settings window closed or a shortcut made the change.
    private func observeServices() {
        let shortcut = preferences.shortcut
        let automatic = preferences.automaticUpdateChecks
        withObservationTracking {
            preferences.trackServiceSettings()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.active else { return }
                self.observeServices()
                if shortcut != self.preferences.shortcut { self.switcher.stop() }
                if automatic != self.preferences.automaticUpdateChecks && !AppEnvironment.isSmokeTest {
                    self.updates.setAutomatic(self.preferences.automaticUpdateChecks)
                }
                self.apply()
            }
        }
    }

    func apply() {
        if needsPermissions { permissions.refresh() }
        if preferences.notchEnabled {
            status.start(watchAudio: preferences.systemChanges)
            notch.start(preferences: preferences, status: status, media: media, onOpenSettings: { [weak self] in self?.openSettings(page: .notch) })
        } else {
            notch.turnOff()
            if preferences.menuBarStatus == .battery { status.start(watchAudio: false) } else { status.stop() }
        }
        media.playerAccess = preferences.playerAccess
        if preferences.notchEnabled && preferences.mediaEnabled { media.start() } else { media.stop() }
        toolShortcuts.configure(enabled: preferences.notchEnabled && preferences.toolShortcutsEnabled, sections: preferences.sectionShortcuts, modifiers: preferences.toolShortcutModifiers) { [weak self] tool in
            self?.notch.openTool(tool, fromKeyboard: true)
        }
        switcher.onVisibilityChanged = { [weak self] visible in self?.notch.setSwitcherOverlayActive(visible) }
        switcher.configure(preferences: preferences)
        lid.style = preferences.lidFoldStyle
        if preferences.lidEffectEnabled { lid.start() } else { lid.stop() }
        if !preferences.scaleEnabled { scaleWindow?.close(); scale.stop() }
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
        updates.setAutomatic(false)
        toolShortcuts.stop(); scale.stop(); lid.stop(); switcher.stop()
        // Timers are saved, not cancelled, so a running countdown picks up again after relaunch.
        notch.clock.stop(); notch.countdown.suspend()
        notch.stop(); status.stop(); media.stop()
    }
    func openSettings(page: SettingsPage? = nil) {
        if let page { self.page = page }
        if settingsWindow?.isVisible != true { refreshSettingsPage() }
        if settingsWindow == nil {
            let window = BrimSettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 690), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
            window.title = String(localized: "Brim Settings"); window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
            window.minSize = NSSize(width: 820, height: 600); window.isReleasedWhenClosed = false
            let frameName = AppEnvironment.isSmokeTest ? "BrimSmokeSettings" : "SenseSettings"
            // Where it was left; centred only the first time.
            window.setFrameAutosaveName(frameName); if !window.setFrameUsingName(frameName) { window.center() }
            // AppKit already owns the saved frame and minimum size. Avoid
            // measuring every form for intrinsic, minimum and maximum sizes.
            let hosting = NSHostingView(rootView: SettingsView(model: self))
            hosting.sizingOptions = []
            window.contentView = hosting
            window.onDiscard = { [weak self] in
                self?.settingsWindow = nil
                self?.notch.discardIdleSurface()
            }
            settingsWindow = window
            Task { @MainActor [weak self, weak window] in
                guard window?.isVisible == true else { return }
                self?.notch.prepareIslandSurface()
            }
        }
        NSApp.activate(); settingsWindow?.present()
    }
    func openScale() {
        guard preferences.scaleEnabled else { return }
        if scaleWindow == nil {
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
    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            refreshLogin()
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { refreshLogin(error: error.localizedDescription) }
    }
    /// Read back on every return to Brim too, so approving in System Settings clears the note asking for it.
    private func refreshLogin(error: String? = nil) {
        let status = SMAppService.mainApp.status
        loginEnabled = status == .enabled
        loginMessage = error ?? (status == .requiresApproval ? String(localized: "Approve Brim in System Settings → General → Login Items.") : nil)
    }
}
