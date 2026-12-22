import Foundation
import Testing
@testable import Brim

@Test func idleIslandDoesNotShowPlaceholderActivity() {
    for input in [
        MediaVisibilityInput(enabled: false, playing: true, hasSource: true, stepsAside: false),
        MediaVisibilityInput(enabled: true, playing: false, hasSource: true, stepsAside: false),
        MediaVisibilityInput(enabled: true, playing: true, hasSource: false, stepsAside: false),
        MediaVisibilityInput(enabled: true, playing: true, hasSource: true, stepsAside: true)
    ] {
        let activities = CompactActivities(media: input.eligible && input.playing)
        #expect(IslandPresentation.resolve(expanded: false, activities: activities, hasFeedback: false, dismissed: false) == .hidden)
    }
}

@Test func islandAppearsOnlyForAnActivityFeedbackOrAnExplicitOpen() {
    func presentation(_ activities: CompactActivities, expanded: Bool = false,
                      feedback: Bool = false, dismissed: Bool = false) -> IslandPresentation {
        .resolve(expanded: expanded, activities: activities, hasFeedback: feedback, dismissed: dismissed)
    }
    let idle = CompactActivities(media: false)
    let playing = CompactActivities(media: true)
    #expect(presentation(idle) == .hidden)
    #expect(presentation(playing) == .compact)
    #expect(presentation(playing, dismissed: true) == .hidden)
    #expect(presentation(idle, feedback: true) == .compact)
    #expect(presentation(playing, feedback: true, dismissed: true) == .compact)
    #expect(presentation(idle, expanded: true) == .expanded)
    #expect(presentation(playing, expanded: true, dismissed: true) == .expanded)
    let drag = CompactActivities(media: true, countdown: true, dragging: true)
    #expect(presentation(drag, dismissed: true) == .compact)
    #expect(drag.primary?.tab == .files && drag.bubble == nil)
}

@Test func aTransferCanShareTheIslandWithMusicOrATimer() {
    let music = CompactActivities(media: true, transfers: true)
    #expect(music.primary == .media && music.bubble?.tab == .transfers)
    let timer = CompactActivities(media: false, countdown: true, transfers: true)
    #expect(timer.primary == .countdown && timer.bubble?.tab == .transfers)
    let all = CompactActivities(media: true, countdown: true, transfers: true)
    #expect(all.primary?.tab == .music && all.bubble?.tab == .timer)
    let transfer = CompactActivities(media: false, transfers: true)
    #expect(transfer.primary == .transfers && transfer.bubble == nil)
}

@Test func clocksAndRetainedItemsKeepTheirOwnControls() {
    let alarm = CompactActivities(media: true, countdown: true, stopwatch: true, alarm: true)
    #expect(alarm.primary == .alarm && alarm.bubble == nil)
    #expect(CompactActivities(media: true, stopwatch: true).primary == .stopwatch)
    #expect(CompactActivities(media: false, sleep: true).primary == .sleep)
    let pins = CompactActivities(media: true, files: true, clipboard: true, selection: .clipboard)
    #expect(pins.primary == .clipboard && pins.bubble == nil)
    #expect(CompactActivities(media: true, files: true).primary == .media)
    #expect(CompactActivities(media: false, files: true).primary == .files)
}

@Test func bubbleFitsThePanelAndOnlyItsCircleTakesInput() {
    let screen = CGRect(x: -1512, y: 200, width: 1512, height: 982)
    for layout in [IslandLayout(cutoutWidth: 185, menuBarHeight: 32, hasHardwareNotch: true),
                   IslandLayout(cutoutWidth: 304, menuBarHeight: 44, hasHardwareNotch: true),
                   IslandLayout(cutoutWidth: 190, menuBarHeight: 28, hasHardwareNotch: false)] {
        let bubble = layout.bubbleFrame(on: screen)
        let compact = layout.frame(on: screen, expanded: false)
        #expect(bubble.minX == compact.maxX + IslandLayout.bubbleGap)
        #expect(bubble.maxY == compact.maxY)
        #expect(layout.panelFrame(on: screen).contains(bubble))
        #expect(IslandHitRegion.containsBubble(CGPoint(x: bubble.midX, y: bubble.midY), frame: bubble))
        #expect(IslandHitRegion.containsBubble(CGPoint(x: bubble.midX, y: bubble.maxY), frame: bubble))
        #expect(!IslandHitRegion.containsBubble(CGPoint(x: bubble.minX + 1, y: bubble.maxY - 1), frame: bubble))
    }
}

@Test func swipesActOnceAndStayOnTheirOriginalTarget() {
    var swipe = IslandSwipe()
    swipe.begin(over: .tabs)
    #expect(swipe.move(right: -30, up: 2, over: .tabs) == nil)
    #expect(swipe.move(right: -20, up: 0, over: .tabs) == .next)
    #expect(swipe.move(right: -80, up: 0, over: .tabs) == nil)
    swipe.begin(over: .tabs)
    #expect(swipe.move(right: 60, up: 0, over: .tabs) == .previous)
    swipe.begin(over: .notice)
    #expect(swipe.move(right: 70, up: 0, over: .tabs) == nil)
    swipe.begin(over: .notice)
    #expect(swipe.move(right: 70, up: 0, over: .notice) == .dismissNotice)
    swipe.begin(over: .compact)
    #expect(swipe.move(right: -60, up: 0, over: .compact) == .dismissActivities)
}

@Test func verticalScrollingCannotTurnIntoATabSwipe() {
    var swipe = IslandSwipe()
    swipe.begin(over: .tabs)
    #expect(swipe.move(right: 3, up: 25, over: .tabs) == nil)
    #expect(swipe.move(right: 60, up: 1, over: .tabs) == nil)
    #expect(IslandSwipe.adjacent(to: .timer, in: [.music, .timer], forward: true) == .music)
    #expect(IslandSwipe.adjacent(to: .music, in: [.music, .timer], forward: false) == .timer)
    #expect(IslandSwipe.adjacent(to: .music, in: [], forward: true) == nil)
}

@Test func aSingleJobFitsTheDisplayAndOnlyTheTabStripNavigates() {
    let screen = CGRect(x: -1600, y: 120, width: 1600, height: 900)
    for notched in [true, false] {
        let layout = IslandLayout(cutoutWidth: 190, menuBarHeight: 32, hasHardwareNotch: notched)
        let frame = layout.frame(on: screen, expanded: true, expansion: .pane(height: 84, singleJob: true))
        #expect(frame.size == layout.surfaceSize(for: .expanded, expansion: .pane(height: 84, singleJob: true)))
        #expect(frame.width == 344 && frame.midX == screen.midX)
        #expect(layout.panelFrame(on: screen).contains(frame))
        let strip = layout.tabStrip(in: frame)
        #expect(frame.contains(strip))
        #expect(!strip.contains(CGPoint(x: frame.midX, y: frame.minY + 10)))
    }
    let wide = IslandLayout(cutoutWidth: 275, menuBarHeight: 36, hasHardwareNotch: true)
    #expect(wide.fittedSize(84, singleJob: true).width >= wide.compactSize.width)
}

@Test func quickMenuBarCrossingsGetMoreTimeToLeave() {
    var hover = HoverIntent()
    _ = hover.moved(to: .zero, at: 1)
    _ = hover.moved(to: CGPoint(x: 80, y: 1), at: 1.03)
    #expect(hover.fastApproach && hover.delay > HoverIntent.dwell)
    _ = hover.moved(to: CGPoint(x: 100, y: 1), at: 1.3)
    #expect(!hover.fastApproach && hover.delay == HoverIntent.dwell)
    hover.spend()
    let ignored = hover.moved(to: .zero, at: 1.4)
    #expect(!ignored)
}

@Test func hidingAndLockingTakePriorityOverDesktopTransitions() {
    #expect(IslandAvailability(locked: true, hiddenByUser: true, transitioning: true) == .locked)
    #expect(IslandAvailability(locked: false, hiddenByUser: true, transitioning: true) == .hiddenByUser)
    #expect(IslandAvailability(locked: false, hiddenByUser: false, transitioning: true) == .desktopMoving)
    #expect(IslandAvailability(locked: false, hiddenByUser: false, transitioning: false) == .ready)
}

@Test func noticeWidthIsBoundedAndMatchesPointerGeometry() {
    let screen = CGRect(x: 0, y: 0, width: 1400, height: 900)
    for notched in [true, false] {
        let layout = IslandLayout(cutoutWidth: 190, menuBarHeight: 32, hasHardwareNotch: notched)
        for width: CGFloat in [15, 320, 379.2, 900] {
            let mode = IslandExpansion.notice(width: width)
            let size = layout.surfaceSize(for: .expanded, expansion: mode)
            #expect(size == layout.frame(on: screen, expanded: true, expansion: mode).size)
            #expect(size.width >= layout.compactSize.width && size.width <= layout.expandedSize.width)
            #expect(size.width == min(408, max(240, layout.compactSize.width, width.rounded(.up))))
        }
    }
}

@Test func pointerFollowsTheIslandWithoutTakingClicksInTheGap() {
    let screen = CGRect(x: -1512, y: 120, width: 1512, height: 982)
    for notched in [true, false] {
        let layout = IslandLayout(cutoutWidth: 185, menuBarHeight: 32, hasHardwareNotch: notched)
        let idle = IslandPointerRegion(layout: layout, screen: screen, presentation: .hidden)
        #expect(idle.sensorFrame == layout.idleHoverFrame(on: screen))
        #expect(idle.contains(CGPoint(x: screen.midX, y: screen.maxY)))
        let compact = IslandPointerRegion(layout: layout, screen: screen, presentation: .compact, hasBubble: true)
        let bubble = layout.bubbleFrame(on: screen)
        let gap = CGPoint(x: bubble.minX - 2, y: bubble.midY)
        #expect(compact.sensorFrame.contains(gap))
        #expect(!compact.contains(gap))
        #expect(compact.contains(CGPoint(x: bubble.midX, y: bubble.midY)))
        let pane = IslandExpansion.notice(width: 350)
        let open = IslandPointerRegion(layout: layout, screen: screen, presentation: .expanded, expansion: pane, hasBubble: true)
        #expect(open.bubble == nil)
        #expect(open.sensorFrame == layout.frame(on: screen, expanded: true, expansion: pane))
        #expect(!open.contains(CGPoint(x: open.frame.minX + 1, y: open.frame.minY + 1)))
    }
}

@Test func openAndFeedbackPresentationsSkipActivityReads() {
    var reads = 0
    func sample() -> CompactActivities { reads += 1; return CompactActivities(media: true) }
    let open = IslandPresentation.resolve(expanded: true, activities: sample(), hasFeedback: false, dismissed: false)
    let notice = IslandPresentation.resolve(expanded: false, activities: sample(), hasFeedback: true, dismissed: false)
    #expect(open == .expanded && notice == .compact)
    #expect(reads == 0)
    let compact = IslandPresentation.resolve(expanded: false, activities: sample(), hasFeedback: false, dismissed: false)
    #expect(compact == .compact && reads == 1)
}

@Test func diagonalScrollingDoesNotDismissCompactActivities() {
    var swipe = IslandSwipe()
    swipe.begin(over: .compact)
    #expect(swipe.move(right: -60, up: 48, over: .compact) == nil)
    #expect(swipe.move(right: -80, up: 0, over: .compact) == nil)
    swipe.begin(over: .compact)
    #expect(swipe.move(right: 55, up: -10, over: .compact) == .dismissActivities)
}
