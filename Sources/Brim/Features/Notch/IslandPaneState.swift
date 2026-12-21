import SwiftUI

/// The closing animation still needs its content. A rapid reopen cancels
/// eviction, and a new selection supersedes any unfinished crossfade.
@MainActor @Observable final class IslandPaneState {
    private(set) var mounted = false
    private(set) var displayed: IslandTab = .music
    private(set) var opacity = 1.0
    private let unmount = MainActorDelay()
    private let switchTab = MainActorDelay()

    func setExpanded(_ expanded: Bool) {
        if expanded {
            unmount.cancel()
            if !mounted { mounted = true }
        } else {
            unmount.schedule(after: .milliseconds(600)) { [weak self] in self?.mounted = false }
        }
    }

    /// Once the host has detached there is no closing animation to finish.
    func reset(to tab: IslandTab) {
        unmount.cancel()
        mounted = false
        show(tab)
    }

    func show(_ tab: IslandTab, animated: Bool = false) {
        guard animated else {
            switchTab.cancel()
            if displayed != tab { displayed = tab }
            if opacity != 1 { opacity = 1 }
            return
        }
        withAnimation(.easeOut(duration: 0.07)) { opacity = 0 }
        switchTab.schedule(after: .milliseconds(75)) { [weak self] in
            guard let self else { return }
            self.displayed = tab
            withAnimation(.easeOut(duration: 0.12)) { self.opacity = 1 }
        }
    }
}
