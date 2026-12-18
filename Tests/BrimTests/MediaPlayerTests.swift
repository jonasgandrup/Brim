import AppKit
import Testing
@testable import Brim

private let playerA = MediaPlayer(source: "test.a", name: "Player A", processID: 111)
private let playerB = MediaPlayer(source: "test.b", name: "Player B", processID: 222)

private func session(_ player: MediaPlayer, title: String = "Track", rate: Double = 1) -> SystemMediaSnapshot {
    .init(available: true, title: title, source: player.source, sourceName: player.name, rate: rate, duration: 200, position: 10, identifier: title, canSeek: true, playerPath: player.id, processID: player.processID)
}

/// What a player reports, changed by a test as it goes.
@MainActor private final class Reported {
    var value: SystemMediaSnapshot
    init(_ value: SystemMediaSnapshot) { self.value = value }
}

@MainActor private func settled(_ media: MediaService) async {
    for _ in 0..<100 {
        if !media.refreshing && !media.selectionLoading { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@Test @MainActor func pinnedPlayerIgnoresAnotherAppsGlobalSessionAndUnpins() async {
    let media = MediaService()
    media.playersReader = { [playerA, playerB] }
    media.snapshotReader = { session(playerB) }
    media.playerReader = { session($0) }
    media.selectPlayer(playerA); await settled(media)
    #expect(media.source == playerA.source); #expect(media.pinnedPlayer == playerA)
    media.refresh(); await settled(media)
    #expect(media.source == playerA.source)
    media.selectPlayer(nil); await settled(media)
    #expect(media.source == playerB.source); #expect(media.pinnedPlayer == nil)
    media.stop()
}

@Test @MainActor func closedPinnedPlayerDoesNotFallBackToAnotherApp() async {
    let media = MediaService()
    media.playersReader = { [playerB] }
    media.snapshotReader = { session(playerB) }
    media.playerReader = { _ in .init(available: true) }
    media.selectPlayer(playerA); await settled(media)
    #expect(media.pinnedPlayer == playerA)
    #expect(media.source == nil); #expect(media.message?.contains("Player A") == true)
    media.stop()
}

@Test @MainActor func rapidlySwitchingPinsDoesNotRestoreAnOldSelection() async {
    let media = MediaService()
    media.playersReader = { [playerA, playerB] }
    media.playerReader = { player in
        if player == playerA { try? await Task.sleep(for: .milliseconds(60)) }
        return session(player)
    }
    media.selectPlayer(playerA)
    await Task.yield()
    media.selectPlayer(playerB); await settled(media)
    try? await Task.sleep(for: .milliseconds(80))
    #expect(media.source == playerB.source); #expect(media.pinnedPlayer == playerB)
    #expect(!media.selectionLoading)
    media.stop()
}

@Test @MainActor func coversAreReusedWithoutAnAppIconFlash() {
    let media = MediaService()
    let image = NSImage(size: NSSize(width: 8, height: 8))
    image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 8, height: 8).fill(); image.unlockFocus()
    var first = session(playerA)
    first.artwork = image.tiffRepresentation?.base64EncodedString()
    media.apply(first)
    #expect(media.artwork != nil)
    media.apply(session(playerB)); #expect(media.artwork == nil)
    first.artwork = nil; media.apply(first)
    #expect(media.artwork != nil)
    media.apply(session(playerA, title: "Next track")); #expect(media.artwork == nil)
    media.stop()
}

@Test @MainActor func sleepTimerFiresOnceAtDeadlineAndCancellationStopsIt() async {
    let timer = MediaSleepTimer()
    var targets: [MediaPlayer] = []
    timer.pause = { targets.append($0); return .submitted }
    let now = Date()
    timer.start(minutes: 15, player: playerA, at: now)
    await timer.check(at: now.addingTimeInterval(899)); #expect(targets.isEmpty)
    await timer.check(at: now.addingTimeInterval(2000)) // Wake after expiry.
    await timer.check(at: now.addingTimeInterval(3000))
    #expect(targets == [playerA]); #expect(timer.schedule == nil)
    timer.start(minutes: 30, player: playerB, at: now); timer.cancel()
    await timer.check(at: now.addingTimeInterval(10000)); #expect(targets == [playerA])
}

private actor TimerCommands {
    private(set) var requests: [MediaPlaybackRequest] = []
    func send(_ request: MediaPlaybackRequest) -> MediaCommandResult { requests.append(request); return .submitted }
}

@Test @MainActor func nowPlayingStepsAsideOnlyWhileItsOwnAppIsInFront() {
    let media = MediaService()
    #expect(!media.stepsAside(forFrontApp: "com.spotify.client"))
    media.apply(.init(available: true, title: "Song", source: "com.spotify.client", rate: 1))
    #expect(media.stepsAside(forFrontApp: "com.spotify.client"))
    #expect(!media.stepsAside(forFrontApp: "com.apple.Safari"))
    #expect(!media.stepsAside(forFrontApp: nil))
    // A paused track still belongs to the app in front.
    media.apply(.init(available: true, title: "Song", source: "com.spotify.client", rate: 0))
    #expect(media.stepsAside(forFrontApp: "com.spotify.client"))
    media.apply(.init(available: true, title: "Video", source: "com.apple.WebKit.GPU", rate: 1, parentSource: "com.apple.Safari"))
    #expect(media.stepsAside(forFrontApp: "com.apple.Safari"))
    media.apply(.init(available: true, title: "Song", source: "com.spotify.client", rate: 1))
    #expect(!media.stepsAside(forFrontApp: "com.apple.Safari"))
    media.apply(.init(available: true))
    #expect(!media.stepsAside(forFrontApp: "com.spotify.client"))
    media.stop()
}

@Test @MainActor func mediaWithoutArtworkFallsBackToItsAppsIcon() {
    let media = MediaService()
    media.apply(.init(available: true, title: "Video", source: "com.apple.finder", rate: 1))
    #expect(media.artwork == nil && media.sourceIcon != nil)
    media.apply(.init(available: true, title: "Video", source: "test.not.installed", rate: 1))
    #expect(media.sourceIcon == nil)
    // A helper with no app of its own borrows the icon of the app behind it.
    media.apply(.init(available: true, title: "Video", source: "test.not.installed", rate: 1, parentSource: "com.apple.finder"))
    #expect(media.sourceIcon != nil)
    media.stop()
}

@Test func noticesAreSpokenToVoiceOver() {
    #expect(IslandHUD(symbol: "wifi.slash", label: "Offline").announcement == "Offline")
    #expect(IslandHUD(symbol: "battery.25percent", label: "Battery low", battery: 15).announcement.contains("15"))
    #expect(IslandHUD(symbol: "battery.25percent", label: "Battery low", battery: 15).announcement.contains("Battery low"))
}

@Test @MainActor func aSleepTimerKeepsNowPlayingOnTheIslandInsideItsApp() {
    let media = MediaService()
    media.updatePlayers([playerA]); media.apply(session(playerA))
    #expect(media.stepsAside(forFrontApp: playerA.source))
    media.startSleepTimer(minutes: 15)
    #expect(!media.stepsAside(forFrontApp: playerA.source))
    media.sleepTimer.cancel()
    #expect(media.stepsAside(forFrontApp: playerA.source))
    media.stop()
}

@Test @MainActor func sleepTimerPausesItsOriginalPlayerAfterTheCardSwitches() async {
    let recorder = TimerCommands()
    let media = MediaService()
    media.playersReader = { [playerA, playerB] }
    media.sleepTimer.readTrack = { session($0, title: "A later track") }
    media.playbackTransport = { request, _ in await recorder.send(request) }
    media.updatePlayers([playerA, playerB]); media.apply(session(playerA))
    media.startSleepTimer(minutes: 15)
    media.apply(session(playerB))
    await media.sleepTimer.check(at: Date().addingTimeInterval(901))
    let requests = await recorder.requests
    #expect(requests.count == 1); #expect(requests.first?.item.source == playerA.source)
    #expect(requests.first?.action == .pause)
    #expect(requests.first?.item.title == "A later track")
    #expect(media.source == playerB.source); #expect(media.playing)
    media.stop()
}

@Test @MainActor func sleepTimerRejectsAReplacedProcessAndAnAlreadyPausedPlayer() async {
    let recorder = TimerCommands()
    let media = MediaService()
    media.updatePlayers([playerA]); media.apply(session(playerA))
    media.playbackTransport = { request, _ in await recorder.send(request) }
    media.sleepTimer.readTrack = { _ in session(.init(source: playerA.source, name: playerA.name, processID: 999)) }
    media.startSleepTimer(minutes: 15)
    await media.sleepTimer.check(at: Date().addingTimeInterval(901))
    #expect(await recorder.requests.isEmpty)
    #expect(media.sleepTimer.status?.contains("couldn’t") == true)
    media.sleepTimer.readTrack = { session($0, rate: 0) }
    media.startSleepTimer(minutes: 15)
    await media.sleepTimer.check(at: Date().addingTimeInterval(901))
    #expect(await recorder.requests.isEmpty)
    media.stop()
}

@Test @MainActor func trackEndFollowsPausesAndSeekingAndFiresOnce() async {
    let timer = MediaSleepTimer()
    let date = Date()
    let sample = Reported(session(playerA))
    var paused: [String] = []
    timer.readTrack = { _ in sample.value }
    timer.pauseTrack = { paused.append($0.identifier ?? ""); return .submitted }
    timer.startAtTrackEnd(player: playerA, snapshot: sample.value, at: date)
    sample.value.position = 50; sample.value.rate = 0
    await timer.check(at: date.addingTimeInterval(190))
    #expect(timer.schedule?.endOfTrack == true); #expect(paused.isEmpty)
    sample.value.position = 198; sample.value.rate = 1
    await timer.check(at: date.addingTimeInterval(200))
    sample.value.position = 30 // Seeking backwards must not use the old deadline.
    await timer.check(at: date.addingTimeInterval(200.5))
    #expect(paused.isEmpty)
    sample.value.position = 200
    await timer.check(at: date.addingTimeInterval(201))
    await timer.check(at: date.addingTimeInterval(202))
    #expect(paused == ["Track"]); #expect(timer.schedule == nil)
    timer.cancel()
}

@Test @MainActor func trackEndCancelsManualSkipButPausesNaturalNextTrack() async {
    let timer = MediaSleepTimer()
    let date = Date()
    let sample = Reported(session(playerA))
    var paused = 0
    timer.readTrack = { _ in sample.value }
    timer.pauseTrack = { _ in paused += 1; return .submitted }
    timer.startAtTrackEnd(player: playerA, snapshot: sample.value, at: date)
    sample.value = session(playerA, title: "Skipped")
    await timer.check(at: date.addingTimeInterval(1))
    #expect(timer.schedule == nil); #expect(paused == 0)
    sample.value = session(playerA); sample.value.position = 199
    timer.startAtTrackEnd(player: playerA, snapshot: sample.value, at: date)
    sample.value = session(playerA, title: "Next"); sample.value.position = 0
    await timer.check(at: date.addingTimeInterval(1.1))
    #expect(paused == 1); #expect(timer.schedule == nil)
    timer.cancel()
}

@Test @MainActor func trackEndRejectsUnsupportedAndReplacedPlayers() async {
    let timer = MediaSleepTimer()
    let date = Date()
    var sample = session(playerA)
    sample.duration = nil
    timer.startAtTrackEnd(player: playerA, snapshot: sample)
    #expect(timer.schedule == nil)
    sample = session(playerA); sample.identifier = ""
    #expect(!MediaSleepTimer.supportsTrackEnd(sample))
    sample = session(playerA)
    timer.startAtTrackEnd(player: playerA, snapshot: sample, at: date)
    sample.processID = 999; sample.position = 200
    timer.readTrack = { _ in sample }
    var paused = false
    timer.pauseTrack = { _ in paused = true; return .submitted }
    for i in 1...3 { await timer.check(at: date.addingTimeInterval(Double(i))) }
    #expect(!paused); #expect(timer.schedule == nil)
    timer.cancel()
}

@Test @MainActor func cancellingTrackEndDuringAReadPreventsPlaybackCommands() async {
    let timer = MediaSleepTimer()
    var sample = session(playerA); sample.position = 199
    timer.startAtTrackEnd(player: playerA, snapshot: sample)
    timer.readTrack = { _ in
        timer.cancel()
        var ended = session(playerA); ended.position = 200
        return ended
    }
    var paused = false
    timer.pauseTrack = { _ in paused = true; return .submitted }
    await timer.check(at: Date().addingTimeInterval(2))
    #expect(!paused); #expect(timer.schedule == nil)
}

@Test @MainActor func trackEndRemainsBoundToOriginalPlayerWhenCardChanges() async {
    let recorder = TimerCommands()
    let media = MediaService()
    media.updatePlayers([playerA, playerB])
    var start = session(playerA); start.position = 199
    media.apply(start)
    media.sleepTimer.readTrack = { player in var ended = session(player); ended.position = 200; return ended }
    media.playbackTransport = { request, _ in await recorder.send(request) }
    #expect(media.canSleepAtTrackEnd)
    media.startTrackEndSleepTimer()
    media.apply(session(playerB))
    await media.sleepTimer.check(at: Date().addingTimeInterval(2))
    let requests = await recorder.requests
    #expect(requests.count == 1)
    #expect(requests.first?.item.source == playerA.source)
    #expect(requests.first?.item.playerPath == playerA.id)
    #expect(requests.first?.action == .pause)
    #expect(media.source == playerB.source)
    media.stop()
}

// MARK: Following what's playing

/// macOS's Now Playing app, every player's own state, and which players were asked directly.
private actor PlaybackFeed {
    var main: SystemMediaSnapshot
    var rates: [String: Double]
    private(set) var asked: [String] = []
    init(main: SystemMediaSnapshot, rates: [String: Double]) { self.main = main; self.rates = rates }
    func set(main: SystemMediaSnapshot) { self.main = main }
    func set(_ player: MediaPlayer, rate: Double) { rates[player.source] = rate }
    func read(_ player: MediaPlayer) -> SystemMediaSnapshot? {
        asked.append(player.source)
        return rates[player.source].map { session(player, rate: $0) }
    }
    func clearAsked() { asked = [] }
}

@MainActor private func following(_ feed: PlaybackFeed) -> MediaService {
    let media = MediaService()
    media.playersReader = { [playerA, playerB] }
    media.snapshotReader = { await feed.main }
    media.playerReader = { await feed.read($0) }
    media.playbackTransport = { _, _ in .submitted }
    return media
}

@Test func theIslandShowsWhatYouAreListeningTo() {
    let spotify = NowPlayingCandidate(source: "spotify", playing: true, app: true)
    let video = NowPlayingCandidate(source: "chrome", playing: true, app: false)
    let pausedVideo = NowPlayingCandidate(source: "chrome", playing: false, app: false)
    let music = NowPlayingCandidate(source: "music", playing: true, app: true)
    // A video starting in a browser doesn't push music off the island, playing or paused.
    #expect(NowPlayingCandidate.pick(main: video, shown: spotify) == .shown)
    #expect(NowPlayingCandidate.pick(main: pausedVideo, shown: spotify) == .shown)
    // Music outranks a video that was showing; between two apps the newest wins.
    #expect(NowPlayingCandidate.pick(main: spotify, shown: video) == .main)
    #expect(NowPlayingCandidate.pick(main: music, shown: spotify) == .main)
    // Everything paused: what was showing stays, rather than swapping to another paused player.
    var pausedSpotify = spotify; pausedSpotify.playing = false
    #expect(NowPlayingCandidate.pick(main: pausedVideo, shown: pausedSpotify) == .shown)
    // Something playing beats anything paused.
    #expect(NowPlayingCandidate.pick(main: video, shown: pausedSpotify) == .main)
    #expect(NowPlayingCandidate.pick(main: video, shown: nil) == .main)
}

@Test @MainActor func aVideoPausingInTheBrowserLeavesTheMusicOnTheIsland() async {
    // Spotify (B) is playing; a YouTube video (A, in a browser) takes macOS's Now Playing and then pauses.
    let feed = PlaybackFeed(main: session(playerB, rate: 1), rates: [playerA.source: 1, playerB.source: 1])
    let media = following(feed)
    media.isBrowser = { $0 == playerA.source }
    media.refresh(); await settled(media)
    #expect(media.source == playerB.source)
    await feed.set(main: session(playerA, rate: 1))
    media.refresh(); await settled(media)
    #expect(media.source == playerB.source); #expect(media.playing)
    await feed.set(main: session(playerA, rate: 0)); await feed.set(playerA, rate: 0)
    media.refresh(); await settled(media)
    #expect(media.source == playerB.source); #expect(media.playing)
    media.stop()
}

@Test @MainActor func musicAlreadyPlayingUnderAVideoIsFoundOnce() async {
    let feed = PlaybackFeed(main: session(playerA, rate: 1), rates: [playerA.source: 1, playerB.source: 1])
    let media = following(feed)
    media.isBrowser = { $0 == playerA.source }
    media.refresh(); await settled(media)
    #expect(media.source == playerB.source)
    media.stop()
}

@Test @MainActor func pausingWhatsShowingNeverSwapsToAnotherPausedPlayer() async {
    // Spotify (B) is on the island; pausing it makes macOS hand Now Playing to a video that was already paused.
    let feed = PlaybackFeed(main: session(playerB, rate: 1), rates: [playerA.source: 0, playerB.source: 1])
    let media = following(feed)
    media.isBrowser = { $0 == playerA.source }
    media.refresh(); await settled(media)
    await feed.set(playerB, rate: 0); await feed.set(main: session(playerA, rate: 0))
    media.command("playpause"); await settled(media)
    try? await Task.sleep(for: .milliseconds(300)); await settled(media)
    #expect(media.source == playerB.source); #expect(!media.playing)
    // Held as it was: nothing more is read while everything sits paused.
    await feed.clearAsked()
    for _ in 0..<3 { media.refresh(); await settled(media) }
    #expect(await feed.asked.isEmpty); #expect(media.source == playerB.source)
    media.stop()
}

@Test @MainActor func nothingExtraIsReadWhileEverythingSitsPaused() async {
    let feed = PlaybackFeed(main: session(playerA, rate: 0), rates: [playerA.source: 0, playerB.source: 0])
    let media = following(feed)
    media.refresh(); await settled(media)
    #expect(media.source == playerA.source); #expect(!media.playing)
    await feed.clearAsked()
    for _ in 0..<3 { media.refresh(); await settled(media) }
    #expect(await feed.asked.isEmpty)
    media.stop()
}

@Test @MainActor func aNewTrackWaitsForItsCoverInsteadOfFlashingTheAppIcon() async {
    let feed = PlaybackFeed(main: session(playerA, title: "Next track"), rates: [:])
    let media = following(feed)
    media.coverWait = 0.15
    let image = NSImage(size: NSSize(width: 8, height: 8))
    image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 8, height: 8).fill(); image.unlockFocus()
    var first = session(playerA)
    first.artwork = image.tiffRepresentation?.base64EncodedString()
    media.apply(first)
    media.apply(session(playerA, title: "Next track"))
    #expect(media.artwork == nil); #expect(media.coverOnItsWay)
    // Another read in between, as when two announcements arrive, still waits.
    media.apply(session(playerA, title: "Next track"))
    #expect(media.coverOnItsWay)
    // No cover by the read made for it: this player has none for this track, so the app icon is right.
    for _ in 0..<200 {
        if !media.coverOnItsWay { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(!media.coverOnItsWay)
    // A player that never had a cover shows its icon straight away.
    media.apply(session(playerB)); #expect(!media.coverOnItsWay)
    media.stop()
}

@Test func largeArtworkRepliesAndSplitUnicodeStayInOrder() {
    var partial = Data()
    var replies: [NowPlayingHelperLine] = []
    let payload = "🎵" + String(repeating: "A", count: 2_000_000)
    let bytes = Data(("listening\n" + payload + "\nchanged\nnext\n").utf8)
    // Split the emoji and the large payload, then deliver several lines in the final chunk.
    for chunk in [bytes[..<12], bytes[12..<100_000], bytes[100_000...]] {
        NowPlayingHelperLine.consume(chunk, partial: &partial) { replies.append($0) }
    }
    #expect(replies == [.listening, .reply(payload), .changed, .reply("next")])
    #expect(partial.isEmpty)
}

@Test func helperAnnouncementsAreToldApartFromAnswers() {
    #expect(NowPlayingHelperLine("listening") == .listening)
    #expect(NowPlayingHelperLine("changed") == .changed)
    // The script's own empty return value when it ends isn't an answer to anything.
    #expect(NowPlayingHelperLine("") == .ignored)
    #expect(NowPlayingHelperLine(#"{"available":true}"#) == .reply(#"{"available":true}"#))
}

@Test @MainActor func aPlayerThatPublishesNothingBetweenTracksKeepsTheIsland() async {
    let feed = PlaybackFeed(main: session(playerA, title: "One"), rates: [:])
    let media = following(feed)
    media.gapAllowance = 0.2
    media.refresh(); await settled(media)
    #expect(media.title == "One" && media.playing)
    // Between tracks the player names nothing for a moment: the track stays as it was, rather than folding away.
    await feed.set(main: .init(available: true, source: playerA.source))
    media.playbackChanged(); await settled(media)
    #expect(media.source == playerA.source && media.title == "One" && media.playing)
    await feed.set(main: session(playerA, title: "Two"))
    media.playbackChanged(); await settled(media)
    #expect(media.title == "Two" && media.playing)
    // Still nothing when it's read again a moment later, unasked: it's gone.
    await feed.set(main: .init(available: true))
    media.playbackChanged(); await settled(media)
    #expect(media.title == "Two")
    for _ in 0..<100 where media.source != nil { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(media.source == nil && !media.playing)
    media.stop()
}

@Test @MainActor func musicAndSpotifyAccessDoesNotCutTheGapShort() async {
    let feed = PlaybackFeed(main: session(playerA, title: "One"), rates: [:])
    let media = following(feed)
    media.playerAccess = true; media.gapAllowance = 30
    media.refresh(); await settled(media)
    // The gap is held as without access, rather than asking Music and Spotify, who have nothing, for a moment.
    await feed.set(main: .init(available: true, source: playerA.source))
    media.playbackChanged(); await settled(media)
    #expect(media.source == playerA.source && media.title == "One" && media.playing)
    media.stop()
}

@Test @MainActor func nativePlayerSwitchDoesNotWaitForTheOutgoingPlayer() async {
    let chooser = NowPlayingChooser()
    let players = [playerA, playerB]
    var reads = 0
    for player in players {
        chooser.checkShownAgain = true
        let result = await chooser.choose(main: session(player), players: players, isBrowser: { _ in false }) { _ in
            reads += 1
            return nil
        }
        #expect(result.source == player.source)
        #expect(chooser.shown?.source == player.source)
    }
    #expect(reads == 0)
}

@Test func verificationDistinguishesSkippingFromAStuckHelper() {
    let a = session(playerA, title: "First")
    let b = session(playerA, title: "Second")
    let c = session(playerA, title: "Third")
    let unavailable = SystemMediaSnapshot(available: false)
    let changing = SystemMediaSnapshot(available: true, changing: true)
    #expect(SystemMediaBridge.confirmsStaleHelper(first: a, fresh: b, second: a, confirm: b))
    #expect(!SystemMediaBridge.confirmsStaleHelper(first: a, fresh: b, second: b, confirm: c))
    #expect(!SystemMediaBridge.confirmsStaleHelper(first: a, fresh: b, second: a, confirm: c))
    #expect(!SystemMediaBridge.confirmsStaleHelper(first: a, fresh: a, second: a, confirm: a))
    #expect(!SystemMediaBridge.confirmsStaleHelper(first: a, fresh: unavailable, second: a, confirm: unavailable))
    #expect(!SystemMediaBridge.confirmsStaleHelper(first: changing, fresh: b, second: changing, confirm: b))
}

@Test @MainActor func aShownPlayerGetsOneRetryBeforeItIsDropped() async {
    let chooser = NowPlayingChooser()
    let notBrowser: (String?) -> Bool = { _ in false }
    let players = [playerA, playerB]
    _ = await chooser.choose(main: session(playerA), players: players, isBrowser: notBrowser) { _ in nil }
    var reads = 0
    let kept = await chooser.choose(main: session(playerB, rate: 0), players: players, isBrowser: notBrowser) { player in
        reads += 1; return reads == 1 ? nil : session(player)
    }
    #expect(kept.source == playerA.source); #expect(reads == 2)
    reads = 0
    let dropped = await chooser.choose(main: session(playerB, title: "Other", rate: 0), players: players, isBrowser: notBrowser) { _ in
        reads += 1
        return nil
    }
    #expect(dropped.source == playerB.source)
    #expect(reads == 2) // One retry. The search for other players must skip this one.
}

@Test @MainActor func aReadCalledOffMidwayStillFindsMusicUnderneathNextTime() async {
    let chooser = NowPlayingChooser()
    // Something paused is Now Playing while music plays on underneath, and the look for it is called off halfway.
    let calledOff = Task { @MainActor in
        await chooser.choose(main: session(playerB, rate: 0), players: [playerA, playerB], isBrowser: { _ in false }) { player in
            withUnsafeCurrentTask { $0?.cancel() }
            return session(player)
        }
    }
    #expect(await calledOff.value.source == playerB.source)
    // The read that replaces it looks again, rather than taking the paused player as already weighed.
    let next = await chooser.choose(main: session(playerB, rate: 0), players: [playerA, playerB], isBrowser: { _ in false }) { session($0) }
    #expect(next.source == playerA.source)
}

@Test @MainActor func theSameTrackDoesNotDecodeItsCoverAgain() throws {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let media = MediaService()
    var snapshot = session(playerA); snapshot.artwork = png.base64EncodedString()
    media.apply(snapshot)
    let first = try #require(media.artwork)
    media.apply(snapshot)
    #expect(media.artwork === first)
    media.stop()
}

@Test func helperRequestsKeepUnicodeInsideOneLine() throws {
    let arguments = ["read", "", "", "com.spotify.client\nBlåbærsyltetøj 🎵\nid"]
    let line = try #require(NowPlayingHelper.requestLine(arguments))
    #expect(!line.contains(0x0A))
    #expect(try JSONSerialization.jsonObject(with: line) as? [String] == arguments)
}

@Test func aDistrustedHelperIsNoLongerAskedAnything() {
    let helper = NowPlayingHelper()
    #expect(helper.trusted)
    helper.distrust(reason: "test")
    #expect(!helper.trusted)
    #expect(!helper.isRunning)
}

private actor ReadCounter {
    private(set) var count = 0
    func read(_ player: MediaPlayer) async -> SystemMediaSnapshot? {
        count += 1
        try? await Task.sleep(for: .milliseconds(30))
        return session(player)
    }
}

@Test @MainActor func changesAnnouncedDuringAReadAreReadOnceItEnds() async {
    let reads = ReadCounter()
    let media = MediaService()
    media.playersReader = { [] }
    media.playerReader = { _ in nil }
    media.isBrowser = { _ in false }
    media.snapshotReader = { await reads.read(playerA) }
    media.refresh()
    // Both arrive while the first read is under way: one more read, right after it, covers them.
    media.playbackChanged(); media.playbackChanged()
    for _ in 0..<100 {
        if await reads.count == 2, !media.refreshing { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
    try? await Task.sleep(for: .milliseconds(80))
    #expect(await reads.count == 2)
    #expect(media.source == playerA.source)
    media.stop()
}

private func coverPNG(side: Int) throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

@Test @MainActor func chooserReturnsArtworkWithoutKeepingTheEncodedPayload() async {
    let chooser = NowPlayingChooser()
    var track = session(playerA)
    track.artwork = "encoded cover"
    let result = await chooser.choose(main: track, players: [playerA], isBrowser: { _ in false }, read: { _ in nil })
    #expect(result.artwork == track.artwork)
    #expect(chooser.shown?.title == track.title)
    #expect(chooser.shown?.artwork == nil)
    #expect(chooser.shownPlayer(in: [playerA]) == playerA)
}

@Test @MainActor func bigCoversAreDecodedAtTheSizeTheyreShown() throws {
    let png = try coverPNG(side: 1200)
    let media = MediaService()
    var snapshot = session(playerA); snapshot.artwork = png.base64EncodedString()
    media.apply(snapshot)
    let cover = try #require(media.artwork?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    #expect(max(cover.width, cover.height) == MediaCover.maxPixels)
    #expect(cover.width >= 60 * 2)
    #expect(cover.bytesPerRow * cover.height <= 64 * 1024)
    media.stop()
}

@Test @MainActor func coversAlreadyHereAreOnlyMentioned() throws {
    let png = try coverPNG(side: 64)
    let media = MediaService()
    var first = session(playerA, title: "One"); first.artwork = png.base64EncodedString()
    media.apply(first)
    #expect(media.coversHeld.contains(MediaCoverCache.key(source: playerA.source, title: "One", identifier: "One")))
    media.apply(session(playerA, title: "Two"))
    #expect(media.artwork == nil)
    // Back to the first track: the read only says it has a cover, and the remembered one is shown.
    var back = session(playerA, title: "One"); back.coverHeld = true
    media.apply(back)
    #expect(media.artwork != nil)
    #expect(!media.refreshing)
    media.stop()
}

@Test @MainActor func aCoverLeftOutThatIsNoLongerHereIsAskedForAgain() async throws {
    let encoded = try coverPNG(side: 64).base64EncodedString()
    let withCover: SystemMediaSnapshot = { var value = session(playerA); value.artwork = encoded; return value }()
    let media = MediaService()
    media.playersReader = { [] }
    media.playerReader = { _ in nil }
    media.isBrowser = { _ in false }
    media.snapshotReader = { withCover }
    var held = session(playerA); held.coverHeld = true
    media.apply(held)
    for _ in 0..<100 {
        if media.artwork != nil { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(media.artwork != nil)
    media.stop()
}

@Test @MainActor func playerDiscoveryCannotPublishAfterStopOrAfterANewerResult() async {
    let media = MediaService()
    defer { media.stop() }
    // A second discovery completes while the first one is suspended.
    media.playersReader = {
        media.playersReader = { [playerB] }
        await media.refreshPlayers()
        return [playerA]
    }
    await media.refreshPlayers()
    #expect(media.players == [playerB])
    media.playersReader = { [weak media] in
        media?.stop()
        return [playerA]
    }
    await media.refreshPlayers()
    #expect(media.players.isEmpty)
}

@Test @MainActor func missingSystemFeedRespectsAutomationAccessDuringFallback() async {
    let media = MediaService()
    defer { media.stop() }
    media.playersReader = { [] }
    media.snapshotReader = { nil }
    var reads = 0
    media.automationReader = { _ in
        reads += 1
        return PlayerSnapshot(source: "com.apple.Music", title: "Native", artist: "Test", playing: true, artwork: nil)
    }
    media.refresh()
    await settled(media)
    #expect(reads == 0 && media.source == nil)
    media.playerAccess = true
    media.refresh()
    await settled(media)
    #expect(reads == 1 && media.title == "Native")
    media.gapAllowance = 0
    media.automationReader = { [weak media] _ in
        media?.playerAccess = false
        return PlayerSnapshot(source: "com.apple.Music", title: "Stale", artist: "Test", playing: true, artwork: nil)
    }
    media.refresh()
    await settled(media)
    #expect(media.source == nil && media.title != "Stale")
}

@Test @MainActor func delayedCoverKeepsOnlyTheDisplayedFrameAndTint() async throws {
    let media = MediaService()
    defer { media.stop() }
    var first = session(playerA)
    first.artwork = try coverPNG(side: 64).base64EncodedString()
    media.apply(first)
    let cover = try #require(media.artwork)
    let tint = media.artworkTint
    var next = session(playerA, title: "Next")
    media.apply(next)
    media.apply(next)
    #expect(media.displayArtwork === cover)
    #expect(media.artwork == nil && media.artworkTint == tint)
    #expect(!media.coversHeld.contains(MediaCoverCache.key(source: playerA.source, title: "Next", identifier: "Next")))
    next.artwork = try coverPNG(side: 80).base64EncodedString()
    media.apply(next)
    let replacement = try #require(media.artwork)
    #expect(replacement !== cover && !media.coverOnItsWay)
    try await Task.sleep(for: .milliseconds(400))
    #expect(media.displayArtwork === replacement)
}

@Test @MainActor func rapidSkipsExpireAndNeverBridgeDifferentPlayers() async throws {
    let media = MediaService()
    defer { media.stop() }
    var first = session(playerA)
    first.artwork = try coverPNG(side: 64).base64EncodedString()
    media.apply(first)
    media.apply(session(playerA, title: "Next"))
    media.apply(session(playerA, title: "Third"))
    #expect(media.displayArtwork != nil && media.artwork == nil)
    for _ in 0..<80 where media.displayArtwork != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(media.displayArtwork == nil && media.artworkTint == .standard)
    media.apply(first)
    media.apply(session(playerA, title: "Next"))
    media.apply(session(playerB))
    #expect(media.displayArtwork == nil && !media.coverOnItsWay)
    media.apply(first)
    media.apply(session(playerA, title: "Next"))
    media.stop()
    #expect(media.displayArtwork == nil)
}

@Test @MainActor func addingTheTwentyFifthCoverKeepsRecentTracks() {
    var cache = MediaCoverCache()
    let cover = NSImage(size: .init(width: 8, height: 8))
    for index in 1...25 {
        cache.remember(cover, source: "Music", title: String(index), identifier: "")
    }
    #expect(cache.keys.count == 24)
    #expect(cache.cover(source: "Music", title: "1", identifier: "") == nil)
    #expect(cache.cover(source: "Music", title: "24", identifier: "") === cover)
}

@Test @MainActor func firstMusicTrackGetsOneChanceToPublishItsCover() async throws {
    let music = MediaPlayer(source: "com.apple.Music", name: "Music", processID: 31)
    var next = session(music)
    next.artwork = try coverPNG(side: 64).base64EncodedString()
    let feed = PlaybackFeed(main: next, rates: [:])
    let media = following(feed)
    defer { media.stop() }
    media.coverWait = 0.05
    media.apply(session(music))
    #expect(media.coverOnItsWay && media.displayArtwork == nil && !media.offersArtworkAccess)
    for _ in 0..<200 where media.artwork == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(media.artwork != nil && !media.coverOnItsWay)
}

@Test @MainActor func aPlayerSwitchMidReadGetsOneRetryWithoutPolling() async throws {
    actor Feed {
        var count = 0
        func read() -> SystemMediaSnapshot {
            count += 1
            if count == 1 { return .init(available: true, changing: true) }
            return session(playerA, title: "Recovered")
        }
    }
    let media = MediaService()
    defer { media.stop() }
    let feed = Feed()
    media.playersReader = { [] }
    media.snapshotReader = { await feed.read() }
    media.refresh()
    for _ in 0..<120 where media.title != "Recovered" { try await Task.sleep(for: .milliseconds(10)) }
    #expect(media.title == "Recovered")
    #expect(await feed.count == 2)
}

/// Opt in only with Spotify open on a track. Read the actual player without changing playback,
/// writing the cover to disk or printing the user's track details.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BRIM_TEST_SPOTIFY_ART"] == "1"))
@MainActor func spotifyArtworkFromTheRunningPlayer() async throws {
    let source = "com.spotify.client"
    guard PlayerAutomation.runningPlayers().contains(source) else {
        Issue.record("Open Spotify on a track before running this check.")
        return
    }
    let snapshot = await PlayerAutomation.snapshot(runningPlayers: [source])
    guard let snapshot, snapshot.source == source, let data = snapshot.artwork else {
        Issue.record("The running player did not supply artwork.")
        return
    }
    let image = try #require(MediaCover.thumbnail(data))
    #expect(max(image.width, image.height) <= MediaCover.maxPixels)
    let cached = await PlayerAutomation.snapshot(runningPlayers: [source], coverAlreadyHeld: (source, snapshot.title))
    #expect(cached?.source == source && cached?.artwork == nil)
}

@Test @MainActor func duplicatePlayerAndSystemAnnouncementsShareOneRead() async throws {
    let media = MediaService()
    defer { media.stop() }
    let reads = ReadCounter()
    media.playersReader = { [] }
    media.snapshotReader = { await reads.read(playerA) }
    media.scheduleFallback()
    media.scheduleFallback()
    media.playbackChanged()
    await settled(media)
    // Start the no-duplicate window after the first read has actually finished.
    try await Task.sleep(for: .milliseconds(350))
    #expect(await reads.count == 1)
    #expect(media.source == playerA.source)
    // If macOS stays silent, native notifications still get through.
    media.scheduleFallback()
    media.scheduleFallback()
    for _ in 0..<120 {
        if await reads.count >= 2 { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    await settled(media)
    #expect(await reads.count == 2)
    media.scheduleFallback()
    media.stop()
    try await Task.sleep(for: .milliseconds(300))
    #expect(await reads.count == 2)
    #expect(media.source == nil)
}

@Test @MainActor func staleCoverHintsCannotCreateARefreshLoop() async throws {
    actor StaleFeed {
        var count = 0
        func read() -> SystemMediaSnapshot {
            count += 1
            var snapshot = session(playerA)
            snapshot.coverHeld = count <= 8
            return snapshot
        }
    }
    let feed = StaleFeed()
    let media = MediaService()
    defer { media.stop() }
    media.playersReader = { [] }
    media.snapshotReader = { await feed.read() }
    media.refresh()
    await settled(media)
    #expect(await feed.count == 2)
    #expect(media.playing && media.artwork == nil)
    var recovered = session(playerA)
    recovered.artwork = try coverPNG(side: 64).base64EncodedString()
    media.apply(recovered)
    #expect(media.artwork != nil)
    #expect(media.coversHeld.count == 1)
    media.stop()
    #expect(media.coversHeld.isEmpty)
}

@Test @MainActor func confirmedPauseSkipsTheCommandFollowupRead() async throws {
    let media = MediaService()
    defer { media.stop() }
    let reads = ReadCounter()
    media.playersReader = { [] }
    media.snapshotReader = { await reads.read(playerA) }
    media.playbackTransport = { _, _ in .submitted }
    media.apply(session(playerA))
    media.command("playpause")
    for _ in 0..<100 where media.commandPending { try await Task.sleep(for: .milliseconds(10)) }
    media.apply(session(playerA, rate: 0))
    try await Task.sleep(for: .milliseconds(350))
    #expect(await reads.count == 0)
    #expect(!media.playing && media.message == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BRIM_TEST_MEDIA_HELPER"] == "1"))
func realHelperSupportsRepeatedStartReadAndStop() async throws {
    let helper = NowPlayingHelper()
    defer { helper.stop() }
    for _ in 0..<2 {
        helper.keepListening()
        helper.keepListening()
        #expect(helper.isRunning)
        #expect(!helper.dueForVerification())
        let replies = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for _ in 0..<6 {
                group.addTask {
                    guard let reply = await helper.read(["read", "", ""]) else { return false }
                    return (try? JSONDecoder().decode(SystemMediaSnapshot.self, from: Data(reply.utf8))) != nil
                }
            }
            var results: [Bool] = []
            for await valid in group { results.append(valid) }
            return results
        }
        #expect(replies.count == 6 && replies.allSatisfy { $0 })
        helper.stop()
        #expect(!helper.isRunning)
        #expect(await helper.read(["read", "", ""]) == nil)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BRIM_TEST_MEDIA_HELPER"] == "1"))
func aBlockedWriterCannotPreventTimeoutOrRestartDuringBackoff() async throws {
    let gate = DispatchSemaphore(value: 0)
    let helper = NowPlayingHelper { _, _ in
        // Model a full pipe without suspending any system or user process.
        _ = gate.wait(timeout: .now() + 10)
    }
    helper.keepListening()
    defer { gate.signal(); helper.stop() }
    let reply = await helper.read(["read", "", ""])
    #expect(reply == nil && !helper.isRunning)
    #expect(await helper.read(["read", "", ""]) == nil)
    #expect(!helper.isRunning)
    gate.signal()
    for _ in 0..<90 where !helper.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    #expect(helper.isRunning)
}

/// Use a synthetic item so cache and timing checks run even on a silent Mac.
/// The stand-in counts image requests and never reaches a real media session.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BRIM_TEST_MEDIA_HELPER"] == "1"))
func helperOnlyRequestsMissingCoversForDisplay() async {
    let script = SystemMediaBridge.bootstrap + SystemMediaBridge.playerFunctions + #"""
    function run() {
        let requests=0;
        const bytes=$("cover").dataUsingEncoding($.NSUTF8StringEncoding);
        requestedCover=function(path,result,artworkID) {
            requests++;
            return artworkID==='image' ? bytes : null;
        };
        const info=$.NSMutableDictionary.alloc.init;
        const k='kMRMediaRemoteNowPlayingInfo';
        info.setObjectForKey($('Song'),k+'Title');
        info.setObjectForKey($('id'),k+'ContentItemIdentifier');
        info.setObjectForKey($('image'),k+'ArtworkIdentifier');
        const value={path:{client:$({bundleIdentifier:'app'})},info:info};
        if (snapshotFrom(value,null).artwork || requests) return 'timing';
        const cached=snapshotFrom(value,key=>key==='app\nSong\nid');
        if (!cached.coverHeld || cached.artwork || requests) return 'cache';
        const fresh=snapshotFrom(value);
        if (!fresh.artwork || requests!==1) return 'missing';
        info.setObjectForKey(bytes,k+'ArtworkData');
        if (snapshotFrom(value).artwork!==fresh.artwork || requests!==1) return 'inline';
        return 'ok';
    }
    """#
    let (result, success) = await MediaScriptRunner.run(script, javaScript: true)
    #expect(success && result == "ok")
}

@Test @MainActor func sessionFillsAnEmptyPlayerListWithoutExtraReads() async {
    let media = MediaService()
    defer { media.stop() }
    media.playersReader = { [] }
    media.snapshotReader = { session(playerA) }
    media.playerReader = { _ in
        Issue.record("The active session is already known.")
        return nil
    }
    media.refresh(); await settled(media)
    #expect(media.players == [playerA])
    #expect(media.currentPlayer == playerA)
    media.startSleepTimer(minutes: 15)
    #expect(media.sleepTimer.schedule?.player == playerA)
    await media.refreshPlayers()
    #expect(media.players == [playerA])
    media.apply(session(playerB))
    #expect(media.players == [playerB])
    #expect(media.sleepTimer.schedule?.player == playerA)
    media.snapshotReader = { .init(available: true) }
    media.gapAllowance = 0
    media.refresh(); await settled(media)
    #expect(media.players.isEmpty && media.currentPlayer == nil)
}

@Test @MainActor func pickerRequiresABoundSessionAndDeduplicatesByProcess() {
    let media = MediaService()
    defer { media.stop() }
    var item = session(playerA)
    item.processID = 0
    media.apply(item)
    #expect(media.players.isEmpty)
    item.processID = playerA.processID
    item.playerPath = nil
    media.apply(item)
    #expect(media.players.isEmpty)
    media.updatePlayers([playerB, playerA])
    media.apply(session(playerA))
    #expect(media.players == [playerB, playerA])
    media.updatePlayers([playerB])
    #expect(media.players == [playerA, playerB])
    media.stop()
    #expect(media.players.isEmpty)
}

@Test @MainActor func aPinUsesTheChosenProcessWhenTwoPlayersShareAnApp() async {
    let other = MediaPlayer(source: playerA.source, name: "Other", processID: 333)
    let suite = "Brim.Pin.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let media = MediaService(defaults: defaults)
    defer { media.stop(); defaults.removePersistentDomain(forName: suite) }
    media.playersReader = { [other, playerA] }
    media.playerReader = { session($0, title: $0.name) }
    media.selectPlayer(playerA); await settled(media)
    #expect(media.pinnedPlayer == playerA)
    #expect(media.currentPlayer == playerA)
    #expect(media.title == playerA.name)
}

@Test @MainActor func aMissingSavedPinNeverReadsTheGlobalSession() async {
    let suite = "Brim.Pin.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.set(playerA.source, forKey: "mediaPinnedSource")
    let media = MediaService(defaults: defaults)
    defer { media.stop(); defaults.removePersistentDomain(forName: suite) }
    media.playersReader = { [] }
    media.snapshotReader = { Issue.record("Unexpected global read"); return session(playerB) }
    media.playerReader = { _ in Issue.record("Unexpected read of an unresolved PID"); return nil }
    media.refresh(); await settled(media)
    #expect(media.source == nil && media.pinnedPlayer?.processID == 0)
}

@Test @MainActor func onlyEndingPlaybackReleasesCachedArtwork() throws {
    let media = MediaService()
    defer { media.stop() }
    let encoded = try coverPNG(side: 128).base64EncodedString()
    var first = session(playerA, title: "First")
    first.artwork = encoded
    media.apply(first)
    let original = try #require(media.artwork)
    media.apply(session(playerA, title: "First", rate: 0))
    #expect(media.artwork === original)
    var next = session(playerA, title: "Next")
    next.artwork = encoded
    media.apply(next)
    #expect(media.artwork != nil && media.artwork !== original)
    #expect(media.coversHeld.count == 2)
    media.apply(.init(available: true))
    #expect(media.coversHeld.isEmpty && media.displayArtwork == nil)
}

@Test func asciiCoverHintsRoundTripWithoutChangingFraming() throws {
    let arguments = ["read", "", ""] + (1...24).map { "app\nSong \($0)\nidentifier" }
    let line = try #require(NowPlayingHelper.requestLine(arguments))
    #expect(!line.contains(10))
    #expect(try JSONSerialization.jsonObject(with: line) as? [String] == arguments)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BRIM_TEST_MEDIA_HELPER"] == "1"))
func helperFramesUnicodeAndBatchedRequestsAcrossEveryByteBoundary() async {
    let script = SystemMediaBridge.bootstrap + SystemMediaBridge.requestFraming + #"""
    function run() {
        const title='artist\nBlåbær 🎵\nid';
        const text=JSON.stringify(['read','','',title])+'\n'+JSON.stringify(['seek','song'])+'\n';
        const bytes=$(text).dataUsingEncoding($.NSUTF8StringEncoding);
        const size=Number(bytes.length);
        for (let split=0;split<=size;split++) {
            const tags=[];
            const feed=requestReader(function(line) {
                const request=$.NSJSONSerialization.JSONObjectWithDataOptionsError(line,0,null);
                tags.push(ObjC.unwrap(request.firstObject));
                if (tags.length===1 && !request.containsObject(title)) tags.push('bad cover key');
            });
            feed(bytes.subdataWithRange($.NSMakeRange(0,split)));
            feed(bytes.subdataWithRange($.NSMakeRange(split,size-split)));
            if (tags.join(',')!=='read,seek') return 'bad split '+split;
        }
        return 'ok';
    }
    """#
    let (result, success) = await MediaScriptRunner.run(script, javaScript: true)
    #expect(success && result == "ok")
}
