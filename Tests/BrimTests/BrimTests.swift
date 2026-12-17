import UniformTypeIdentifiers
import ImageIO
import CoreAudio

import Foundation
import AppKit
import Testing
import Observation
@testable import Brim

@Test func calibrationRequiresRealPositiveDelta() {
    #expect(ScaleCalibration.factor(knownGrams: 50, pressure: 0.2, baseline: 0.2) == nil)
    #expect(ScaleCalibration.factor(knownGrams: 0, pressure: 0.8, baseline: 0.1) == nil)
    #expect(ScaleCalibration.factor(knownGrams: .infinity, pressure: 0.8, baseline: 0.1) == nil)
    #expect(ScaleCalibration.factor(knownGrams: 50, pressure: .nan, baseline: 0.1) == nil)
    #expect(ScaleCalibration.factor(knownGrams: 501, pressure: 0.8, baseline: 0.1) == nil)
}
@Test func calibratedMassAndTare() throws {
    let factor = try #require(ScaleCalibration.factor(knownGrams: 50, pressure: 0.6, baseline: 0.1))
    #expect(abs(factor - 100) < 0.0001)
}
@Test func switcherWrapsBothDirections() {
    #expect(SwitcherSelection.next(2, count: 3, backwards: false) == 0)
    #expect(SwitcherSelection.next(0, count: 3, backwards: true) == 2)
    #expect(SwitcherSelection.next(0, count: 0, backwards: false) == 0)
    #expect(SwitcherSelection.next(0, count: 1, backwards: true) == 0)
}
@Test func islandStepsAsideOnlyForWhatItReallyCovers() {
    let wings = MenuBarClearance.wings(of: CGRect(x: 100, y: 0, width: 300, height: 32), cutoutWidth: 200)
    #expect(wings == [100...150, 350...400])
    let covered: [ClosedRange<CGFloat>] = [120...140]
    func aside(_ now: Bool, _ x: CGFloat, _ items: [ClosedRange<CGFloat>]) -> Bool {
        MenuBarClearance.stepsAside(aside: now, x: x, wings: wings, covered: items)
    }
    // Nothing underneath: the wing stays put, so opening a menu elsewhere never makes it blink.
    #expect(!aside(false, 130, []))
    #expect(!aside(false, 110, covered))
    #expect(aside(false, 130, covered))
    // Once aside it holds across both wings, then returns at the camera or away from the island.
    #expect(aside(true, 110, covered))
    #expect(aside(true, 380, covered))
    #expect(!aside(true, 250, covered))
    #expect(!aside(true, 500, covered))
    // An item beyond the wings is nothing to step aside for.
    #expect(!aside(false, 500, [490...510]))
}
@Test func switcherPanelFitsItsWindowsWithinTheScreen() {
    let wide: CGFloat = 3000
    let one = SwitcherLayout.panelSize(count: 1, available: wide), three = SwitcherLayout.panelSize(count: 3, available: wide)
    // A lone window keeps room for its name, and each further window adds one tile.
    #expect(one.width == SwitcherLayout.minimumWidth)
    #expect(three.width == 3 * (SwitcherLayout.tile.width + SwitcherLayout.tileInset * 2) + 2 * SwitcherLayout.spacing + SwitcherLayout.padding * 2)
    #expect(SwitcherLayout.panelSize(count: 40, available: 1200).width == 1200)
    // The height never depends on the windows, so the panel doesn't jump as they change.
    #expect(one.height == three.height && three.height < 170)
    #expect(SwitcherLayout.panelSize(count: 0, available: wide).width == SwitcherLayout.minimumWidth)
}
@Test @MainActor func preferencesPersistAndHaveConservativeDefaults() throws {
    let suite = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    #expect(!preferences.switcherEnabled)
    #expect(preferences.mediaEnabled)
    #expect(!preferences.playerAccess)
    #expect(preferences.toolShortcutsEnabled && !preferences.sectionShortcuts)
    #expect(preferences.level == .essentials)
    #expect(!preferences.showFiles && !preferences.showClipboard && !preferences.showClock)
    #expect(preferences.smallNotices && !preferences.openWhenIdle && !preferences.islandGestures && !preferences.menuLockMac)
    preferences.notchEnabled = false; preferences.shortcut = .option
    let restored = Preferences(defaults: defaults)
    #expect(!restored.notchEnabled)
    #expect(restored.shortcut == .option)
    // Keys are the property names, so values written by earlier versions still load.
    #expect(defaults.string(forKey: "shortcut") == "option")
    #expect(defaults.object(forKey: "notchEnabled") as? Bool == false)
}
@Test @MainActor func preferencesClampOnWriteAndIgnoreUnknownValues() throws {
    let suite = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("sepia", forKey: "appearance")
    let preferences = Preferences(defaults: defaults)
    #expect(preferences.appearance == .system)
    preferences.chargeTarget = 140
    #expect(preferences.chargeTarget == 100)
    #expect(defaults.integer(forKey: "chargeTarget") == 100)
    preferences.lowBatteryAlert = 2
    #expect(preferences.lowBatteryAlert == 5)
    preferences.lowBatteryAlert = 0
    #expect(preferences.lowBatteryAlert == 0)
    #expect(Preferences(defaults: defaults).lowBatteryAlert == 0)
}
@Test func islandKeepsCameraClearAndAnchorsExpansionToTopCenter() {
    let layout = IslandLayout(cutoutWidth: 190, menuBarHeight: 32, hasHardwareNotch: true)
    let display = CGRect(x: -1512, y: 200, width: 1512, height: 982)
    let compact = layout.frame(on: display, expanded: false)
    let expanded = layout.frame(on: display, expanded: true)
    #expect(compact.width > layout.cutoutWidth)
    #expect(compact.height == layout.menuBarHeight)
    #expect(compact.midX == display.midX)
    #expect(compact.maxY == display.maxY)
    #expect(expanded.midX == compact.midX)
    #expect(expanded.maxY == compact.maxY)
    #expect(expanded.minY < compact.minY)
}

@Test func islandOnUnnotchedDisplayUsesFloatingPill() {
    let layout = IslandLayout(cutoutWidth: 190, menuBarHeight: 28, hasHardwareNotch: false)
    let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let frame = layout.frame(on: display, expanded: false)
    #expect(frame.width == 196)
    #expect(frame.height == 38)
    #expect(frame.maxY == display.maxY - 8)
    #expect(frame.midX == display.midX)
}

@Test func idleIslandDoesNotShowPlaceholderActivity() {
    #expect(IslandPresentation.resolve(expanded: false, mediaEnabled: false, playing: false, hasSource: false, hasFeedback: false) == .hidden)
    #expect(IslandPresentation.resolve(expanded: false, mediaEnabled: true, playing: false, hasSource: true, hasFeedback: false) == .hidden)
    #expect(IslandPresentation.resolve(expanded: false, mediaEnabled: true, playing: true, hasSource: false, hasFeedback: false) == .hidden)
    #expect(IslandPresentation.resolve(expanded: false, mediaEnabled: false, playing: true, hasSource: true, hasFeedback: false) == .hidden)
}

@Test func islandAppearsOnlyForPlaybackFeedbackOrAnExplicitOpen() {
    #expect(IslandPresentation.resolve(expanded: false, mediaEnabled: true, playing: true, hasSource: true, hasFeedback: false) == .compact)
    #expect(IslandPresentation.resolve(expanded: false, mediaEnabled: false, playing: false, hasSource: false, hasFeedback: true) == .compact)
    #expect(IslandPresentation.resolve(expanded: true, mediaEnabled: false, playing: false, hasSource: false, hasFeedback: false) == .expanded)
}

@Test func hingeReportAndPhysicalClosingProgress() {
    #expect(HingeMotion.decode([1, 99, 0]) == 99)
    #expect(HingeMotion.decode([1, 181, 0]) == nil)
    #expect(HingeMotion.decode([2, 99, 0]) == nil)
    #expect(HingeMotion.decode([1, 99]) == nil)
    #expect(HingeMotion.progress(angle: 99, reference: 99) == 0)
    #expect(HingeMotion.progress(angle: 95, reference: 99) == 0)
    #expect(HingeMotion.progress(angle: 60, reference: 99) > 0)
    #expect(HingeMotion.progress(angle: 10, reference: 99) == 1)
    #expect(HingeMotion.progress(angle: 130, reference: 99) == 0)
    #expect(HingeMotion.progress(angle: .nan, reference: 99) == 0)
}

@Test @MainActor func shelfAcceptsNativeFileProvidersWithoutMovingSourceFiles() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BrimShelfTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appendingPathComponent("sample.txt")
    try Data("File shelf test".utf8).write(to: source)
    let shelf = FileShelf()
    #expect(shelf.accept([NSItemProvider(object: source as NSURL)]))
    for _ in 0..<100 {
        if !shelf.files.isEmpty { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let file = try #require(shelf.files.first)
    #expect(file.url == source.standardizedFileURL)
    #expect(shelf.add([source, directory.appendingPathComponent("missing.txt")]) == 0)
    #expect(shelf.files.count == 1)
    shelf.remove(file)
    #expect(shelf.files.isEmpty)
    #expect(try String(contentsOf: source, encoding: .utf8) == "File shelf test")
    #expect(shelf.add([source]) == 1)
    shelf.clear()
    #expect(shelf.files.isEmpty)
    #expect(FileManager.default.fileExists(atPath: source.path))
}

@Test func duoFoldsVerticallyAndKeepsHorizontalHingeConnected() {
    let size = CGSize(width: 1000, height: 600)
    for progress in [0.0, 0.2, 0.5, 0.8, 1] {
        let fold = DesktopFold(progress: progress)
        let top = fold.corners(size: size, bottom: false)
        let bottom = fold.corners(size: size, bottom: true)
        #expect(top[2].x == bottom[1].x)
        #expect(top[3].x == bottom[0].x)
        #expect(top[2].y == bottom[1].y + size.height / 2)
        #expect(top[0].y < top[3].y)
        #expect(bottom[0].y < bottom[3].y)
        if progress > 0 {
            #expect(top[0].y > 0)
            #expect(top[3].x > top[0].x)
            #expect(bottom[3].y < size.height / 2)
        }
        for corners in [top, bottom] {
            let matrix = FoldProjection.matrix(size: CGSize(width: 1000, height: 300), corners: corners)
            for (index, point) in [CGPoint(x: 0, y: 0), CGPoint(x: 1000, y: 0), CGPoint(x: 1000, y: 300), CGPoint(x: 0, y: 300)].enumerated() {
                let denominator = matrix.m14 * point.x + matrix.m24 * point.y + matrix.m44
                let x = (matrix.m11 * point.x + matrix.m21 * point.y + matrix.m41) / denominator
                let y = (matrix.m12 * point.x + matrix.m22 * point.y + matrix.m42) / denominator
                #expect(abs(x - corners[index].x) < 0.0001)
                #expect(abs(y - corners[index].y) < 0.0001)
            }
        }
    }
    #expect(DesktopFold(progress: 0).corners(size: size, bottom: false)[0] == .zero)
    #expect(DesktopFold(progress: 0.8).opacity == 1)
    #expect(abs(DesktopFold(progress: 1).opacity) < 0.00001)
}

@Test func idleHoverTargetExistsWithoutDrawingSoftwareNotch() {
    let layout = IslandLayout(cutoutWidth: 185, menuBarHeight: 32, hasHardwareNotch: true)
    let display = CGRect(x: -1728, y: 200, width: 1728, height: 1117)
    let target = layout.idleHoverFrame(on: display)
    #expect(target.contains(CGPoint(x: display.midX, y: display.maxY - 30)))
    #expect(target.midX == display.midX)
    // A browser tab just below or beside the camera isn't the island.
    #expect(!target.contains(CGPoint(x: display.midX, y: display.maxY - 34)))
    #expect(!target.contains(CGPoint(x: display.midX + 185 / 2 + 2, y: display.maxY - 10)))
    // Without a notch it stays in the menu bar, off the tabs and title bars just below.
    let plain = IslandLayout(cutoutWidth: 190, menuBarHeight: 28, hasHardwareNotch: false).idleHoverFrame(on: display)
    #expect(plain.contains(CGPoint(x: display.midX, y: display.maxY - 10)))
    #expect(!plain.contains(CGPoint(x: display.midX, y: display.maxY - 26)))
}

@Test func aNoticeTakesLessRoomThanTheFullIsland() {
    let layout = IslandLayout(cutoutWidth: 185, menuBarHeight: 32, hasHardwareNotch: true)
    let notice = layout.surfaceSize(for: .expanded, notice: true)
    #expect(notice == layout.noticeSize)
    #expect(notice.height < layout.expandedSize.height && notice.width <= layout.expandedSize.width)
    #expect(notice.width >= layout.compactSize.width)
    #expect(layout.frame(on: CGRect(x: 0, y: 0, width: 1512, height: 982), expanded: true, notice: true).size == notice)
}
@Test func panelLeavesRoomForTheSpringToOvershoot() {
    let layout = IslandLayout(cutoutWidth: 185, menuBarHeight: 32, hasHardwareNotch: true)
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let open = layout.frame(on: display, expanded: true), panel = layout.panelFrame(on: display)
    #expect(panel.minX < open.minX && panel.maxX > open.maxX && panel.minY < open.minY)
    // Centered on the same line, and still flush with the top of the screen.
    #expect(panel.midX == open.midX && panel.maxY == open.maxY)
}
@Test func swipingHidesOnlyWhatWasShowing() {
    var dismissal = ActivityDismissal()
    #expect(!dismissal.active)
    dismissal.dismiss(["media:a", "timer"])
    #expect(dismissal.active)
    // What was hidden can pause, finish or come back without bringing the island back.
    dismissal.update(["media:a"])
    #expect(dismissal.active)
    dismissal.update(["media:a", "timer"])
    #expect(dismissal.active)
    // Something it wasn't showing does.
    dismissal.update(["media:a", "clipboard"])
    #expect(!dismissal.active)
    // So does a different player, and everything having ended.
    dismissal.dismiss(["media:a"])
    dismissal.update(["media:b"])
    #expect(!dismissal.active)
    dismissal.dismiss(["timer"])
    dismissal.update([])
    #expect(!dismissal.active)
}
@Test func clickGoesToThePlayingAppOnlyWhenHoverCanStillOpenTheIsland() {
    #expect(IslandClick.opensApp(tab: .music, hoverOpensIsland: true, hasPlayer: true))
    #expect(!IslandClick.opensApp(tab: .music, hoverOpensIsland: false, hasPlayer: true))
    #expect(!IslandClick.opensApp(tab: .music, hoverOpensIsland: true, hasPlayer: false))
    #expect(!IslandClick.opensApp(tab: .timer, hoverOpensIsland: true, hasPlayer: true))
    #expect(!IslandClick.opensApp(tab: .files, hoverOpensIsland: true, hasPlayer: true))
}
@Test func barsTakeTheirColorFromTheArtwork() throws {
    func swatch(_ colors: [NSColor]) -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            for (index, color) in colors.enumerated() {
                color.setFill()
                CGRect(x: rect.minX, y: rect.minY + rect.height * CGFloat(index) / CGFloat(colors.count), width: rect.width, height: rect.height / CGFloat(colors.count)).fill()
            }
            return true
        }
    }
    let srgb = { (r: CGFloat, g: CGFloat, b: CGFloat) in NSColor(deviceRed: r, green: g, blue: b, alpha: 1) }
    #expect(ArtworkTint.rgb(of: nil) == .standard)
    let red = ArtworkTint.rgb(of: swatch([srgb(0.9, 0.05, 0.05)]))
    #expect(red.red > red.green + 0.3 && red.red > red.blue + 0.3)
    // A dark cover still gives a color bright enough to read on the black island.
    let dark = ArtworkTint.rgb(of: swatch([srgb(0.05, 0.05, 0.3)]))
    #expect(dark.blue > 0.85)
    // A splash of color on black sets the tone, rather than being averaged away.
    let splash = ArtworkTint.rgb(of: swatch([.black, .black, .black, srgb(0.1, 0.8, 0.1)]))
    #expect(splash.green > splash.red + 0.3 && splash.green > 0.85)
    // Black and white art has no color to give, so the bars go a soft white.
    let gray = ArtworkTint.rgb(of: swatch([srgb(0.4, 0.4, 0.4), .white, .black]))
    #expect(gray.red == gray.green && gray.green == gray.blue && gray.red > 0.8)
}
@Test func openIslandIsOnlyAsTallAsItsContents() {
    let layout = IslandLayout(cutoutWidth: 185, menuBarHeight: 32, hasHardwareNotch: true)
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    // Not measured yet means the full island, so nothing is ever cut off on the way in.
    #expect(layout.surfaceSize(for: .expanded) == layout.expandedSize)
    let short = layout.surfaceSize(for: .expanded, paneHeight: 80)
    #expect(short.height == 32 + IslandLayout.paneTopGap + 80 + IslandLayout.paneBottomGap)
    #expect(short.width == layout.expandedSize.width)
    // Taller contents stop at the full island, and a full pane fills it exactly.
    #expect(layout.surfaceSize(for: .expanded, paneHeight: 400) == layout.expandedSize)
    #expect(layout.surfaceSize(for: .expanded, paneHeight: 176) == layout.expandedSize)
    // The hit area follows the surface, while the panel keeps the size it was made with.
    #expect(layout.frame(on: display, expanded: true, paneHeight: 80).size == short)
    #expect(layout.frame(on: display, expanded: true).size == layout.expandedSize)
    // The measurement belongs to the open island: compact and notices ignore it.
    #expect(layout.surfaceSize(for: .compact, paneHeight: 80) == layout.compactSize)
    #expect(layout.surfaceSize(for: .expanded, notice: true, paneHeight: 80) == layout.noticeSize)
}
@Test @MainActor func clickingAPinCopiesItAndSaysSo() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let shelf = ClipboardShelf()
    board.setString("A note", forType: .string)
    #expect(shelf.pin(from: board))
    let pin = try #require(shelf.pins.first)
    board.clearContents()
    #expect(shelf.justCopied == nil)
    shelf.copyConfirming(pin, to: board)
    #expect(board.string(forType: .string) == "A note")
    #expect(shelf.justCopied == pin.id)
}

@Test func hoverOpensOnlyOnceThePointerRests() {
    var intent = HoverIntent()
    func moved(_ x: CGFloat) -> Bool { intent.moved(to: CGPoint(x: x, y: 100)) }
    var restarted = moved(100)
    #expect(restarted)
    // Small drift keeps the timer running; real movement starts it over.
    restarted = moved(105)
    #expect(!restarted)
    restarted = moved(130)
    #expect(restarted)
    // After the island has opened and closed, it stays closed until the pointer leaves and returns.
    intent.spend()
    restarted = moved(400)
    #expect(!restarted)
    intent.left()
    restarted = moved(400)
    #expect(restarted)
}

@Test func pointerLeavingRoundedCornerCountsAsLeavingIsland() {
    let frame = CGRect(x: 0, y: 0, width: 408, height: 239)
    #expect(!IslandHitRegion.contains(CGPoint(x: 1, y: 1), frame: frame, radius: 34, roundedTop: false))
    #expect(IslandHitRegion.contains(CGPoint(x: 204, y: 1), frame: frame, radius: 34, roundedTop: false))
    #expect(IslandHitRegion.contains(CGPoint(x: 1, y: 238), frame: frame, radius: 34, roundedTop: false))
    #expect(!IslandHitRegion.contains(CGPoint(x: 1, y: 238), frame: frame, radius: 34, roundedTop: true))
}

@Test func lidFoldSetupIdentifiesTheActualBlocker() {
    #expect(LidFoldReadiness.resolve(enabled: true, screenRecording: false, reduceMotion: false, angle: 99) == .permissionNeeded)
    #expect(LidFoldReadiness.resolve(enabled: false, screenRecording: true, reduceMotion: false, angle: 99) == .disabled)
    #expect(LidFoldReadiness.resolve(enabled: true, screenRecording: true, reduceMotion: true, angle: 99) == .reduceMotion)
    #expect(LidFoldReadiness.resolve(enabled: true, screenRecording: true, reduceMotion: false, angle: nil) == .sensorUnavailable)
    #expect(LidFoldReadiness.resolve(enabled: true, screenRecording: true, reduceMotion: false, angle: 10) == .openLid)
    #expect(LidFoldReadiness.resolve(enabled: true, screenRecording: true, reduceMotion: false, angle: 99) == .ready)
}

@Test func desktopSettlesRightAfterTheSpaceChangesOrAfterAShortWaitWithout() {
    // A swipe that lands on another desktop: the Space notification ends it, before or after the fingers lift.
    #expect(!DesktopSettle.settled(began: 10, lifted: 10.3, spaceChanged: 10.5, now: 10.55, overviewOpen: false))
    #expect(DesktopSettle.settled(began: 10, lifted: 10.3, spaceChanged: 10.5, now: 10.63, overviewOpen: false))
    #expect(DesktopSettle.settled(began: 10, lifted: 10.6, spaceChanged: 10.4, now: 10.73, overviewOpen: false))
    // A cancelled swipe or a tap: nothing arrives, so a short wait stands in. An old Space change doesn't count.
    #expect(!DesktopSettle.settled(began: 10, lifted: 10.2, spaceChanged: 9, now: 10.5, overviewOpen: false))
    #expect(DesktopSettle.settled(began: 10, lifted: 10.2, spaceChanged: 9, now: 10.91, overviewOpen: false))
    #expect(DesktopSettle.settled(began: 10, lifted: 10.2, spaceChanged: nil, now: 10.91, overviewOpen: false))
    // Mission Control holds it for as long as it's open.
    #expect(!DesktopSettle.settled(began: 10, lifted: 10.2, spaceChanged: nil, now: 30, overviewOpen: true))
}

@Test func systemDesktopGesturesTakeThreeFingersUnlessThreeFingerDragIsOn() {
    #expect(SystemGestureFingers.minimum(threeFingerHorizontal: nil, threeFingerVertical: nil, threeFingerDrag: false) == 3)
    #expect(SystemGestureFingers.minimum(threeFingerHorizontal: 2, threeFingerVertical: 0, threeFingerDrag: false) == 3)
    #expect(SystemGestureFingers.minimum(threeFingerHorizontal: 0, threeFingerVertical: 0, threeFingerDrag: false) == 4)
    #expect(SystemGestureFingers.minimum(threeFingerHorizontal: 2, threeFingerVertical: 2, threeFingerDrag: true) == 4)
}

@Test func desktopGestureStaysLatchedUntilEveryFingerIsReleased() {
    var contacts = GestureContactLatch(fingers: 3)
    contacts.receive(device: 1, count: 2)
    #expect(!contacts.active)
    contacts.receive(device: 1, count: 3)
    #expect(contacts.active)
    contacts.receive(device: 1, count: 1)
    #expect(contacts.active)
    contacts.receive(device: 2, count: 0)
    #expect(contacts.active)
    contacts.receive(device: 2, count: 100)
    contacts.receive(device: 1, count: 0)
    #expect(!contacts.active)
    var fourFingers = GestureContactLatch(fingers: 4)
    fourFingers.receive(device: 1, count: 3)
    #expect(!fourFingers.active)
}

@Test func stopwatchUsesElapsedTimeAndPreservesPausedLaps() {
    var state = StopwatchState()
    #expect(state.value(at: 10) == 0)
    state.start(at: 10); state.start(at: 12)
    state.lap(at: 15)
    state.pause(at: 17)
    #expect(state.value(at: 100) == 7)
    #expect(state.laps == [5])
    state.start(at: 100); state.pause(at: 103)
    #expect(state.value(at: 200) == 10)
    state.reset(); #expect(state.value(at: 300) == 0)
}

@Test func alarmRollsToTomorrowAndHandlesMissingDSTTime() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Europe/Copenhagen"))
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 19, hour: 10, minute: 30)))
    let time = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 19, hour: 9, minute: 0)))
    let next = try #require(AlarmSchedule.next(time: time, after: now, calendar: calendar))
    #expect(calendar.component(.day, from: next) == 20)
    #expect(calendar.component(.hour, from: next) == 9)
    let beforeDST = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 23)))
    let missingTime = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 2, minute: 30)))
    let dstAlarm = try #require(AlarmSchedule.next(time: missingTime, after: beforeDST, calendar: calendar))
    #expect(dstAlarm > beforeDST)
    #expect(calendar.component(.day, from: dstAlarm) == 29)
}

@Test @MainActor func alarmFiresOnceAndCancelsCleanly() {
    let suite = "BrimClockTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let clock = ClockTools(defaults: defaults, notificationsEnabled: false)
    var count = 0
    clock.onAlarm = { count += 1 }
    let date = Date().addingTimeInterval(3600)
    clock.arm(at: date)
    clock.checkAlarm(at: date.addingTimeInterval(-1)); #expect(count == 0)
    clock.checkAlarm(at: date); clock.checkAlarm(at: date.addingTimeInterval(60))
    #expect(count == 1); #expect(clock.ringing); #expect(clock.alarmDate == nil)
    clock.cancelAlarm(); #expect(!clock.ringing); clock.stop()
}

@Test func nativeForceDecodesOnlyValidSingleContact() {
    var bytes = [UInt8](repeating: 0, count: 96)
    bytes.withUnsafeMutableBytes { buffer in
        buffer.storeBytes(of: Int32(42), toByteOffset: 16, as: Int32.self)
        buffer.storeBytes(of: Int32(4), toByteOffset: 20, as: Int32.self)
        buffer.storeBytes(of: Float(72.5), toByteOffset: 52, as: Float.self)
        let sample = NativeForceSample.decode(buffer.baseAddress, count: 1)
        #expect(sample.grams == 72.5); #expect(sample.touchID == 42)
        #expect(NativeForceSample.decode(buffer.baseAddress, count: 2).grams == nil)
        buffer.storeBytes(of: Float.nan, toByteOffset: 52, as: Float.self)
        #expect(NativeForceSample.decode(buffer.baseAddress, count: 1).grams == nil)
    }
    #expect(NativeForceSample.decode(nil, count: 0).grams == nil)
}

@Test @MainActor func nativeWeighingRequiresZeroAndInvalidatesChangedContact() {
    let suite = "BrimNativeScaleTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let scale = NativeWeighing(defaults: defaults)
    #expect(scale.grams == nil)
    scale.receive(.init(grams: 25, touchID: 1, contactCount: 1))
    #expect(scale.grams == nil)
    scale.tare()
    scale.receive(.init(grams: 75, touchID: 1, contactCount: 1))
    #expect(scale.grams == 50)
    scale.receive(.init(grams: nil, touchID: nil, contactCount: 0))
    #expect(scale.grams == nil); #expect(scale.heldGrams == 50)
    scale.receive(.init(grams: 100, touchID: 2, contactCount: 1))
    #expect(scale.grams == nil)
    scale.tare(); scale.receive(.init(grams: 150, touchID: 3, contactCount: 1))
    #expect(scale.grams == nil)
}

@Test func islandRestorationGrowsFromThePhysicalCameraWithoutFadingIt() {
    let layout = IslandLayout(cutoutWidth: 190, menuBarHeight: 32, hasHardwareNotch: true)
    #expect(layout.surfaceSize(for: .compact, reveal: 0) == CGSize(width: 190, height: 32))
    #expect(layout.surfaceSize(for: .compact, reveal: 1) == layout.compactSize)
    #expect(layout.surfaceSize(for: .expanded, reveal: 1) == layout.expandedSize)
    for step in 0...20 {
        let size = layout.surfaceSize(for: .compact, reveal: Double(step) / 20)
        #expect(size.width >= layout.cutoutWidth)
        #expect(size.height == layout.menuBarHeight)
        let expanded = layout.surfaceSize(for: .expanded, reveal: Double(step) / 20)
        #expect(expanded.width >= layout.cutoutWidth)
        #expect(expanded.height >= layout.menuBarHeight)
        #expect(layout.surfaceSize(for: .hidden, reveal: Double(step) / 20) == CGSize(width: 190, height: 32))
    }
}

@Test func hingeCalibrationFollowsOpeningAfterWakeAndHoldsDuringClosing() {
    var reference: Double? = nil
    for angle in [35.0, 50, 70, 100, 110] {
        reference = HingeMotion.openReference(angle: angle, previous: reference)
        #expect(reference == angle)
        #expect(HingeMotion.progress(angle: angle, reference: reference!) == 0)
    }
    reference = HingeMotion.openReference(angle: 90, previous: reference)
    #expect(reference == 110)
    #expect(HingeMotion.progress(angle: 90, reference: reference!) > 0)
    #expect(HingeMotion.openReference(angle: 100, previous: .nan) == 100)
}

@Test func lidSetupOnlySaysReadyAfterActualDesktopCaptureSucceeds() {
    for check in [LidCaptureCheck.unverified, .checking, .failed("Denied")] {
        let state = LidSetupStatus(readiness: .ready, capture: check)
        #expect(!state.ready); #expect(state.title != "Ready")
    }
    #expect(LidSetupStatus(readiness: .ready, capture: .verified).ready)
    for readiness in [LidFoldReadiness.disabled, .permissionNeeded, .reduceMotion, .sensorUnavailable, .openLid] {
        #expect(!LidSetupStatus(readiness: readiness, capture: .verified).ready)
    }
    #expect(LidSetupStatus(readiness: .ready, capture: .failed("Capture failed")).detail == "Capture failed")
}

@Test func lidRebaselinesOnlyAfterRestingAtAWorkingAngle() {
    #expect(HingeMotion.settledReference(angle: 100, reference: 120, stillFor: 0.5) == 120)
    #expect(HingeMotion.settledReference(angle: 100, reference: 120, stillFor: 2.5) == 100)
    #expect(HingeMotion.settledReference(angle: 20, reference: 120, stillFor: 5) == 120)
    #expect(HingeMotion.settledReference(angle: 130, reference: 120, stillFor: 5) == 120)
}

@Test func switcherOrdersFrontmostThenMostRecentlyUsed() {
    let recent: [pid_t] = [10, 30, 20]
    let order = [20, 40, 30, 10].sorted { WindowSwitcher.rank($0, frontmost: 10, recent: recent) < WindowSwitcher.rank($1, frontmost: 10, recent: recent) }
    #expect(order == [10, 30, 20, 40])
}

@Test func stopwatchClockKeepsRunningMonotonically() {
    let a = ClockTools.continuousNow
    #expect(ClockTools.continuousNow >= a)
}

@Test @MainActor func scalePausesWhenSensorFramesLookUnrecognized() {
    let weighing = NativeWeighing(defaults: UserDefaults(suiteName: "BrimTests.\(UUID().uuidString)")!)
    for _ in 0..<29 { weighing.receive(NativeForceSample(grams: nil, touchID: nil, contactCount: 1, plausible: false)) }
    #expect(!weighing.formatUnrecognized)
    weighing.receive(NativeForceSample(grams: nil, touchID: nil, contactCount: 1, plausible: true))
    for _ in 0..<30 { weighing.receive(NativeForceSample(grams: nil, touchID: nil, contactCount: 1, plausible: false)) }
    #expect(weighing.formatUnrecognized)
}

@Test func doorsFoldIsFlatAtRestAndMeetsAtTheHinge() {
    let size = CGSize(width: 1000, height: 600)
    let flat = DesktopFold(progress: 0).corners(size: size, panel: .leading)
    #expect(flat == [CGPoint(x: 0, y: 0), CGPoint(x: 500, y: 0), CGPoint(x: 500, y: 600), CGPoint(x: 0, y: 600)])
    for progress in [0.3, 0.7, 1.0] {
        let fold = DesktopFold(progress: progress)
        let left = fold.corners(size: size, panel: .leading)
        let right = fold.corners(size: size, panel: .trailing)
        // Both panels end on the shared vertical hinge, in their own frames.
        #expect(abs(left[1].x - 500) < 0.001 && abs(left[2].x - 500) < 0.001)
        #expect(abs(right[0].x) < 0.001 && abs(right[3].x) < 0.001)
        // The hinge edge is recessed vertically; the outer edge stays nearer the viewer.
        #expect(left[1].y > left[0].y && left[2].y < left[3].y)
    }
}

@Test func everySectionShortcutHasItsOwnKey() {
    // The battery has no section of its own: macOS shows it in the menu bar and Control Center.
    #expect(!ToolShortcuts.Tool.allCases.map(\.title).contains("Battery"))
    #expect(Set(ToolShortcuts.Tool.allCases.map(\.keyCode)).count == ToolShortcuts.Tool.allCases.count)
}

@Test func switcherSearchMatchesEveryWordAcrossTitleAndApp() {
    #expect(SwitcherFilter.matches(query: "", title: "Inbox", app: "Mail"))
    #expect(SwitcherFilter.matches(query: "mail inb", title: "Inbox", app: "Mail"))
    #expect(SwitcherFilter.matches(query: "RESUME", title: "Résumé.pdf", app: "Preview"))
    #expect(!SwitcherFilter.matches(query: "mail budget", title: "Inbox", app: "Mail"))
}

@Test func imageToolsConvertAndStripMetadataWithoutTouchingTheOriginal() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BrimImageTools-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    let image = try #require(context.makeImage())
    let original = directory.appendingPathComponent("photo.jpg")
    let destination = try #require(CGImageDestinationCreateWithURL(original as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret place"]] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    let before = try Data(contentsOf: original)

    let stripped = try ShelfImageTools.stripMetadata(original)
    #expect(stripped.lastPathComponent == "photo (no metadata).jpg")
    let strippedSource = try #require(CGImageSourceCreateWithURL(stripped as CFURL, nil))
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(strippedSource, 0, nil) as? [CFString: Any])
    let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
    #expect(exif?[kCGImagePropertyExifUserComment] == nil)

    let png = try ShelfImageTools.convert(original, to: .png)
    #expect(png.pathExtension == "png" && ShelfImageTools.isImage(png))
    #expect(try Data(contentsOf: original) == before)
    #expect(ShelfImageTools.uniqueURL(for: directory.appendingPathComponent("README"), suffix: "", ext: "").lastPathComponent == "README")
}

@Test func calendarPickIgnoresAllDayAndFinishedEvents() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let hour: TimeInterval = 3600
    let event = NextEvent.pick(from: [
        (id: "a", title: "Holiday", start: now - hour, end: now + 10 * hour, allDay: true, meetingURL: nil),
        (id: "b", title: "Done", start: now - 2 * hour, end: now - hour, allDay: false, meetingURL: nil),
        (id: "c", title: "Standup", start: now + 12 * 60, end: now + hour, allDay: false, meetingURL: nil),
        (id: "d", title: "Later", start: now + 5 * hour, end: now + 6 * hour, allDay: false, meetingURL: nil)], now: now)
    #expect(event?.title == "Standup")
    #expect(event?.relative(at: now) == "in 12 min")
}

@Test func theMeetingComingUpIsAnnouncedWhileAnotherIsUnderway() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let events: [NextEvent.Candidate] = [
        (id: "a", title: "Focus", start: now - 3000, end: now + 600, allDay: false, meetingURL: nil),
        (id: "b", title: "Standup", start: now + 600, end: now + 1800, allDay: false, meetingURL: nil)]
    #expect(NextEvent.pick(from: events, now: now)?.title == "Focus")
    let coming = NextEvent.upcoming(from: events, now: now)
    #expect(coming?.title == "Standup")
    // Five minutes before the standup, though the block ends later.
    #expect(abs(NextEvent.nextLook(after: NextEvent.pick(from: events, now: now), upcoming: coming, now: now) - 300.5) < 0.01)
}

@Test func weekdayAlarmsSkipTheWeekend() throws {
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let friday = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 23, hour: 20)))
    let eight = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 7, minute: 30)))
    let daily = try #require(AlarmSchedule.next(time: eight, after: friday, repeat: .daily, calendar: calendar))
    let weekdays = try #require(AlarmSchedule.next(time: eight, after: friday, repeat: .weekdays, calendar: calendar))
    #expect(calendar.component(.weekday, from: daily) == 7)      // Saturday
    #expect(calendar.component(.weekday, from: weekdays) == 2)   // Monday
}

@Test func partialDownloadNamesMapToTheirFinalFiles() {
    let found = TransferScan.partials(in: ["a.zip.crdownload", "movie.mp4.download", "notes.txt", ".hidden.crdownload", "x.part", ".crdownload"])
    #expect(found.map(\.final).sorted() == ["a.zip", "movie.mp4", "x"])
    #expect(TransferScan.safariProgress(["DownloadEntryProgressBytesSoFar": 25, "DownloadEntryProgressTotalToLoad": 100]).fraction == 0.25)
    #expect(TransferScan.safariProgress(["DownloadEntryProgressBytesSoFar": 25]).fraction == nil)
    #expect(TransferScan.safariProgress([:]).bytes == nil)
    #expect(TransferScan.quarantineAgent("0083;5f8e8f1a;sharingd;1234") == "sharingd")
    #expect(TransferScan.quarantineAgent("junk") == nil)
    let known = TransferActivity(id: "1", kind: .download, name: "a", fraction: 0.5)
    let unknown = TransferActivity(id: "2", kind: .download, name: "b", fraction: nil)
    #expect(TransferScan.combinedFraction([known]) == 0.5)
    #expect(TransferScan.combinedFraction([known, unknown]) == nil)
}

@Test @MainActor func downloadsAppearWhileArrivingAndFinishOnce() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BrimDownloads-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let tracker = TransferTracker()
    var finished: [String] = []
    tracker.onFinished = { finished.append($0.name) }
    try Data(repeating: 1, count: 2048).write(to: directory.appendingPathComponent("big.zip.crdownload"))
    tracker.start(directory: directory)
    #expect(tracker.running.map(\.name) == ["big.zip"])
    #expect(tracker.running.first?.bytes == 2048 && tracker.running.first?.fraction == nil)
    try FileManager.default.moveItem(at: directory.appendingPathComponent("big.zip.crdownload"), to: directory.appendingPathComponent("big.zip"))
    tracker.scan(); tracker.scan()
    #expect(tracker.running.isEmpty && finished == ["big.zip"] && tracker.recent.count == 1)
    // A download cancelled before finishing leaves nothing behind.
    try Data([1]).write(to: directory.appendingPathComponent("gone.part"))
    tracker.scan()
    try FileManager.default.removeItem(at: directory.appendingPathComponent("gone.part"))
    tracker.scan()
    #expect(tracker.running.isEmpty && finished == ["big.zip"])
    tracker.stop()
}

@Test @MainActor func aDownloadThatStalledIsStillAnnouncedWhenItFinishes() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BrimDownloads-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let tracker = TransferTracker()
    var finished: [String] = []
    tracker.onFinished = { finished.append($0.name) }
    let old = Date(timeIntervalSinceNow: -300)
    for name in ["slow.zip.crdownload", "leftover.dmg.part", "leftover.dmg"] {
        let path = directory.appendingPathComponent(name).path
        try Data([1]).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: path)
    }
    tracker.start(directory: directory)
    #expect(tracker.running.isEmpty)
    try FileManager.default.moveItem(at: directory.appendingPathComponent("slow.zip.crdownload"), to: directory.appendingPathComponent("slow.zip"))
    try FileManager.default.removeItem(at: directory.appendingPathComponent("leftover.dmg.part"))
    tracker.scan()
    #expect(finished == ["slow.zip"])
    // Once turned off, nothing in Downloads is read any more.
    tracker.stop()
    try Data([1]).write(to: directory.appendingPathComponent("late.zip.part"))
    tracker.scan()
    #expect(tracker.running.isEmpty)
}

@Test @MainActor func hideIslandFromTheMenuBarComesAndGoes() {
    let controller = NotchController()
    controller.setPresentationMode(true)
    #expect(controller.presentationMode)
    controller.setPresentationMode(false)
    #expect(!controller.presentationMode)
}

@Test @MainActor func clipboardPinsSurviveARelaunchAndForgetWhenTurnedOff() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BrimPins-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ClipboardPinStore(directory: directory)
    let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let cgImage = try #require(context.makeImage())
    let png = try #require(NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]))

    let first = ClipboardShelf()
    first.persistence = store
    first.add(.text("Remember me")); first.add(.link(URL(string: "https://example.com")!)); first.add(.image(png))
    let second = ClipboardShelf()
    second.restore(from: store)
    #expect(second.pins.map(\.payload) == first.pins.map(\.payload))
    #expect(second.pins.map(\.id) == first.pins.map(\.id))

    // Removing an image pin deletes its file; turning persistence off deletes everything.
    second.persistence = store
    if let image = second.pins.last { second.remove(image) }
    let pngs = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".png") }
    #expect(pngs.isEmpty)
    second.persistence = nil
    #expect(!FileManager.default.fileExists(atPath: directory.path))
}

@Test @MainActor func pinsBrimCantReadAreLeftAlone() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BrimPins-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let image = directory.appendingPathComponent("\(UUID().uuidString).png")
    try Data([1, 2, 3]).write(to: image)
    try Data("{ not pins".utf8).write(to: directory.appendingPathComponent("pins.json"))
    let store = ClipboardPinStore(directory: directory)
    #expect(store.load() == nil)
    let shelf = ClipboardShelf()
    #expect(!shelf.restore(from: store))
    #expect(FileManager.default.fileExists(atPath: image.path))
    // No index yet is simply no pins.
    #expect(ClipboardPinStore(directory: directory.appendingPathComponent("empty")).load()?.isEmpty == true)
}

@Test @MainActor func islandTabsShowTransfersOnlyWhenUseful() {
    let off = IslandTabBar.items(for: NotchController().visibleTabs)
    #expect(!off.map(\.tab).contains(.transfers) && off.count == 4)
    #expect(IslandTabBar.items(for: [.music, .transfers]).map(\.tab).last == .transfers)
}

@Test func soundOutputsUseTheirDeviceSymbol() {
    #expect(AudioOutput(id: 1, name: "AirPods Pro", transport: kAudioDeviceTransportTypeBluetooth).symbol == "airpods.pro")
    #expect(AudioOutput(id: 2, name: "MacBook Pro Speakers", transport: kAudioDeviceTransportTypeBuiltIn).symbol == "laptopcomputer")
    #expect(AudioOutput(id: 3, name: "Living Room", transport: kAudioDeviceTransportTypeAirPlay).symbol == "airplayaudio")
}

@Test @MainActor func welcomePageIsReachableButNotInTheSidebar() {
    #expect(SettingsPage.allCases.contains(.welcome))
    #expect(!SettingsPage.sidebar.contains(.welcome))
}

@Test func duoTipsTheScreenBackFromTheBottomHinge() {
    let size = CGSize(width: 1000, height: 600)
    #expect(DesktopFold(progress: 0).pushBackCorners(size: size) == [CGPoint(x: 0, y: 0), CGPoint(x: 1000, y: 0), CGPoint(x: 1000, y: 600), CGPoint(x: 0, y: 600)])
    let closing = DesktopFold(progress: 0.8).pushBackCorners(size: size)
    #expect(closing[2].y == 600 && closing[3].y == 600)                       // the hinge edge stays put
    #expect(closing[1].x - closing[0].x < closing[2].x - closing[3].x)        // the top recedes: narrower
    #expect(closing[0].y > 0)                                                  // and lower
    #expect(FoldProjection.matrix(size: size, corners: closing).m14 != 0 || FoldProjection.matrix(size: size, corners: closing).m24 != 0)
    #expect(LidFoldStyle.allCases.first == .duo)
}

@Test func switcherPreviewsMatchByWindowNumberThenByBounds() {
    let frame = CGRect(x: 100, y: 80, width: 900, height: 600)
    let candidates: [ThumbnailMatch.Candidate] = [
        .init(windowID: 11, pid: 7, title: "Inbox", frame: frame),
        .init(windowID: 12, pid: 7, title: "Other", frame: frame.offsetBy(dx: 400, dy: 0)),
        .init(windowID: 13, pid: 8, title: "Inbox", frame: frame),
    ]
    #expect(ThumbnailMatch.pick(windowID: 12, pid: 7, title: "Inbox", frame: frame, from: candidates) == 12)
    // Without a number, a differing title no longer blocks the match; bounds decide.
    #expect(ThumbnailMatch.pick(windowID: nil, pid: 7, title: "Inbox — Mail", frame: frame.offsetBy(dx: 2, dy: 1), from: candidates) == 11)
    // Two equally close windows of the same app are ambiguous, so no preview rather than the wrong one.
    let twins = [ThumbnailMatch.Candidate(windowID: 1, pid: 7, title: nil, frame: frame), .init(windowID: 2, pid: 7, title: nil, frame: frame)]
    #expect(ThumbnailMatch.pick(windowID: nil, pid: 7, title: "A", frame: frame, from: twins) == nil)
}

@Test func islandShortcutOpensAtWhatIsHappening() {
    #expect(BrimCommand(url: URL(string: "brim://open?tool=island")!) == .open(.island))
    #expect(ToolShortcuts.Tool.island.title == "Island")
    #expect(Set(IslandKeys.Key.allCases.map(\.keyCode)).count == IslandKeys.Key.allCases.count)
}

@Test func activityBubbleFitsInsideTheFixedPanel() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    for layout in [IslandLayout(cutoutWidth: 190, menuBarHeight: 32, hasHardwareNotch: true),
                   IslandLayout(cutoutWidth: 190, menuBarHeight: 28, hasHardwareNotch: false)] {
        // The panel never resizes, so the bubble beside the compact island must land inside the expanded frame.
        let compact = layout.frame(on: screen, expanded: false)
        let panel = layout.frame(on: screen, expanded: true)
        #expect(compact.maxX + IslandLayout.bubbleGap + layout.compactSize.height <= panel.maxX)
    }
}

@Test @MainActor func sectionsCanBeAddedOneAtATimeAndWhatsRunningStaysReachable() throws {
    let suite = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    let controller = NotchController()
    controller.start(preferences: preferences, status: SystemStatus(), media: MediaService(defaults: defaults))
    defer { controller.stop() }
    #expect(controller.visibleTabs == [.music])
    controller.countdown.start(seconds: 60)
    #expect(controller.shows(.timer))
    controller.countdown.cancel()
    #expect(!controller.shows(.timer))
    // Adding one section keeps everything else as it was.
    preferences.showFiles = true
    #expect(controller.visibleTabs == [.music, .files])
    #expect(preferences.level == nil)
    preferences.level = .more
    #expect(controller.visibleTabs == [.music, .files, .clipboard, .timer])
    preferences.level = .essentials
    #expect(controller.visibleTabs == [.music])
    // Files stay put but don't keep the compact island up.
    controller.shelf.add([URL(fileURLWithPath: "/tmp")])
    #expect(!controller.shelfHasFiles && controller.compactTab == .music)
    controller.shelf.clear()
}

@Test @MainActor func turningTheIslandOffEndsItsTimerAndAlarm() throws {
    let suite = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    let controller = NotchController()
    controller.start(preferences: preferences, status: SystemStatus(), media: MediaService(defaults: defaults))
    defer { controller.clock.cancelAlarm(); controller.stop() }
    controller.countdown.start(seconds: 600)
    controller.clock.arm(at: Date().addingTimeInterval(3600))
    #expect(controller.countdown.active && controller.clock.alarmDate != nil)
    // With the island gone there'd be nothing to see them by, or to stop them with.
    controller.turnOff()
    #expect(!controller.countdown.active && controller.clock.alarmDate == nil)
}

@Test @MainActor func aSpeakerWithNoBatteryShowsWhereSoundPlays() throws {
    let suite = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    let controller = NotchController()
    controller.start(preferences: preferences, status: SystemStatus(), media: MediaService(defaults: defaults))
    defer { controller.stop() }
    let speaker = BluetoothDevice(id: "9", name: "Kitchen", kind: "Speaker")
    // A notice about the system, so only with those on, the way Everything has them.
    controller.deviceConnected(speaker)
    #expect(controller.hud?.label != "Playing on Kitchen" && controller.feedback != "Playing on Kitchen")
    preferences.systemChanges = true
    controller.deviceConnected(speaker)
    #expect(controller.hud?.label == "Playing on Kitchen" || controller.feedback == "Playing on Kitchen")
}

@Test @MainActor func levelsAreReadBackFromTheSwitchesAndNeverTurnOnWhatAsksPermission() throws {
    let suite = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    for level in IslandLevel.allCases {
        preferences.level = level
        #expect(preferences.level == level)
        #expect(Preferences(defaults: defaults).level == level)
    }
    #expect(preferences.systemChanges && preferences.sectionShortcuts && preferences.menuLockMac)
    #expect(!preferences.playerAccess && !preferences.liveTransfers && !preferences.calendarPreview && !preferences.screenshotShelf)
    #expect(!preferences.switcherEnabled)
    preferences.systemChanges = false
    #expect(preferences.level == nil)
    // Choosing nothing changes nothing.
    preferences.level = nil
    #expect(!preferences.systemChanges && preferences.showFiles)
}

@Test func switcherOrdersWindowsFrontToBackAcrossApps() {
    // Two apps with two windows each: the stack says which was used last, not which app.
    let ids: [CGWindowID?] = [11, 12, 21, 22, nil, 31]
    let ranks = [0, 0, 1, 1, 2, 3]
    #expect(SwitcherOrder.positions(windowIDs: ids, appRanks: ranks, stack: [11: 0, 21: 1, 12: 2, 22: 3]) == [0, 2, 1, 3, 4, 5])
    #expect(SwitcherOrder.positions(windowIDs: ids, appRanks: ranks, stack: [:]) == [0, 1, 2, 3, 4, 5])
    #expect(SwitcherSelection.initial(count: 3, firstIsCurrent: true, backwards: false) == 1)
    #expect(SwitcherSelection.initial(count: 3, firstIsCurrent: false, backwards: false) == 0)
    #expect(SwitcherSelection.initial(count: 1, firstIsCurrent: true, backwards: false) == 0)
    #expect(SwitcherSelection.initial(count: 3, firstIsCurrent: true, backwards: true) == 2)
    #expect(SwitcherSelection.initial(count: 0, firstIsCurrent: true, backwards: false) == 0)
}

@Test @MainActor func onlyPeopleWhoAlreadyUsedNowPlayingKeepMusicAndSpotifyAccess() throws {
    let suite = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "mediaEnabled")
    #expect(Preferences(defaults: defaults).playerAccess)
    // A newer install that turns Now Playing off and on again isn't mistaken for one.
    let fresh = "BrimTests.\(UUID().uuidString)"
    let freshDefaults = try #require(UserDefaults(suiteName: fresh))
    defer { freshDefaults.removePersistentDomain(forName: fresh) }
    let preferences = Preferences(defaults: freshDefaults)
    #expect(!preferences.playerAccess)
    preferences.mediaEnabled = false; preferences.mediaEnabled = true
    #expect(!Preferences(defaults: freshDefaults).playerAccess)
}

@Test @MainActor func nowPlayingNeverReachesForMusicOrSpotifyUntilAllowed() async {
    let media = MediaService()
    media.playersReader = { [] }
    media.snapshotReader = { .init(available: true) }
    media.refresh()
    for _ in 0..<200 where media.refreshing { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(media.source == nil && media.message == nil && !media.offersPlayerAccess)
    media.snapshotReader = { .init(available: false) }
    media.refresh()
    for _ in 0..<200 where media.refreshing { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(media.message != nil && media.offersPlayerAccess)
    media.apply(.init(available: true, title: "Song", source: "com.spotify.client", rate: 1))
    #expect(media.offersArtworkAccess)
    media.apply(.init(available: true, title: "Video", source: "com.google.Chrome", rate: 1))
    #expect(!media.offersArtworkAccess)
    media.stop()
}

@Test @MainActor func experimentsLiveInLabsAndIslandSettingsAreSplit() {
    #expect(SettingsPage.sidebar.contains(.labs))
    #expect(!SettingsPage.sidebar.map(\.rawValue).contains("Lock Screen"))
    #expect(Set(IslandSection.allCases.map(\.symbol)).count == IslandSection.allCases.count)
    let controller = NotchController()
    #expect(controller.visibleTabs == [.music, .files, .clipboard, .timer])
    #expect(!controller.showsActivityBubble && controller.bubbleFrame == nil)
}

@Test func activityLinksCarryOnlyWhatTheCallerReports() {
    #expect(BrimCommand(url: URL(string: "brim://activity?id=export&title=Exporting&progress=0.4&symbol=film")!)
            == .activity(id: "export", title: "Exporting", symbol: "film", progress: 0.4))
    #expect(BrimCommand(url: URL(string: "brim://activity?title=Backup&percent=25%25")!) == .activity(id: "Backup", title: "Backup", symbol: nil, progress: 0.25))
    #expect(BrimCommand(url: URL(string: "brim://activity?title=Build")!) == .activity(id: "Build", title: "Build", symbol: nil, progress: nil))
    #expect(BrimCommand(url: URL(string: "brim://activity?id=x&progress=1.5")!) == nil)
    #expect(BrimCommand(url: URL(string: "brim://activity?id=x&symbol=Bad%20Symbol")!) == .activity(id: "x", title: nil, symbol: nil, progress: nil))
    #expect(BrimCommand(url: URL(string: "brim://activity/end?id=export&title=Done")!) == .endActivity(id: "export", title: "Done", finished: true))
    #expect(BrimCommand(url: URL(string: "brim://activity/cancel?id=export")!) == .endActivity(id: "export", title: nil, finished: false))
    #expect(BrimCommand(url: URL(string: "brim://activity")!) == nil)
}

@Test @MainActor func scriptActivitiesFinishOnceAndExpireWhenSilent() {
    let activities = ScriptActivities()
    var finished: [String] = []
    activities.onFinish = { finished.append($0.title) }
    let start = Date(timeIntervalSinceReferenceDate: 0)
    activities.update(id: "a", title: "Export", symbol: nil, progress: 0.5, now: start)
    activities.update(id: "b", title: "Build", symbol: "hammer", progress: nil, now: start)
    #expect(activities.combinedProgress == nil)
    activities.update(id: "b", title: nil, symbol: nil, progress: 0.25, now: start)
    #expect(activities.combinedProgress == 0.375)
    activities.update(id: "a", title: nil, symbol: nil, progress: 1, now: start)
    #expect(finished == ["Export"] && activities.running.map(\.id) == ["b"])
    activities.end(id: "b", finished: false)
    #expect(finished == ["Export"] && activities.running.isEmpty)
    activities.update(id: "c", title: "Sync", symbol: nil, progress: nil, now: start)
    activities.sweep(now: start.addingTimeInterval(ScriptActivities.staleAfter + 1))
    #expect(activities.running.isEmpty && finished == ["Export"])
    for index in 0..<6 { activities.update(id: "\(index)", title: nil, symbol: nil, progress: nil, now: start) }
    #expect(activities.running.count == ScriptActivities.limit)
}

@Test func gesturesFollowTheFingersWhateverTheScrollingSetting() {
    // Natural scrolling (inverted) and classic scrolling report opposite deltas for the same finger movement.
    #expect(IslandGesture.fingers(dx: -10, dy: -5, inverted: true) == (right: -10, up: 5))
    #expect(IslandGesture.fingers(dx: 10, dy: 5, inverted: false) == (right: -10, up: 5))
    #expect(DropZone.at(x: 300, width: 408, airDropAvailable: true) == .airDrop)
    #expect(DropZone.at(x: 100, width: 408, airDropAvailable: true) == .shelf)
    #expect(DropZone.at(x: 300, width: 408, airDropAvailable: false) == .shelf)
}

@Test @MainActor func goingOfflineIsAnnouncedOnlyAfterItSettles() async {
    let moments = SystemMoments(watchesSystem: false)
    var heard: [SystemMoments.Moment] = []
    moments.start { heard.append($0) }
    moments.receive(connected: true)
    moments.receive(connected: false, settle: .milliseconds(20))
    moments.receive(connected: true)
    try? await Task.sleep(for: .milliseconds(60))
    #expect(heard.isEmpty)
    moments.receive(connected: false, settle: .milliseconds(20))
    // Wait for the delayed notice itself; a fixed sleep is flaky while other tests share the main actor.
    for _ in 0..<100 where heard.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
    moments.receive(connected: true)
    #expect(heard == [.offline, .online])
    moments.stop()
}

private final class RedrawCount: @unchecked Sendable { var value = 0 }

@Test @MainActor func aPointerMovingElsewhereDoesNotRedrawTheIsland() {
    let controller = NotchController()
    let redraws = RedrawCount()
    withObservationTracking { _ = controller.hoverSwell } onChange: { redraws.value += 1 }
    // Every mouse move anywhere reports "not on the island"; only a real change may reach SwiftUI.
    controller.hover(false); controller.hover(false); controller.hover(false)
    #expect(redraws.value == 0)
}

@Test func aPointerThrownAtTheTopOfTheScreenIsOnTheIsland() {
    // The island's top is the screen's top edge, where a pointer pushed up against the notch comes to rest.
    let frame = CGRect(x: 660, y: 942, width: 408, height: 175)
    #expect(IslandHitRegion.contains(CGPoint(x: 864, y: 1117), frame: frame, radius: 34, roundedTop: false))
    #expect(!IslandHitRegion.contains(CGPoint(x: 864, y: 1118), frame: frame, radius: 34, roundedTop: false))
    #expect(!IslandHitRegion.contains(CGPoint(x: 1100, y: 1117), frame: frame, radius: 34, roundedTop: false))
}

@Test func calendarSleepsUntilTheNextMomentThatMatters() {
    let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let later = NextEvent(id: "a", title: "Later", start: now.addingTimeInterval(7200), end: now.addingTimeInterval(9000))
    #expect(abs(NextEvent.nextLook(after: later, now: now) - 3600.5) < 0.01)  // the hourly look comes first
    let soon = NextEvent(id: "b", title: "Soon", start: now.addingTimeInterval(1200), end: now.addingTimeInterval(3000))
    #expect(abs(NextEvent.nextLook(after: soon, now: now) - 900.5) < 0.01)    // five minutes before it starts
    let underway = NextEvent(id: "c", title: "Now", start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600))
    #expect(abs(NextEvent.nextLook(after: underway, now: now) - 600.5) < 0.01) // when it ends
    #expect(abs(NextEvent.nextLook(after: nil, now: now) - 3600.5) < 0.01)
}
