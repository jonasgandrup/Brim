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

@Test(.timeLimit(.minutes(1))) @MainActor func releasingObservationCancelsInFlightAudioRead() async {
    let entered = AsyncStream<Void>.makeStream()
    let finished = AsyncStream<Bool>.makeStream()
    var observation: AudioDeviceObservation? = AudioDeviceObservation([]) { event in
        #expect(event == .initial)
        entered.continuation.yield(())
        do { try await Task.sleep(for: .seconds(5)) } catch {}
        finished.continuation.yield(Task.isCancelled)
    }
    var start = entered.stream.makeAsyncIterator()
    _ = await start.next()
    withExtendedLifetime(observation) {}
    observation = nil
    var end = finished.stream.makeAsyncIterator()
    let cancelled = await end.next()
    #expect(cancelled == true)
}
