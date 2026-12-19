
/// Explicit refreshes may be skipped while busy. Notifications must survive
/// a slow read or command, but only one follow-up can be useful.
@MainActor final class MediaReadQueue {
    private(set) var running = false
    private(set) var pending = false
    private var task: Task<Void, Never>?

    func request() { pending = true }

    func start(read: @escaping @MainActor () async -> Void, completed: @escaping @MainActor () -> Void) {
        guard !running else { return }
        pending = false
        running = true
        task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await read()
            // A cancelled reader can return after its replacement has started.
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            self.running = false
            completed()
        }
    }

    func cancel(retry: Bool = false) {
        pending = retry && (pending || running)
        task?.cancel()
        task = nil
        running = false
    }

    func waitForCurrentRead() async { await task?.value }
}
