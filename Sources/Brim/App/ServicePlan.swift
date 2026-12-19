/// Capture dependencies in one observation pass. Changes to a preset are
/// coalesced by BrimAppModel before comparing the affected service groups.
struct ServicePlan: Equatable {
    struct Island: Equatable {
        let external, follow, media, screenshots, keepShelf, calendar, transfers: Bool
        let bluetooth, systemChanges, notices, idle, files, clipboard, clock: Bool
    }
    struct Shortcuts: Equatable {
        let sections: Bool
        let modifiers: ShortcutModifiers
    }
    struct Media: Equatable {
        let playerAccess: Bool
    }
    let island: Island?
    let watchAudio: Bool?
    let media: Media?
    let shortcuts: Shortcuts?
    let switcher: SwitcherShortcut?
    let lid: LidFoldStyle?
    let scale, automaticUpdates: Bool

    @MainActor init(_ p: Preferences) {
        island = p.notchEnabled ? Island(
            external: p.showOnExternal, follow: p.followActiveDisplay, media: p.mediaEnabled,
            screenshots: p.screenshotShelf, keepShelf: p.keepShelf, calendar: p.calendarPreview,
            transfers: p.liveTransfers, bluetooth: p.bluetoothBatteries, systemChanges: p.systemChanges,
            notices: p.smallNotices, idle: p.openWhenIdle, files: p.showFiles,
            clipboard: p.showClipboard, clock: p.showClock) : nil
        watchAudio = island != nil ? p.systemChanges : (p.menuBarStatus == .battery ? false : nil)
        media = island != nil && p.mediaEnabled ? Media(playerAccess: p.playerAccess) : nil
        shortcuts = island != nil && p.toolShortcutsEnabled
            ? Shortcuts(sections: p.sectionShortcuts, modifiers: p.toolShortcutModifiers) : nil
        let shortcut = p.shortcut
        switcher = p.switcherEnabled ? shortcut : nil
        lid = p.lidEffectEnabled ? p.lidFoldStyle : nil
        scale = p.scaleEnabled
        automaticUpdates = p.automaticUpdateChecks
    }
}
