import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A notice takes its width from the text. A normal pane takes its height
/// from SwiftUI. The window and the pointer use the same sizing decision.
enum IslandExpansion: Equatable {
    case pane(height: CGFloat? = nil, singleJob: Bool = false)
    case notice(width: CGFloat)
}

/// End points in the island's own coordinates. The panel and artwork share
/// the same animation transaction, including during an interrupted expansion.
struct PlayerGeometry {
    static let cover: CGFloat = 60
    static let compactCover: CGFloat = 22
    static let rowHeight: CGFloat = 60
    static let wingCenter: CGFloat = 27
    static let menuWidth: CGFloat = 44
    let coverOrigin: CGPoint
    let scale: CGFloat
    let barsCenter: CGPoint

    init(layout: IslandLayout, width: CGFloat, expanded: Bool, tabs: Bool) {
        let rowTop = layout.headerHeight + IslandLayout.paneTopGap + (tabs ? IslandLayout.tabHeight + IslandLayout.tabGap : 0)
        let middle = expanded ? rowTop + Self.rowHeight / 2 : layout.headerHeight / 2
        let side = expanded ? Self.cover : Self.compactCover
        scale = side / Self.cover
        coverOrigin = CGPoint(x: expanded ? IslandLayout.paneInset : Self.wingCenter - side / 2, y: middle - side / 2)
        barsCenter = CGPoint(x: width - (expanded ? IslandLayout.paneInset + Self.menuWidth / 2 : Self.wingCenter), y: middle)
    }
}

/// Camera clearance is measured separately from the visible activity on either side.
struct IslandLayout {
    var cutoutWidth: CGFloat
    var menuBarHeight: CGFloat
    var hasHardwareNotch: Bool
    var compactSize: CGSize {
        hasHardwareNotch
            ? CGSize(width: cutoutWidth + 104, height: menuBarHeight)
            : CGSize(width: 196, height: 38)
    }
    func surfaceSize(for presentation: IslandPresentation, reveal: Double = 1, expansion: IslandExpansion = .pane()) -> CGSize {
        let camera = CGSize(width: cutoutWidth, height: menuBarHeight)
        let target = presentation == .expanded ? size(for: expansion) : (presentation == .hidden && hasHardwareNotch ? camera : compactSize)
        guard hasHardwareNotch else { return target }
        let progress = min(1, max(0, reveal.isFinite ? reveal : 1))
        return CGSize(width: camera.width + (target.width - camera.width) * progress,
                      height: camera.height + (target.height - camera.height) * progress)
    }
    static let paneMaxHeight: CGFloat = 176
    static let paneInset: CGFloat = 22
    var expandedSize: CGSize {
        CGSize(width: max(408, compactSize.width),
               height: headerHeight + Self.paneTopGap + Self.paneMaxHeight + Self.paneBottomGap)
    }
    /// As tall as its contents, as on iPhone, up to the full island. The panel behind it never resizes.
    func fittedSize(_ paneHeight: CGFloat?, singleJob: Bool = false) -> CGSize {
        let width = singleJob ? max(344, compactSize.width) : expandedSize.width
        let paneHeight = paneHeight ?? Self.paneMaxHeight
        let fitted = headerHeight + Self.paneTopGap + paneHeight.rounded(.up) + Self.paneBottomGap
        return CGSize(width: width, height: min(expandedSize.height, fitted))
    }
    /// Room around the open island for a spring's overshoot, which the panel's edge would otherwise cut off flat.
    static let overshootRoom: CGFloat = 24
    func panelFrame(on screen: CGRect) -> CGRect {
        let open = frame(on: screen, expanded: true)
        let halfWidth = max(open.width / 2, compactSize.width / 2 + bubbleOffset) + Self.overshootRoom
        return CGRect(x: screen.midX - halfWidth, y: open.minY - Self.overshootRoom,
                      width: halfWidth * 2, height: open.height + Self.overshootRoom)
    }
    static let tabHeight: CGFloat = 24
    static let tabGap: CGFloat = 8
    static let paneHeaderHeight: CGFloat = 24
    static let transferRowHeight: CGFloat = 52
    static let transferGap: CGFloat = 6

    static func transferListHeight(tabs: Bool, history: Bool) -> CGFloat {
        paneMaxHeight - (tabs ? tabHeight + tabGap : 0) - (history ? paneHeaderHeight + transferGap : 0)
    }
    func tabStrip(in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + Self.paneInset, y: frame.maxY - headerHeight - Self.paneTopGap - Self.tabHeight,
               width: frame.width - 2 * Self.paneInset, height: Self.tabHeight)
    }
    static let paneTopGap: CGFloat = 4
    static let paneBottomGap: CGFloat = 22
    /// A line of news only needs a line's worth of island, as on iPhone.
    func size(for expansion: IslandExpansion) -> CGSize {
        switch expansion {
        case .pane(let height, let singleJob): return fittedSize(height, singleJob: singleJob)
        case .notice(let width):
            return CGSize(width: min(expandedSize.width, max(240, compactSize.width, width.rounded(.up))),
                          height: headerHeight + Self.noticeContentHeight + 18)
        }
    }
    static let noticeContentHeight: CGFloat = 44
    static let bubbleGap: CGFloat = 6
    var bubbleOffset: CGFloat { compactSize.height + Self.bubbleGap }
    func bubbleFrame(on screen: CGRect) -> CGRect {
        let compact = frame(on: screen, expanded: false)
        return CGRect(x: compact.maxX + Self.bubbleGap, y: compact.minY, width: compact.height, height: compact.height)
    }
    var headerHeight: CGFloat { hasHardwareNotch ? menuBarHeight : 38 }
    func idleHoverFrame(on screen: CGRect) -> CGRect {
        // Exactly the camera housing: browser tabs and menus sit right beside and below it. Without a notch, the
        // middle of the menu bar, never the window content underneath it.
        let width = hasHardwareNotch ? cutoutWidth : compactSize.width
        let height = hasHardwareNotch ? menuBarHeight : min(menuBarHeight, Self.plainMenuBarHeight)
        return CGRect(x: screen.midX - width / 2, y: screen.maxY - height, width: width, height: height)
    }
    /// The menu bar on a display without a notch.
    static let plainMenuBarHeight: CGFloat = 24
    var topGap: CGFloat { hasHardwareNotch ? 0 : 8 }
    func frame(on screen: CGRect, expanded: Bool, expansion: IslandExpansion = .pane()) -> CGRect {
        let size = expanded ? self.size(for: expansion) : compactSize
        return CGRect(x: screen.midX - size.width / 2, y: screen.maxY - topGap - size.height, width: size.width, height: size.height)
    }
}

enum IslandHitRegion {
    static func containsBubble(_ point: CGPoint, frame: CGRect) -> Bool {
        contains(point, frame: frame, radius: frame.height / 2, roundedTop: true)
    }
    static func contains(_ point: CGPoint, frame: CGRect, radius: CGFloat, roundedTop: Bool) -> Bool {
        // A pointer thrown at the top of the screen sits on its very edge, which a rectangle doesn't count as inside.
        let point = CGPoint(x: point.x, y: point.y == frame.maxY ? frame.maxY - 0.5 : point.y)
        guard frame.contains(point) else { return false }
        let r = min(radius, min(frame.width, frame.height) / 2)
        let lower = point.y < frame.minY + r
        let upper = roundedTop && point.y > frame.maxY - r
        guard lower || upper else { return true }
        let centerY = lower ? frame.minY + r : frame.maxY - r
        let centerX: CGFloat
        if point.x < frame.minX + r { centerX = frame.minX + r }
        else if point.x > frame.maxX - r { centerX = frame.maxX - r }
        else { return true }
        return pow(point.x - centerX, 2) + pow(point.y - centerY, 2) <= r * r
    }
}

/// Where a dragged file lands: the shelf (left half) or AirDrop (right half).
enum DropZone: Equatable {
    case shelf, airDrop
    static func at(x: CGFloat, width: CGFloat, airDropAvailable: Bool) -> Self {
        airDropAvailable && x > width / 2 ? .airDrop : .shelf
    }
}

/// One geometry decision per pointer event, shared by hit testing and sensor placement.
/// The sensor spans the gap to a bubble, but clicks in the gap still pass through.
struct IslandPointerRegion {
    let frame: CGRect
    let bubble: CGRect?
    let radius: CGFloat
    let roundedTop: Bool
    var sensorFrame: CGRect { bubble.map(frame.union) ?? frame }

    init(layout: IslandLayout, screen: CGRect, presentation: IslandPresentation,
         expansion: IslandExpansion = .pane(), hasBubble: Bool = false) {
        let expanded = presentation == .expanded
        frame = presentation == .hidden ? layout.idleHoverFrame(on: screen)
            : layout.frame(on: screen, expanded: expanded, expansion: expansion)
        bubble = presentation == .compact && hasBubble ? layout.bubbleFrame(on: screen) : nil
        radius = presentation == .hidden ? 0 : (expanded ? 34 : frame.height / 2)
        roundedTop = presentation != .hidden && !layout.hasHardwareNotch
    }

    func contains(_ point: CGPoint) -> Bool {
        if let bubble, IslandHitRegion.containsBubble(point, frame: bubble) { return true }
        return IslandHitRegion.contains(point, frame: frame, radius: radius, roundedTop: roundedTop)
    }
}
