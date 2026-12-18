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
        let frame = layout.frame(on: screen, expanded: true, paneHeight: 84, singleJob: true)
        #expect(frame.size == layout.surfaceSize(for: .expanded, paneHeight: 84, singleJob: true))
        #expect(frame.width == 344 && frame.midX == screen.midX)
        #expect(layout.panelFrame(on: screen).contains(frame))
        let strip = layout.tabStrip(in: frame)
        #expect(frame.contains(strip))
        #expect(!strip.contains(CGPoint(x: frame.midX, y: frame.minY + 10)))
    }
    let wide = IslandLayout(cutoutWidth: 275, menuBarHeight: 36, hasHardwareNotch: true)
    #expect(wide.fittedSize(84, singleJob: true).width >= wide.compactSize.width)
}
