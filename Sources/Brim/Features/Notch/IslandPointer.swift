import AppKit

/// Passive tracking at the edge, with a global movement monitor only while the
/// pointer is interacting with the island. Read menu item spans once per visit.
@MainActor @Observable final class IslandPointer {
    @ObservationIgnored private var sensor: PointerSensor?
    @ObservationIgnored private(set) var edge: PointerEdge?
    private(set) var wingsAside = false
    /// Read as the pointer arrives over a wing and kept until it leaves, so moving around there asks nothing further.
    @ObservationIgnored private var coveredByWings: [ClosedRange<CGFloat>]?
    @ObservationIgnored private var moved: @MainActor (CGPoint?) -> Void = { _ in }

    func start(onMove: @escaping @MainActor (CGPoint?) -> Void) {
        moved = onMove
        sensor = PointerSensor { point in onMove(point) }
        edge = PointerEdge { point in onMove(point) }
    }

    func reset() {
        wingsAside = false
        coveredByWings = nil
        sensor?.place(nil, below: nil)
    }

    func stop() {
        reset()
        sensor?.remove()
        sensor = nil
        edge = nil
        moved = { _ in }
    }

    func globalMove() { moved(nil) }

    func track(_ frame: CGRect?, below panel: NSPanel) {
        sensor?.place(frame, below: panel)
    }

    func updateClearance(at point: CGPoint, layout: IslandLayout, displayFrame: CGRect?, eligible: Bool,
                         hasBubble: Bool, readItems: (CGRect) -> [ClosedRange<CGFloat>]) {
        guard layout.hasHardwareNotch, let displayFrame, eligible else {
            if wingsAside { wingsAside = false }
            coveredByWings = nil
            return
        }
        let frame = layout.frame(on: displayFrame, expanded: false)
        var wings = MenuBarClearance.wings(of: frame, cutoutWidth: layout.cutoutWidth)
        // The circle can cover a status item too. Its footprint must stay known even while aside.
        if hasBubble {
            let bubble = layout.bubbleFrame(on: displayFrame)
            wings.append(bubble.minX...bubble.maxX)
        }
        // The very top of the screen counts: that's where a pointer thrown at the menu bar lands.
        guard point.y >= frame.minY, point.y <= frame.maxY, wings.contains(where: { $0.contains(point.x) }) else {
            if wingsAside { wingsAside = false }
            coveredByWings = nil
            return
        }
        let covered = coveredByWings ?? readItems(displayFrame)
        coveredByWings = covered
        let aside = MenuBarClearance.stepsAside(aside: wingsAside, x: point.x, wings: wings, covered: covered)
        if aside != wingsAside { wingsAside = aside }
    }
}
