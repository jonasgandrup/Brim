import AppKit

/// The helper owns transport and complete metadata while a session exists.
/// Keep listening until both native sources are installed and playback is
/// known to be idle. Unsupported systems retain the original listener.
@MainActor final class MediaSessionMonitor {
    private var distributed: [NSObjectProtocol] = []
    private var workspace: [NSObjectProtocol] = []
    private var native: [NSObjectProtocol] = []
    private var audio: Task<Void, Never>?
    private let retirement = MainActorDelay()
    private static let grace: Duration = .seconds(2)
    private var nextProbe: ContinuousClock.Instant?
    private var output: Bool?
    private var busy = true
    private(set) var listening = false

    func start(onEvent: @escaping @MainActor @Sendable (_ fallback: Bool) -> Void) {
        for name in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            distributed.append(DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { _ in
                Task { @MainActor in onEvent(true) }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in onEvent(true) }
            })
        }
        NowPlayingHelper.shared.onChange = { Task { @MainActor in onEvent(false) } }
        listen()
        if let tokens = MediaPlayerDiscovery.observeChanges({ [weak self] in
            // The helper already receives these during playback.
            guard let self, !self.listening else { return }
            self.listen()
            onEvent(false)
        }) {
            native = tokens
            audio = AudioDeviceActivity.observe { [weak self] active in
                guard !Task.isCancelled, let self else { return }
                let waking = !self.listening
                self.output = active
                self.reconcile()
                if waking && self.listening { onEvent(true) }
            }
        }
    }

    // Match the existing listener retirement interval. A quick reopen
    // should not launch a second probe if the first found silence.
    func canProbe(at now: ContinuousClock.Instant) -> Bool {
        !listening && (nextProbe.map { now >= $0 } ?? true)
    }

    func probed(at now: ContinuousClock.Instant) {
        nextProbe = now + Self.grace
    }

    func setBusy(_ value: Bool) {
        busy = value
        reconcile()
    }

    static func maySleep(output: Bool?, busy: Bool) -> Bool { output == false && !busy }

    private func reconcile() {
        guard Self.maySleep(output: output, busy: busy) else {
            if !listening { listen() }
            retirement.cancel()
            return
        }
        guard listening, !retirement.pending else { return }
        retirement.schedule(after: Self.grace) { [weak self] in
            guard let self else { return }
            self.listening = false
            NowPlayingHelper.shared.stop()
        }
    }

    private func listen() {
        nextProbe = nil
        listening = true
        NowPlayingHelper.shared.keepListening(inBackground: true)
    }

    func stop() {
        retirement.cancel()
        audio?.cancel()
        NowPlayingHelper.shared.onChange = nil
        NowPlayingHelper.shared.stop()
        distributed.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        workspace.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        native.forEach { NotificationCenter.default.removeObserver($0) }
        if !native.isEmpty { MediaPlayerDiscovery.stopObservingChanges() }
    }
}
