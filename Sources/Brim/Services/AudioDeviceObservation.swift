import CoreAudio
import Foundation

/// Core Audio can connect to its server on the first registration. Keep that
/// work off the UI thread. The same task owns registration and removal, even
/// if the feature is switched off before the server replies.
final class AudioDeviceObservation {
    enum Event: Sendable { case initial, changed }
    private let task: Task<Void, Never>

    init(_ selectors: [AudioObjectPropertySelector],
         receive: @escaping @MainActor @Sendable (Event) async -> Void) {
        // Await each delivery before draining the next event. A slow device query
        // cannot reorder the baseline or leave a burst of reads on the main actor.
        let deliver: @MainActor @Sendable (Event) async -> Void = { event in
            if !Task.isCancelled { await receive(event) }
        }
        task = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            // Notifications contain no values. One outstanding read of the
            // latest state covers a burst of default-device and list changes.
            let (events, sink) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let listener: AudioObjectPropertyListenerBlock = { _, _ in sink.yield(()) }
            let system = AudioObjectID(kAudioObjectSystemObject)
            let queue = DispatchQueue.global(qos: .utility)
            var installed: [AudioObjectPropertyAddress] = []
            for selector in selectors {
                var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
                if AudioObjectAddPropertyListenerBlock(system, &address, queue, listener) == noErr {
                    installed.append(address)
                }
            }
            defer {
                sink.finish()
                for var address in installed {
                    AudioObjectRemovePropertyListenerBlock(system, &address, queue, listener)
                }
            }
            await deliver(.initial)
            guard !installed.isEmpty else { return }
            for await _ in events {
                guard !Task.isCancelled else { return }
                await deliver(.changed)
            }
        }
    }

    deinit { task.cancel() }
}
