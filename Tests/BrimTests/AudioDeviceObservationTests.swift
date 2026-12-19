import CoreAudio
import Testing
@testable import Brim

@Test @MainActor func audioObservationDeliversABaselineBeforeChanges() async {
    let (events, sink) = AsyncStream<AudioDeviceObservation.Event>.makeStream()
    let observation = AudioDeviceObservation([kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices]) {
        sink.yield($0)
    }
    let deadline = Task {
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        sink.finish()
    }
    defer {
        deadline.cancel()
        sink.finish()
        withExtendedLifetime(observation) {}
    }
    var iterator = events.makeAsyncIterator()
    let first = await iterator.next()
    #expect(first == .initial)
}
