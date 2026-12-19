import AppKit

/// Keep a closed window ready for reuse while memory is plentiful. Under
/// pressure, navigation stays in the model and AppKit remembers the frame.
final class BrimSettingsWindow: NSWindow {
    var onDiscard: () -> Void = {}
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
        pressure?.cancel()
        pressure = nil
    }
}
