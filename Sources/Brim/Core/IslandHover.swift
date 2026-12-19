import Foundation

/// Keep dwell, overview preparation and delayed collapse tied to one pointer session.
/// Callers still check the live screen, buttons and target before opening.
@MainActor final class IslandHover {
    private var intent = HoverIntent()
    private var opening: Task<Void, Never>?
    private let preparationChanged: @MainActor (Bool) -> Void
    private(set) var preparing = false {
        didSet { if preparing != oldValue { preparationChanged(preparing) } }
    }
    let collapse = MainActorDelay()

    init(preparationChanged: @escaping @MainActor (Bool) -> Void) {
        self.preparationChanged = preparationChanged
    }

    func cancelOpening() {
        opening?.cancel()
        opening = nil
        if preparing { preparing = false }
    }

    func cancel() {
        cancelOpening()
        collapse.cancel()
    }

    func left() { intent.left() }
    func spend() { intent.spend() }

    func moved(to point: CGPoint, target: () -> IslandTab, mount: () -> Void,
               canPrepare: @escaping @MainActor () -> Bool,
               open: @escaping @MainActor (IslandTab, Bool) -> Void) {
        guard intent.moved(to: point) else { return }
        cancelOpening()
        // Count cold host layout against the dwell, even before the task starts.
        let deadline = ContinuousClock.now + intent.delay
        let fast = intent.fastApproach
        let tab = target()
        mount()
        opening = Task { [weak self] in
            if tab == .music {
                do { try await Task.sleep(until: deadline - .milliseconds(130), clock: .continuous) }
                catch { return }
                guard !Task.isCancelled else { return }
                if canPrepare() { self?.preparing = true }
            }
            do { try await Task.sleep(until: deadline, tolerance: .milliseconds(2), clock: .continuous) }
            catch { return }
            guard !Task.isCancelled, let self else { return }
            self.opening = nil
            if self.preparing { self.preparing = false }
            open(tab, fast)
        }
    }
}
