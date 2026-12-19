import AppKit

/// Reuse a quick reopen. Release the hosting tree on pressure or after
/// the grace period. The model holds navigation and AppKit retains the frame.
final class BrimSettingsWindow: NSWindow {
    var onDiscard: () -> Void = {}
    private var eviction: Task<Void, Never>?
    private var pressure: DispatchSourceMemoryPressure?

    func present() {
        stopWatchingPressure()
        makeKeyAndOrderFront(nil)
    }

    override func close() {
        super.close()
        stopWatchingPressure()
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.discardIfClosed() }
        }
        pressure = source
        source.resume()
        eviction = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            self?.discardIfClosed()
        }
    }

    func discardIfClosed() {
        guard pressure != nil, !isVisible, !isMiniaturized else { return }
        stopWatchingPressure()
        setFrameAutosaveName("")
        contentView = nil
        onDiscard()
        onDiscard = {}
    }

    private func stopWatchingPressure() {
        eviction?.cancel()
        eviction = nil
        pressure?.cancel()
        pressure = nil
    }
}
