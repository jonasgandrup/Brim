import AppKit

/// System-wide compatibility feed with native Music/Spotify automation fallbacks.
@MainActor @Observable
final class MediaService {
    var title = String(localized: "Nothing playing")
    var artist = ""
    var playing = false
    var artwork: NSImage? {
        didSet {
            if artwork != nil {
                endCoverHandoff()
                coverOnItsWay = false
            }
            if artwork !== oldValue && outgoingCover == nil { artworkTint = ArtworkTint.rgb(of: artwork) }
        }
    }
    private(set) var artworkTint = ArtworkTint.RGB.standard
    /// The outgoing frame is only for display. It must never enter the new track's cache or suppress a fetch.
    var displayArtwork: NSImage? { artwork ?? outgoingCover }
    private var outgoingCover: NSImage?
    @ObservationIgnored private var handoffTask: Task<Void, Never>?

    private func beginCoverHandoff() {
        guard let artwork else { return } // Skipping again cannot prolong the previous frame.
        outgoingCover = artwork
        let deadline = ContinuousClock.now + .milliseconds(300)
        handoffTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.endCoverHandoff()
        }
    }
    private func endCoverHandoff() {
        guard outgoingCover != nil else { return }
        handoffTask?.cancel()
        handoffTask = nil
        outgoingCover = nil
        if artwork == nil { artworkTint = .standard }
    }
    private(set) var coverOnItsWay = false
    var source: String?
    private var parentSource: String?
    /// Like the iPhone: the app playing already shows its own controls, so the compact island stays quiet until you
    /// leave it. A sleep timer is Brim's own and the app can't show it, so it keeps media on the island.
    func stepsAside(forFrontApp app: String?) -> Bool {
        guard let app, source != nil, sleepTimer.schedule == nil else { return false }
        return app == source || app == parentSource
    }
    var sourceName = String(localized: "Now Playing")
    var sourceIcon: NSImage?
    var timeline: MediaTimeline?
    var message: String?
    /// A read is under way. A change announced meanwhile is read the moment it's done.
    private(set) var refreshing = false { didSet { if !refreshing { readWaitingChange() } } }
    /// Music and Spotify over Apple Events, which makes macOS ask for Automation access. Off until someone agrees.
    var playerAccess = false {
        didSet {
            guard playerAccess != oldValue else { return }
            artworkTask?.cancel()
            artworkKey = ""
            if started { playbackChanged() }
        }
    }
    /// macOS isn't sharing what's playing, so Music and Spotify are the only way left.
    var offersPlayerAccess: Bool { !playerAccess && !systemAvailable && message != nil }
    /// Music or Spotify is playing without artwork, which only they can supply.
    var offersArtworkAccess: Bool { !playerAccess && artwork == nil && !coverOnItsWay && source.map { ["com.apple.Music", "com.spotify.client"].contains($0) } == true }
    let sleepTimer = MediaSleepTimer()
    private var discoveredPlayers: [MediaPlayer] = []
    /// macOS can return an empty client list even while the system session is valid.
    /// Include that session only for as long as it is displayed. No additional read.
    var players: [MediaPlayer] {
        guard let active = sessionPlayer,
              !discoveredPlayers.contains(where: { $0.source == active.source && $0.processID == active.processID }) else { return discoveredPlayers }
        return [active] + discoveredPlayers
    }
    private var sessionPlayer: MediaPlayer? {
        guard systemTransport, currentProcessID > 0, !playerPath.isEmpty,
              let source, !source.isEmpty, source != "system.nowplaying" else { return nil }
        return MediaPlayer(source: source, name: sourceName, processID: currentProcessID)
    }
    private(set) var pinnedPlayer: MediaPlayer?
    private(set) var selectionLoading = false
    private var selectionRevision = 0
    @ObservationIgnored private var discoveryRevision = 0
    @ObservationIgnored private var discoveryTime: TimeInterval = -.infinity
    private let defaults: UserDefaults?
    @ObservationIgnored private var covers = MediaCoverCache()
    @ObservationIgnored var playerReader: @Sendable (MediaPlayer) async -> SystemMediaSnapshot? = { _ in nil }
    @ObservationIgnored var playersReader: @MainActor () async -> [MediaPlayer] = { await MediaPlayerDiscovery.players() }
    /// Inject the opt-in fallback independently of the system feed. A failed
    /// read must never cause a command to be retried through another adapter.
    @ObservationIgnored var automationReader: @MainActor ((source: String, title: String)?) async -> PlayerSnapshot? = { held in
        await PlayerAutomation.snapshot(runningPlayers: PlayerAutomation.runningPlayers(), coverAlreadyHeld: held)
    }

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? AppEnvironment.persistentDefaults
        if let source = self.defaults?.string(forKey: "mediaPinnedSource"), !source.isEmpty {
            pinnedPlayer = MediaPlayer(source: source, name: self.defaults?.string(forKey: "mediaPinnedName") ?? source, processID: 0)
        }
        // Each read says which covers are already here, so the helper sends a cover once rather than with every answer.
        playerReader = { [weak self] player in await SystemMediaBridge.snapshot(for: player, coversHeld: self?.coversHeld ?? []) }
        snapshotReader = { [weak self] in await SystemMediaBridge.snapshot(coversHeld: self?.coversHeld ?? []) }
        sleepTimer.readTrack = { player in await SystemMediaBridge.timingSnapshot(for: player) }
        sleepTimer.pauseTrack = { [weak self] snapshot in
            guard let self, !Task.isCancelled, let source = snapshot.source, let title = snapshot.title,
                  let path = snapshot.playerPath else { return .unavailable }
            return await self.playbackTransport(.init(item: .init(source: source, title: title,
                identifier: snapshot.identifier ?? "", playerPath: path), action: .pause), true)
        }
        sleepTimer.pause = { [weak self] player in await self?.pausePlayerForSleep(player) ?? .unavailable }
    }
    var currentPlayer: MediaPlayer? {
        discoveredPlayers.first { $0.source == source && (currentProcessID == 0 || $0.processID == currentProcessID) } ?? sessionPlayer
    }
    private var currentProcessID: Int32 = 0
    func updatePlayers(_ values: [MediaPlayer]) {
        if values != discoveredPlayers { discoveredPlayers = values }
        guard let pin = pinnedPlayer else { return }
        // A saved pin has no PID on launch. Recover it only from an unambiguous
        // process for that bundle. The targeted read still verifies the session.
        let candidates = values.filter { $0.source == pin.source }
        guard !candidates.contains(where: { $0 == pin }) else { return }
        if let exact = candidates.first(where: { $0.processID == pin.processID }) {
            pinnedPlayer = exact
        } else if candidates.count == 1 {
            pinnedPlayer = candidates[0]
        } else if candidates.isEmpty, let live = MediaPlayerDiscovery.runningPin(pin), live != pin {
            pinnedPlayer = live
        }
    }
    func refreshPlayers() async {
        discoveryRevision += 1
        let request = discoveryRevision
        let selection = selectionRevision
        let values = await playersReader()
        guard !Task.isCancelled, request == discoveryRevision, selection == selectionRevision else { return }
        updatePlayers(values)
        discoveryTime = ProcessInfo.processInfo.systemUptime
    }
    func selectPlayer(_ player: MediaPlayer?) {
        guard !commandPending else { return }
        seekTask?.cancel()
        cancelFallback()
        gapClosed()
        retriedChangingSession = false
        pinnedPlayer = player; selectionRevision += 1; chooser.forget()
        defaults?.set(player?.source, forKey: "mediaPinnedSource"); defaults?.set(player?.name, forKey: "mediaPinnedName")
        updateTask?.cancel(); refreshing = false; selectionLoading = true
        cancelScrub(); refresh()
    }
    func startSleepTimer(minutes: Int) {
        guard !selectionLoading, let currentPlayer else { return }
        sleepTimer.start(minutes: minutes, player: currentPlayer)
    }
    private var trackEndSnapshot: SystemMediaSnapshot? {
        guard !selectionLoading, let player = currentPlayer, let timeline, timeline.usable else { return nil }
        return .init(available: true, title: title, source: source, rate: timeline.rate,
            duration: timeline.duration, position: timeline.elapsed(at: Date()), identifier: identifier,
            playerPath: playerPath, processID: player.processID)
    }
    var canSleepAtTrackEnd: Bool { trackEndSnapshot.map(MediaSleepTimer.supportsTrackEnd) ?? false }
    func startTrackEndSleepTimer() {
        guard let player = currentPlayer, let snapshot = trackEndSnapshot else { return }
        sleepTimer.startAtTrackEnd(player: player, snapshot: snapshot)
    }
    private func pausePlayerForSleep(_ player: MediaPlayer) async -> MediaCommandResult {
        guard let snapshot = await sleepTimer.readTrack(player), !Task.isCancelled, snapshot.hasMedia, snapshot.source == player.source,
              snapshot.processID == player.processID, let title = snapshot.title, let path = snapshot.playerPath, !path.isEmpty else { return .unavailable }
        if snapshot.rate == 0 { return .submitted }
        let item = MediaItemIdentity(source: player.source, title: title, identifier: snapshot.identifier ?? "", playerPath: path)
        return await playbackTransport(.init(item: item, action: .pause), true)
    }
    private func rememberCover(_ image: NSImage) {
        guard let source else { return }
        covers.remember(image, source: source, title: title, identifier: identifier)
    }
    /// The covers already here, which a read needn't carry again: the one showing and the ones remembered.
    var coversHeld: [String] {
        var keys = covers.keys
        if artwork != nil, let source {
            let current = MediaCoverCache.key(source: source, title: title, identifier: identifier)
            if !keys.contains(current) { keys.append(current) }
        }
        return keys
    }
    private(set) var seekSupported = false
    private(set) var scrubPosition: Double?
    private var scrubItem: MediaItemIdentity?
    private var scrubInvalidated = false
    private var scrubbing = false
    var holdingScrubber: Bool { scrubbing || scrubPosition != nil }
    private var identifier = ""
    private var playerPath = ""
    private(set) var commandPending = false { didSet { if !commandPending { readWaitingChange() } } }
    @ObservationIgnored var snapshotReader: @Sendable () async -> SystemMediaSnapshot? = { nil }
    @ObservationIgnored var playbackTransport: @Sendable (MediaPlaybackRequest, Bool) async -> MediaCommandResult = { request, system in
        system ? await SystemMediaBridge.send(request) : await PlayerAutomation.command(request)
    }
    private var seekTask: Task<Void, Never>?
    @ObservationIgnored var seekTransport: @Sendable (MediaSeekRequest) async -> Bool = { await SystemMediaBridge.seek($0) }
    var canSeek: Bool { !selectionLoading && seekSupported && timeline?.usable == true && source != nil }
    private var itemIdentity: MediaItemIdentity? {
        source.map { MediaItemIdentity(source: $0, title: title, identifier: identifier, playerPath: playerPath) }
    }
    func previewSeek(_ position: Double) {
        guard canSeek, !scrubInvalidated, position.isFinite, let timeline else { return }
        if !scrubbing { beginScrub() }
        scrubPosition = min(timeline.duration, max(0, position))
    }
    func beginScrub() {
        guard canSeek, !scrubbing else { return }
        seekTask?.cancel(); seekTask = nil
        scrubbing = true; scrubInvalidated = false; scrubItem = itemIdentity
        scrubPosition = timeline?.elapsed(at: Date())
    }
    func cancelActiveScrub() { if scrubbing { cancelScrub() } }
    func cancelScrub() { scrubItem = nil; scrubPosition = nil; scrubbing = false; scrubInvalidated = false }
    private func invalidateScrub() {
        if scrubbing { scrubItem = nil; scrubPosition = nil; scrubInvalidated = true }
        else { cancelScrub() }
    }
    func commitSeek() {
        scrubbing = false
        guard !scrubInvalidated, scrubItem == itemIdentity,
              let position = scrubPosition,
              let request = MediaSeekRequest.make(item: itemIdentity, timeline: timeline, position: position, supported: canSeek) else { cancelScrub(); return }
        scrubItem = nil
        let currentGeneration = generation
        seekTask?.cancel()
        let transport = seekTransport
        seekTask = Task { [weak self] in
            let submitted = await transport(request)
            guard !Task.isCancelled, let self, self.generation == currentGeneration, self.itemIdentity == request.item else { return }
            if submitted {
                // Keep the thumb at the requested position while the player publishes its update.
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                let snapshot = if let player = self.pinnedPlayer ?? self.chooser.shownPlayer(in: self.players) { await self.playerReader(player) } else { await self.snapshotReader() }
                guard !Task.isCancelled, self.generation == currentGeneration, self.itemIdentity == request.item else { return }
                self.cancelScrub()
                if let snapshot { self.apply(snapshot) }
            } else {
                self.cancelScrub()
                self.message = String(localized: "Seeking isn’t available in this player.")
            }
        }
    }
    private(set) var systemAvailable = false
    private var systemTransport = false
    private var generation = 0
    private var observers: [NSObjectProtocol] = []
    private var updateTask: Task<Void, Never>?
    private var started = false
    @ObservationIgnored private var retriedChangingSession = false
    private var artworkTask: Task<Void, Never>?
    private var commandTask: Task<Void, Never>?
    private var artworkKey = ""
    @ObservationIgnored private var retriedMissingCover = false
    func start() {
        guard !started else { return }
        started = true
        let session = generation
        for name in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            observers.append(DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.announced(session, fallback: true) }
            })
        }
        // Nothing asks what's playing on a timer: the helper announces every change, Music and Spotify announce their
        // own, and the position moves on locally. Waking up is the one moment worth a look of its own.
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            wakeObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.announced(session, fallback: true) }
            })
        }
        NowPlayingHelper.shared.onChange = { [weak self] in Task { @MainActor in self?.announced(session) } }
        NowPlayingHelper.shared.keepListening(inBackground: true)
        refresh()
    }
    private var wakeObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var fallbackRead: Task<Void, Never>?
    /// Music and Spotify report many of the same changes as MediaRemote. Give the system
    /// notification first chance and keep a single fallback for a missed event or a wake.
    private func announced(_ session: Int, fallback: Bool = false) {
        guard started, session == generation else { return }
        if fallback { scheduleFallback() }
        else { playbackChanged() }
    }

    func scheduleFallback() {
        guard fallbackRead == nil else { return }
        fallbackRead = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.playbackChanged()
        }
    }

    private func cancelFallback() {
        fallbackRead?.cancel()
        fallbackRead = nil
    }
    /// Something changed that no read has seen yet. Cleared by the next read to start.
    @ObservationIgnored private var changeWaiting = false
    /// Something changed: read now, or the moment the read or command already under way is done. Nothing waits on
    /// a timer for that, and changes that arrive together are read once.
    func playbackChanged() {
        cancelFallback()
        chooser.checkShownAgain = true
        sleepTimer.playbackChanged()
        changeWaiting = true
        readWaitingChange()
    }
    private func readWaitingChange() {
        guard changeWaiting, !refreshing, !commandPending else { return }
        refresh()
    }
    /// Automatic playback and the player list come from independent APIs. A saved
    /// pin, however, may need discovery to resolve its process before a targeted read.
    private func readSession(_ session: Int, _ selection: Int) async -> SystemMediaSnapshot? {
        guard stillWanted(session, selection) else { return nil }
        let needsDiscovery = ProcessInfo.processInfo.systemUptime - discoveryTime >= 5
        if pinnedPlayer != nil {
            if needsDiscovery { await refreshPlayers() }
            guard stillWanted(session, selection), let player = pinnedPlayer, player.processID > 0 else { return nil }
            return await playerReader(player)
        }
        guard needsDiscovery else { return await snapshotReader() }
        let read = snapshotReader
        async let snapshot = read()
        await refreshPlayers()
        return await snapshot
    }

    func refresh() {
        guard !refreshing, !commandPending else { return }
        // This read sees everything that changed until now.
        changeWaiting = false
        refreshing = true
        let currentGeneration = generation
        let selection = selectionRevision
        updateTask = Task { [weak self] in
            guard let self else { return }
            var system = await self.readSession(currentGeneration, selection)
            guard self.stillWanted(currentGeneration, selection) else { return }
            let chosen = self.pinnedPlayer
            if chosen == nil, let main = system, main.changing != true {
                // The picker can still show the last session through a brief gap.
                // Only independently discovered players should trigger additional probes.
                system = await self.chooser.choose(main: main, players: self.discoveredPlayers, isBrowser: self.isBrowser, read: self.playerReader)
            }
            guard self.stillWanted(currentGeneration, selection) else { return }
            // Decode full-size covers off the animation thread. Recheck the selection after suspension.
            var prepared: NSImage?
            if let value = system, value.hasMedia, value.changing != true, let encoded = value.artwork {
                system?.artwork = nil
                if self.artwork == nil || self.trackChanged(value) {
                    let thumbnail = await Task.detached(priority: .userInitiated) { MediaCover.decode(encoded) }.value
                    guard self.stillWanted(currentGeneration, selection) else { return }
                    prepared = thumbnail.map(MediaCover.wrap)
                }
            }
            // A player just chosen shows what it has straight away, even nothing.
            let switching = self.selectionLoading
            self.selectionLoading = false
            self.systemAvailable = system?.available == true
            // The player path can change during the read itself. One retry covers the case where
            // the notification that triggered this read was the last one in the burst.
            if system?.changing == true {
                if !self.retriedChangingSession {
                    self.retriedChangingSession = true
                    self.readAgain(after: 0.25)
                }
                self.refreshing = false
                return
            }
            self.retriedChangingSession = false
            if let system, system.hasMedia {
                self.apply(system, prepared: prepared)
                self.refreshing = false
                self.loadArtworkIfNeeded()
                return
            }
            if let chosen {
                if switching || !self.bridgesGap() {
                    self.clearPlayback()
                    self.message = String(localized: "\(chosen.name) isn’t publishing a media session. Choose Automatic or another player.")
                }
                self.refreshing = false
                return
            }
            guard self.playerAccess else {
                if switching || !self.bridgesGap() { self.clearPlayback(); self.message = self.systemAvailable ? nil : String(localized: "Now Playing isn’t available.") }
                self.refreshing = false
                return
            }
            // A track the system feed showed is held through a gap the same way with Music & Spotify access on, rather
            // than handed to them for a moment.
            if self.systemTransport, !switching, self.bridgesGap() { self.refreshing = false; return }
            let known = self.artwork == nil ? nil : self.source.map { (source: $0, title: self.title) }
            let native = await self.automationReader(known)
            guard self.stillWanted(currentGeneration, selection) else { return }
            let nativeCover = await Self.prepareCover(native?.artwork)
            guard self.stillWanted(currentGeneration, selection) else { return }
            self.refreshing = false
            guard self.playerAccess, let native else {
                guard switching || !self.bridgesGap() else { return }
                self.clearPlayback()
                self.message = self.systemAvailable ? String(localized: "No media session is available.") : String(localized: "Player access unavailable. Check Automation access in System Settings.")
                return
            }
            // Neither player has a track: the same as finding nothing, gap included.
            guard !native.source.isEmpty else {
                if switching || !self.bridgesGap() { self.clearPlayback(); self.message = nil }
                return
            }
            // Cleared first, so a card from Automation starts as clean as one from the system feed. A cover it left
            // out because this track's is already showing stays.
            let kept = native.title == self.title && native.source == self.source ? self.artwork : nil
            self.clearPlayback()
            self.title = native.title; self.artist = native.artist; self.playing = native.playing
            self.setSource(native.source, name: native.source == "com.spotify.client" ? "Spotify" : "Music")
            self.artwork = nativeCover ?? kept
            self.message = nil
        }
    }
    /// A read that's been called off (a click, another player chosen, Now Playing turned off) stops at each step,
    /// rather than reading on, and asking players directly, for an answer nobody will use.
    private func stillWanted(_ readGeneration: Int, _ readSelection: Int) -> Bool {
        guard !Task.isCancelled, generation == readGeneration, selectionRevision == readSelection else { return false }
        return true
    }
    // MARK: What the island shows

    private let chooser = NowPlayingChooser()
    @ObservationIgnored var isBrowser: @MainActor (String?) -> Bool = { BrowserApps.contains($0) }

    private func trackChanged(_ snapshot: SystemMediaSnapshot) -> Bool {
        (snapshot.source ?? "system.nowplaying") != source || (snapshot.title ?? String(localized: "Untitled media")) != title ||
        (snapshot.identifier ?? "") != identifier || (snapshot.playerPath ?? "") != playerPath
    }

    func apply(_ snapshot: SystemMediaSnapshot, prepared: NSImage? = nil) {
        guard snapshot.hasMedia else { clearPlayback(); return }
        gapSince = nil
        let nextSource = snapshot.source ?? "system.nowplaying"
        let nextTitle = snapshot.title ?? String(localized: "Untitled media")
        let nextIdentifier = snapshot.identifier ?? ""
        let nextPath = snapshot.playerPath ?? ""
        let coverChanged = trackChanged(snapshot)
        let samePlayer = nextSource == source && nextPath == playerPath
        let hadCover = samePlayer && (artwork != nil || coverOnItsWay)
        let incoming = coverChanged || artwork == nil ? prepared ?? snapshot.artwork.flatMap(MediaCover.decode).map(MediaCover.wrap) : nil
        if coverChanged {
            retriedMissingCover = false
            seekTask?.cancel(); invalidateScrub()
            gapClosed()
            artworkTask?.cancel(); artworkKey = ""
            let nextCover = incoming ?? covers.cover(source: nextSource, title: nextTitle, identifier: nextIdentifier)
            if hadCover && nextCover == nil { beginCoverHandoff() }
            else { endCoverHandoff() }
            // Publish one frame. Clearing the previous cover first also resets its tint.
            artwork = nextCover
        } else if let incoming { artwork = incoming }
        currentProcessID = snapshot.processID ?? 0
        identifier = nextIdentifier; playerPath = nextPath; seekSupported = snapshot.canSeek == true
        if !seekSupported { invalidateScrub() }
        // A repeat update for this track doesn't settle a missing cover until its scheduled retry.
        // The first system session from Music or Spotify can also publish the title before the image.
        let mayPublishCover = !nextPath.isEmpty && (nextSource == "com.apple.Music" || nextSource == "com.spotify.client")
        coverOnItsWay = coverChanged ? artwork == nil && (hadCover || mayPublishCover) : coverOnItsWay && readAgainTask != nil
        systemTransport = true; title = nextTitle; artist = snapshot.artist ?? ""
        playing = (snapshot.rate ?? 0) > 0
        setSource(nextSource, name: [snapshot.sourceName, discoveredPlayers.first(where: { $0.source == nextSource })?.name].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? String(localized: "Media"), parent: snapshot.parentSource)
        var nextTimeline: MediaTimeline?
        if let duration = snapshot.duration, let position = snapshot.position, let rate = snapshot.rate {
            let value = MediaTimeline(duration: duration, position: position, rate: rate, measuredAt: Date())
            if value.usable { nextTimeline = value }
        }
        timeline = nextTimeline
        if let incoming { rememberCover(incoming) }
        else if snapshot.coverHeld == true, artwork == nil {
            if !coverChanged { artwork = covers.cover(source: nextSource, title: nextTitle, identifier: nextIdentifier) }
            // A stale helper may repeat the same incorrect cache hit indefinitely.
            if artwork == nil && !retriedMissingCover {
                retriedMissingCover = true
                changeWaiting = true; readWaitingChange()
            }
        }
        if artwork != nil { retriedMissingCover = false }
        if !coverOnItsWay { endCoverHandoff() }
        // Nothing may announce the cover arriving: look once more, and a track that has none shows the app instead.
        if coverOnItsWay { readAgain(after: coverWait) } else { readAgainTask?.cancel(); readAgainTask = nil }
        message = nil
    }
    private func setSource(_ bundle: String?, name: String, parent: String? = nil) {
        if bundle != source || parent != parentSource {
            // A helper process has no icon of its own worth showing, so the app behind it speaks for it.
            sourceIcon = (parent ?? bundle).flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
        parentSource = parent
        source = bundle; sourceName = name
    }
    /// The opt-in adapters can supply full-resolution artwork too. Decode it off the main actor.
    private static func prepareCover(_ data: Data?) async -> NSImage? {
        guard let data, !Task.isCancelled else { return nil }
        let thumbnail = await Task.detached(priority: .userInitiated) { MediaCover.thumbnail(data) }.value
        return thumbnail.map(MediaCover.wrap)
    }
    private func loadArtworkIfNeeded() {
        guard playerAccess, artwork == nil, let source, ["com.apple.Music", "com.spotify.client"].contains(source) else { return }
        let key = source + "\n" + title
        guard key != artworkKey else { return }
        artworkKey = key
        let expectedItem = itemIdentity
        let currentGeneration = generation
        artworkTask = Task { [weak self] in
            let result = await PlayerAutomation.snapshot(runningPlayers: PlayerAutomation.runningPlayers().intersection([source]))
            guard let image = await Self.prepareCover(result?.artwork), !Task.isCancelled,
                  let self, self.playerAccess, self.generation == currentGeneration, self.itemIdentity == expectedItem,
                  self.artwork == nil, result?.title == self.title, result?.source == source else { return }
            self.artwork = image; self.rememberCover(image)
        }
    }
    /// When a read first found nothing while a track was showing.
    @ObservationIgnored private var gapSince: TimeInterval?
    @ObservationIgnored private var readAgainTask: Task<Void, Never>?
    /// How long a track a read can't find stays before it's let go.
    @ObservationIgnored var gapAllowance: TimeInterval = 1
    /// How long a new track waits for a cover nothing announces before showing the app instead.
    @ObservationIgnored var coverWait: TimeInterval = 1
    /// Between tracks, or while a stream catches up, a player can publish nothing for a moment. The track showing
    /// stays as it is and is read again shortly; only a read that still finds nothing then lets it go. Like the iPhone,
    /// a track change never folds the island away and back. A pause isn't a gap: the player still names its track.
    private func bridgesGap() -> Bool {
        guard source != nil else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let since = gapSince ?? now
        guard now - since < gapAllowance else { return false }
        gapSince = since
        readAgain(after: since + gapAllowance - now)
        return true
    }
    /// One more read shortly, for what a player publishes a moment late, or what no announcement will report.
    private func readAgain(after wait: TimeInterval) {
        guard readAgainTask == nil else { return }
        readAgainTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.readAgainTask = nil
            self.chooser.checkShownAgain = true; self.changeWaiting = true; self.readWaitingChange()
        }
    }
    private func gapClosed() { gapSince = nil; readAgainTask?.cancel(); readAgainTask = nil }
    private func clearPlayback() {
        gapClosed()
        // Pauses and brief gaps retain artwork. A finished session no longer needs it.
        covers = MediaCoverCache()
        title = String(localized: "Nothing playing"); artist = ""; setSource(nil, name: String(localized: "Now Playing"))
        seekTask?.cancel(); cancelScrub(); seekSupported = false; identifier = ""; playerPath = ""
        endCoverHandoff()
        artwork = nil; coverOnItsWay = false; timeline = nil; playing = false; systemTransport = false; artworkKey = ""; currentProcessID = 0
        artworkTask?.cancel()
    }
    func stop() {
        generation += 1; changeWaiting = false; retriedChangingSession = false
        cancelFallback()
        discoveryRevision += 1
        discoveryTime = -.infinity
        discoveredPlayers = []
        sleepTimer.cancel(); selectionLoading = false
        updateTask?.cancel(); updateTask = nil; refreshing = false
        if started {
            NowPlayingHelper.shared.onChange = nil
            NowPlayingHelper.shared.stop()
            started = false
        }
        artworkTask?.cancel(); commandTask?.cancel()
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }; observers.removeAll()
        wakeObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }; wakeObservers.removeAll()
        commandPending = false; chooser.forget()
        clearPlayback(); message = nil; systemAvailable = false
    }
    func openPlayer() {
        guard let app = parentSource ?? source, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
    /// The controls submit and return immediately. Callers that need the outcome
    /// can wait for this specific command, including its confirmation read.
    @discardableResult
    func command(_ command: String) -> Task<Void, Never>? {
        guard !commandPending, !selectionLoading, let item = itemIdentity else { return nil }
        let action: MediaPlaybackAction
        switch command {
        case "playpause": action = playing ? .pause : .play
        case "next track": action = .next
        case "previous track": action = .previous
        default: return nil
        }
        let request = MediaPlaybackRequest(item: item, action: action)
        // A paused player on the island isn't read again on its own; this click is worth a look.
        chooser.checkShownAgain = true
        let usesSystem = systemTransport
        let currentGeneration = generation
        let transport = playbackTransport
        commandTask?.cancel()
        commandPending = true
        // Discard a read started before this click, rather than painting stale playing/paused state over the command's
        // eventual result. Whatever it was reading is read again once the command is done.
        if refreshing { changeWaiting = true }
        updateTask?.cancel(); refreshing = false
        commandTask = Task { [weak self] in
            let result = await transport(request, usesSystem)
            guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
            self.commandPending = false
            guard self.itemIdentity == item else { return }
            if result == .submitted {
                self.message = nil
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, self.itemIdentity == item else { return }
                let changesRate = action == .play || action == .pause
                if changesRate && self.playing == (action == .play) { return }
                self.changeWaiting = true; self.readWaitingChange()
                if changesRate { await self.noticeIfIgnored(action, by: item, generation: currentGeneration) }
            } else {
                self.message = result.stale ? String(localized: "The player changed. Try again on the current track.") : String(localized: "This player didn’t accept the command. Open it to control playback.")
                if result.stale {
                    self.changeWaiting = true; self.readWaitingChange()
                    await self.updateTask?.value
                }
            }
        }
        return commandTask
    }
    /// A player can take a command and do nothing with it. Chrome does that for a background tab it has put to sleep,
    /// and leaves the media keys unanswered too, so say so rather than leave the button looking broken.
    private func noticeIfIgnored(_ action: MediaPlaybackAction, by item: MediaItemIdentity, generation expected: Int) async {
        // A successful readback needs no timer. An unconfirmed command keeps
        // the original two-second grace period, including time spent reading.
        let deadline = ContinuousClock.now + .seconds(2)
        await updateTask?.value
        guard !Task.isCancelled, generation == expected, itemIdentity == item,
              playing != (action == .play) else { return }
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        guard !Task.isCancelled, generation == expected, itemIdentity == item,
              playing != (action == .play), !refreshing, !commandPending else { return }
        message = String(localized: "\(sourceName) didn’t respond. Open it to control playback.")
    }
}
