import SwiftUI
import AppKit
import Observation
import CoreAudio

/// Opening sections, what the system tells the island, and how its notices are shown.
extension NotchController {
    // MARK: Opening tools
    func openTool(_ tool: ToolShortcuts.Tool, fromKeyboard: Bool = false) {
        pendingTool = (tool, fromKeyboard, ProcessInfo.processInfo.systemUptime)
        // A turn later, once the menu or shortcut that asked has finished with its event.
        toolOpenTask?.cancel()
        toolOpenTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            self?.openPendingTool()
        }
    }
    /// A shortcut pressed while the island is away opens its tool once it's back: growing out of the camera and
    /// unlocking call this again, so nothing checks in the meantime. One that waited more than a few seconds is dropped,
    /// since by then it's no longer what you were reaching for.
    func openPendingTool() {
        guard let pending = pendingTool else { return }
        guard panel != nil, !presentationMode, ProcessInfo.processInfo.systemUptime - pending.at < 5 else { pendingTool = nil; return }
        guard !transitioning, !suspended else { return }
        pendingTool = nil
        let tab: IslandTab? = switch pending.tool {
        case .island: nil
        case .nowPlaying: .music
        case .files: .files
        case .clipboard: .clipboard
        case .clock: .timer
        case .transfers: .transfers
        }
        // A section that's turned off isn't opened by a link either: the island opens on what's happening instead.
        if let tab, shows(tab) { selectedTab = tab; openFromMenu() } else { openInContext() }
        if pending.fromKeyboard && expanded { startKeyboardSession() }
    }
    // MARK: System events

    func transferFinished(_ activity: TransferActivity) {
        switch activity.state {
        case .finished:
            let text = switch activity.kind {
            case .airDropSend: activity.name
            case .airDropReceive: String(localized: "Received \(activity.name)")
            case .download: String(localized: "Downloaded \(activity.name)")
            }
            haptic(.finish)
            showFeedback(text, symbol: activity.symbol, tint: .blue, seconds: 3)
        case .failed(let message):
            Log.island.notice("Transfer failed: \(message, privacy: .private)")
            showFeedback(String(localized: "AirDrop didn’t finish"), symbol: "exclamationmark.circle", tint: .orange)
        case .running: break
        }
    }
    func receivePower(_ sample: PowerSample) {
        guard let preferences else { return }
        let event = powerFeedback.receive(sample, target: preferences.chargeTarget, low: preferences.lowBatteryAlert)
        guard !AppEnvironment.isSmokeTest, !expanded, !fileDragActive, let event else { return }
        switch event {
        case .connected(let percent) where preferences.chargingFeedback:
            showHUD(.init(symbol: "battery.100percent.bolt", tint: .green, label: String(localized: "Charging"), battery: percent, charging: true), seconds: 3)
        case .targetReached(let target) where preferences.chargingFeedback:
            showHUD(.init(symbol: "battery.100percent", tint: .green, label: String(localized: "Target reached"), battery: target), seconds: 3)
        case .low(let percent):
            showHUD(.init(symbol: "battery.25percent", tint: .red, label: String(localized: "Battery low"), battery: percent), seconds: 5)
        default: break
        }
    }
    /// Where sound is going now, as iPhone shows when you pick an AirPlay speaker. Bluetooth headphones get
    /// the accessory card instead, which says more.
    func outputChanged(_ output: AudioOutput) {
        guard preferences?.systemChanges == true, !expanded, feedback == nil else { return }
        let bluetooth = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(output.transport)
        guard !(bluetooth && preferences?.bluetoothBatteries == true) else { return }
        showFeedback(String(localized: "Playing on \(output.name)"), symbol: output.symbol, tint: .white, seconds: 2.5)
    }
    func receive(_ moment: SystemMoments.Moment) {
        guard preferences?.systemChanges == true else { return }
        switch moment {
        case .lowPower(let on): showHUD(.init(symbol: on ? "leaf.fill" : "leaf", tint: .yellow, label: on ? String(localized: "Low Power Mode On") : String(localized: "Low Power Mode Off")), seconds: 2)
        case .offline: showHUD(.init(symbol: "wifi.slash", tint: .orange, label: String(localized: "Offline")), seconds: 3)
        case .online: showHUD(.init(symbol: "wifi", tint: .green, label: String(localized: "Back Online")), seconds: 2)
        }
    }
    func deviceConnected(_ device: BluetoothDevice) {
        guard preferences?.bluetoothBatteries == true else { return }
        // A speaker with no battery to show gets the card the accessory card stood in for.
        guard device.level != nil else {
            if preferences?.systemChanges == true, !expanded, feedback == nil {
                showFeedback(String(localized: "Playing on \(device.name)"), symbol: device.symbol, tint: .white, seconds: 2.5)
            }
            return
        }
        haptic(.land)
        showFeedback(device.name, symbol: device.symbol, tint: .white, content: .accessory(device), seconds: 4)
    }
    /// A new screenshot goes onto the file shelf and gets a brief preview, like the iPhone's corner thumbnail.
    func receiveScreenshot(_ url: URL) {
        guard preferences?.notchEnabled == true, preferences?.screenshotShelf == true, shows(.files) else { return }
        shelf.add([url]); shelf.select([url.standardizedFileURL])
        guard !presentationMode, !suspended else { return }
        selectedTab = .files
        clearFeedback()
        screenshotTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let image = await ScreenshotWatcher.thumbnail(for: url)
            guard !Task.isCancelled, let self else { return }
            self.screenshotTask = nil
            guard self.preferences?.screenshotShelf == true, self.shows(.files),
                  self.shelf.selectedURLs.contains(url.standardizedFileURL) else { return }
            self.haptic(.land)
            self.showFeedback(String(localized: "Screenshot"), symbol: "camera.viewfinder",
                              content: image.map { .screenshot($0, url) } ?? .notice(nil), seconds: 4)
        }
    }
    func cancelScreenshot() {
        screenshotTask?.cancel(); screenshotTask = nil
        if case .screenshot = feedback?.content { dismissFeedback() }
    }

    // MARK: Feedback presentation

    func showFeedback(_ text: String, symbol: String, tint: Color = .green,
                      content: IslandFeedback.Content = .notice(nil), seconds: Double = 3) {
        guard preferences?.notchEnabled == true, !presentationMode, !suspended else { return }
        if preferences?.smallNotices == true, case .notice(nil) = content {
            showHUD(.init(symbol: symbol, tint: tint, label: text), seconds: seconds)
            return
        }
        screenshotTask?.cancel(); screenshotTask = nil
        feedbackTask?.cancel(); hudTask?.cancel(); hud = nil
        feedback = IslandFeedback(text: text, symbol: symbol, tint: tint, content: content)
        setExpanded(true)
        announce(text)
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.dismissFeedback()
        }
    }
    func dismissFeedback() {
        clearFeedback()
        if !pointerInside { setExpanded(false) }
    }
    func clearFeedback() {
        feedbackTask?.cancel(); feedbackTask = nil
        screenshotTask?.cancel(); screenshotTask = nil
        if feedback != nil { feedback = nil }
    }
    /// The trackpad only plays this while a finger rests on it, so it's felt, never heard.
    enum Haptic { case open, land, finish }
    func haptic(_ kind: Haptic) {
        guard preferences?.haptics == true, AppEnvironment.allowsAlerts else { return }
        let pattern: NSHapticFeedbackManager.FeedbackPattern = switch kind {
        case .open: .alignment
        case .land: .generic
        case .finish: .levelChange
        }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
    /// Small notices (charging, low battery, going offline) stay compact: they never open the island or take focus.
    func showHUD(_ value: IslandHUD, seconds: Double = 1.6) {
        guard preferences?.notchEnabled == true, !expanded, !presentationMode, !suspended else { return }
        hudTask?.cancel()
        hud = value
        announce(value.announcement)
        hudTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.hud = nil
        }
    }
    /// Notices leave on their own, before VoiceOver would ever reach them, so they're spoken as they arrive.
    private func announce(_ text: String) {
        guard AppEnvironment.allowsAlerts else { return }
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// A brief compact-only readout, like the iPhone's volume indicator: an icon on one side, a level on the other.
struct IslandHUD: Equatable {
    var symbol: String
    var tint: Color = .white
    var label: String
    /// Draws a battery and its percentage instead of the symbol.
    var battery: Int?
    var charging = false
    /// What VoiceOver says.
    var announcement: String { battery.map { String(localized: "\(label), \($0)%") } ?? label }
}

/// A single notice owns its content, so replacing or clearing it releases the image and action too.
struct IslandFeedback {
    enum Content {
        case notice((title: String, url: URL)?)
        case screenshot(NSImage, URL)
        case accessory(BluetoothDevice)
    }

    let text: String
    let symbol: String
    let tint: Color
    let content: Content
    let noticeWidth: CGFloat?

    @MainActor init(text: String, symbol: String, tint: Color, content: Content) {
        self.text = text
        self.symbol = symbol
        self.tint = tint
        self.content = content
        // Measure once when the notice arrives, never in the pointer path.
        if case .notice(let action) = content {
            let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            let label = (text as NSString).size(withAttributes: [.font: font]).width
            let button = action.map { ($0.title as NSString).size(withAttributes: [.font: font]).width + 60 } ?? 0
            noticeWidth = 2 * IslandLayout.paneInset + 36 + 24 + label + button
        } else { noticeWidth = nil }
    }
}
