import AVFoundation
import Testing
@testable import Brim

/// Run on a quiet Mac. All samples are zero and the player itself is muted.
/// The OS can accept listener registration without delivering an output edge,
/// so test actual transitions in both directions.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BRIM_TEST_AUDIO_ACTIVITY"] == "1"))
@MainActor func silentOutputWakesAndReleasesMediaObservation() async throws {
    let (events, sink) = AsyncStream<Bool?>.makeStream()
    let observation = AudioDeviceActivity.observe { sink.yield($0) }
    let timeout = Task {
        try await Task.sleep(for: .seconds(12))
        sink.finish()
    }
    defer {
        timeout.cancel()
        observation.cancel()
        sink.finish()
    }
    var iterator = events.makeAsyncIterator()
    let initial = await iterator.next()
    try #require(initial == .some(false))

    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    engine.attach(player)
    let mixer = engine.mainMixerNode
    let format = mixer.outputFormat(forBus: 0)
    engine.connect(player, to: mixer, format: format)
    let silence = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
    silence.frameLength = 4096
    let channels = try #require(silence.floatChannelData)
    for channel in 0..<Int(format.channelCount) {
        channels[channel].update(repeating: 0, count: 4096)
    }
    player.volume = 0
    player.scheduleBuffer(silence, at: nil, options: .loops, completionHandler: nil)
    try engine.start()
    player.play()
    let running = await iterator.next()
    player.stop()
    engine.stop()
    try #require(running == .some(true))
    let stopped = await iterator.next()
    #expect(stopped == .some(false))
}
