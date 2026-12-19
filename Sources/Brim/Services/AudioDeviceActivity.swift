import CoreAudio
import Foundation

/// Watch only device running flags. No taps, process names or audio samples.
/// A device may be in use without playback, so treat activity conservatively.
/// A single worker owns the listener set, including cleanup during cancellation.
enum AudioDeviceActivity {
    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func devices() -> Set<AudioObjectID>? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var key = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let stride = MemoryLayout<AudioObjectID>.stride
        guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size) == noErr,
              Int(size).isMultiple(of: stride) else { return nil }
        if size == 0 { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(system, &key, 0, nil, &size, &ids) == noErr else { return nil }
        return Set(ids.prefix(Int(size) / stride))
    }

    static func observe(_ receive: @escaping @MainActor @Sendable (Bool?) -> Void) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            let system = AudioObjectID(kAudioObjectSystemObject)
            let queue = DispatchQueue(label: "Brim.MediaOutput", qos: .utility)
            let (events, sink) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let listener: AudioObjectPropertyListenerBlock = { _, _ in sink.yield(()) }
            var list = address(kAudioHardwarePropertyDevices)
            var running = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
            guard AudioObjectAddPropertyListenerBlock(system, &list, queue, listener) == noErr else { return }
            var installed = Set<AudioObjectID>()
            defer {
                sink.finish()
                AudioObjectRemovePropertyListenerBlock(system, &list, queue, listener)
                for id in installed { AudioObjectRemovePropertyListenerBlock(id, &running, queue, listener) }
            }
            // Subscribe before reading so a change during setup queues another pass.
            sink.yield(())
            var previous: Bool?
            for await _ in events {
                guard !Task.isCancelled else { return }
                var active: Bool?
                if let current = devices(), !current.isEmpty {
                    for id in installed.subtracting(current) {
                        AudioObjectRemovePropertyListenerBlock(id, &running, queue, listener)
                        installed.remove(id)
                    }
                    for id in current.subtracting(installed) {
                        if AudioObjectAddPropertyListenerBlock(id, &running, queue, listener) == noErr {
                            installed.insert(id)
                        }
                    }
                    active = installed == current ? false : nil
                    for id in installed {
                        var value: UInt32 = 0
                        var size = UInt32(MemoryLayout.size(ofValue: value))
                        guard AudioObjectGetPropertyData(id, &running, 0, nil, &size, &value) == noErr else {
                            active = nil
                            break
                        }
                        if value != 0 { active = true; break }
                    }
                }
                if previous != active {
                    previous = active
                    await receive(active)
                }
            }
        }
    }
}
