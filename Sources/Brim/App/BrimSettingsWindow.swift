import AppKit

/// Reuse a quick reopen. Release the hosting tree on pressure or after
/// the grace period. The model holds navigation and AppKit retains the frame.
final class BrimSettingsWindow: NSWindow {
    var onDiscard: () -> Void = {}
    private let eviction = HiddenContentRelease()

    func present() {
        eviction.cancel()
        makeKeyAndOrderFront(nil)
    }

    override func close() {
        super.close()
        eviction.schedule(after: .seconds(60)) { [weak self] in
            guard let self, !self.isVisible, !self.isMiniaturized else { return }
            self.setFrameAutosaveName("")
            self.contentView = nil
            self.onDiscard()
            self.onDiscard = {}
        }
    }

    func discardIfClosed() {
        guard !isVisible, !isMiniaturized else { return }
        eviction.releaseNow()
    }
}
