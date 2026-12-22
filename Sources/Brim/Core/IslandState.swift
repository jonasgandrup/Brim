import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Tells a pointer resting on the island from one passing through or brushing its edge on the way to a tab.
/// The rest timer restarts whenever the pointer really moves, and once the island has opened and closed
/// it takes leaving and coming back to open it again.
struct HoverIntent {
    static let dwell = Duration.milliseconds(300)
    static let stillRadius: CGFloat = 10
    private var anchor: CGPoint?
    private var spent = false
    private var anchorTime: TimeInterval?
    private(set) var delay = Self.dwell
    private(set) var fastApproach = false
    /// True when the rest timer should start over from this point.
    mutating func moved(to point: CGPoint, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard !spent else { return false }
        if let anchor, let anchorTime {
            let distance = hypot(point.x - anchor.x, point.y - anchor.y)
            guard distance > Self.stillRadius else { return false }
            let elapsed = now - anchorTime
            fastApproach = elapsed > 0 && distance / elapsed > 900
        } else { fastApproach = false }
        // Give fast passes across the menu bar more time to leave.
        delay = fastApproach ? .milliseconds(390) : Self.dwell
        anchorTime = now
        anchor = point
        return true
    }
    mutating func spend() { anchor = nil; spent = true }
    mutating func left() { anchor = nil; spent = false }
}

/// Blocking reasons can overlap. Derive a single policy from them so releasing
/// one (for example unlocking) cannot override another (a presentation).
enum IslandAvailability {
    case ready, locked, hiddenByUser, desktopMoving

    init(locked: Bool, hiddenByUser: Bool, transitioning: Bool) {
        if locked { self = .locked }
        else if hiddenByUser { self = .hiddenByUser }
        else if transitioning { self = .desktopMoving }
        else { self = .ready }
    }

    var hideImmediately: Bool { self == .locked || self == .hiddenByUser }
}

enum IslandPresentation: Equatable {
    case hidden, compact, expanded
    static func resolve(expanded: Bool, activities: @autoclosure () -> CompactActivities, hasFeedback: Bool, dismissed: Bool) -> Self {
        if expanded { return .expanded }
        if hasFeedback { return .compact }
        let primary = activities().primary
        if primary == .drag { return .compact }
        return !dismissed && primary != nil ? .compact : .hidden
    }
}

/// A pause can briefly keep the current player visible. Losing its source or disabling media can't.
struct MediaVisibilityInput: Equatable {
    let enabled: Bool
    let playing: Bool
    let hasSource: Bool
    let stepsAside: Bool
    var eligible: Bool { enabled && hasSource && !stepsAside }
}

/// Why the island is tucked into the camera: the desktop is sliding or zooming under it (a system gesture,
/// Mission Control), or Brim's switcher is up. Scrolling and swiping inside apps never count.
enum IslandAwayReason: Hashable {
    case desktopMoving, switcher
}

/// Where the island is in tucking into the camera and growing back out. One value instead of separate flags,
/// so "tucked" and "preparing" can never both be true.
enum DesktopTransitionPhase: Equatable {
    /// Normal operation.
    case settled
    /// Retracting into the camera, then out of sight; the window leaves once the island is in.
    case tucked
    /// Still tucked; SwiftUI lays out the compact island before it grows back out.
    case preparing
    /// Visible again at camera size; the grow-out spring runs once surface animations resume.
    case revealing
}

enum ActivityIdentity: Hashable {
    case media(String), timer, stopwatch, alarm, job(UUID), sleep, files, clipboard
}

/// A swipe hides what's on the island, as on iPhone, until something it wasn't showing arrives. What was hidden
/// may come and go without bringing the island back; once nothing is left, the next thing to start shows as usual.
struct ActivityDismissal: Equatable {
    private var hidden: Set<ActivityIdentity>?
    var active: Bool { hidden != nil }
    mutating func dismiss(_ current: Set<ActivityIdentity>) { hidden = current }
    mutating func update(_ current: Set<ActivityIdentity>) {
        guard let hidden else { return }
        if current.isEmpty || !current.isSubset(of: hidden) { self.hidden = nil }
    }
    mutating func reset() { hidden = nil }
}

/// Like a tap on iPhone, a click goes to the app that's playing, and hovering is the long press that opens the island.
/// With hover turned off, a click is the only way in, so it keeps opening the island.
enum IslandClick {
    static func opensApp(tab: IslandTab, hoverOpensIsland: Bool, hasPlayer: Bool) -> Bool {
        tab == .music && hoverOpensIsland && hasPlayer
    }
}

enum IslandGesture {
    /// Natural scrolling flips the deltas; this undoes that so "up" and "left" mean the fingers.
    static func fingers(dx: CGFloat, dy: CGFloat, inverted: Bool) -> (right: CGFloat, up: CGFloat) {
        inverted ? (dx, -dy) : (-dx, dy)
    }
    /// Leave diagonal page scrolling alone, including trackpad jitter.
    static func sideways(right: CGFloat, up: CGFloat) -> Bool { abs(right) >= 1.5 * abs(up) }
    /// How far a sideways swipe travels before it counts, in either direction.
    static let hideTravel: CGFloat = 50
}

/// One command per two-finger gesture. Keep the initial target for the entire
/// gesture so a notice disappearing mid-swipe cannot switch tabs underneath it.
struct IslandSwipe {
    enum Target: Equatable { case compact, notice, tabs }
    enum Action: Equatable { case dismissActivities, dismissNotice, previous, next }
    private var target: Target?
    private var travel: CGFloat = 0

    mutating func begin(over target: Target?) {
        self.target = target
        travel = 0
    }

    mutating func move(right: CGFloat, up: CGFloat, over current: Target?) -> Action? {
        guard let target, current == target, IslandGesture.sideways(right: right, up: up) else {
            begin(over: nil)
            return nil
        }
        travel += right
        guard abs(travel) >= IslandGesture.hideTravel else { return nil }
        self.target = nil
        switch target {
        case .compact: return .dismissActivities
        case .notice: return .dismissNotice
        case .tabs: return travel < 0 ? .next : .previous
        }
    }

    static func adjacent(to selection: IslandTab, in tabs: [IslandTab], forward: Bool) -> IslandTab? {
        guard !tabs.isEmpty else { return nil }
        let index = tabs.firstIndex(of: selection) ?? 0
        return tabs[(index + (forward ? 1 : tabs.count - 1)) % tabs.count]
    }
}
