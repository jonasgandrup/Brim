import AppKit

/// Reuse the native window for quick returns. The model keeps navigation
/// state and AppKit saves the frame, so the closed host can be discarded.
final class BrimSettingsWindow: NSWindow {
    var onDiscard: () -> Void = {}
    private var expiration: Task<Void, Never>?
    private var pressure: DispatchSourceMemoryPressure?

    func present() {
        cancelExpiration()
        makeKeyAndOrderFront(nil)
    }

    override func close() {
        super.close()
        cancelExpiration()
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.discardIfClosed() }
        }
        pressure = source
        source.resume()
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15), tolerance: .seconds(1)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.discardIfClosed()
        }
    }

    func discardIfClosed() {
        guard expiration != nil, !isVisible, !isMiniaturized else { return }
        cancelExpiration()
        setFrameAutosaveName("")
        contentView = nil
        onDiscard()
        onDiscard = {}
    }

    private func cancelExpiration() {
        expiration?.cancel()
        expiration = nil
        pressure?.cancel()
        pressure = nil
    }
}
