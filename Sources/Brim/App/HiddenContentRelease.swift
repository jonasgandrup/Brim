import Foundation

/// A hidden hosting tree can be reused until its deadline or an earlier
/// memory warning. Consume the callback before invoking it so a reopen
/// or a new close can safely schedule a different lifetime.
@MainActor final class HiddenContentRelease {
    private let deadline = MainActorDelay()
    private var pressure: DispatchSourceMemoryPressure?
    private var release: (@MainActor () -> Void)?
    private var generation = 0

    var pending: Bool { release != nil }

    func schedule(after delay: Duration, release: @escaping @MainActor () -> Void) {
        cancel()
        self.release = release
        let ticket = generation
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                // A notification already on the main queue can outlive its source.
                if self?.generation == ticket { self?.releaseNow() }
            }
        }
        pressure = source
        source.resume()
        deadline.schedule(after: delay) { [weak self] in self?.releaseNow() }
    }

    func releaseNow() {
        guard let release else { return }
        cancel()
        release()
    }

    func cancel() {
        guard pending else { return }
        generation += 1
        release = nil
        deadline.cancel()
        pressure?.cancel()
        pressure = nil
    }
}
