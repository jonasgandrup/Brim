import Foundation

/// A single pending callback. Clear the slot before delivery so a callback
/// can schedule its successor without cancelling itself.
@MainActor final class MainActorDelay {
    private var task: Task<Void, Never>?
    var pending: Bool { task != nil }

    deinit { task?.cancel() }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func schedule(after delay: Duration, perform: @escaping @MainActor () -> Void) {
        cancel()
        // Layout can occupy the main actor before the task first runs.
        // Count that time against the requested delay.
        let deadline = ContinuousClock.now + delay
        task = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            perform()
        }
    }
}
