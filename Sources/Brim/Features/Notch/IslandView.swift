import SwiftUI

struct IslandView: View {
    /// Resolve generic SwiftUI type metadata once on a worker. No view
    /// instances, AppKit calls or live pane subscriptions are needed.
    private static let preparation = Task.detached(priority: .utility) {
        // Resolve just the two localized patterns off the UI thread. The
        // overview still reads the current time and locale when displayed.
        let now = Date()
        _ = now.formatted(.dateTime.hour().minute())
        _ = now.formatted(.dateTime.weekday(.wide).month(.wide).day())
        return [IslandView.Body.self, CompactIsland.Body.self, IslandPane.Body.self,
         IslandSections.Body.self, IslandTabBar.Body.self, IslandPaneContent.Body.self,
         IslandOverview.Body.self, NowPlayingPane.Body.self] as [Any.Type]
    }
    static func prepareTypes() { _ = preparation }

    let controller: NotchController
    let preferences: Preferences
    let status: SystemStatus
    let media: MediaService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var layout: IslandLayout { controller.layout }
    private func surface(for mode: IslandPresentation, layout: IslandLayout) -> UnevenRoundedRectangle {
        let radius: CGFloat = mode == .hidden ? 9 : (mode == .expanded ? 34 : layout.compactSize.height / 2)
        return UnevenRoundedRectangle(
            topLeadingRadius: layout.hasHardwareNotch ? 0 : radius,
            bottomLeadingRadius: radius,
            bottomTrailingRadius: radius,
            topTrailingRadius: layout.hasHardwareNotch ? 0 : radius,
            style: .continuous)
    }
    private var expandedShowsArtwork: Bool {
        controller.expanded && controller.feedback == nil && controller.displayedTab == .music &&
            !(controller.dropTargeted && controller.dropIsFiles && controller.airDropAvailable) &&
            preferences.mediaEnabled && media.source != nil
    }
    /// Retracting into the camera stays exact: a bounce there would show the hardware cutout.
    private func surfaceAnimation(for mode: IslandPresentation) -> Animation {
        switch mode {
        case .expanded: controller.quickOpen ? .spring(duration: 0.34, bounce: 0.12) : IslandStyle.open
        case .compact: IslandStyle.settle
        case .hidden: .smooth(duration: 0.22)
        }
    }
    var body: some View {
        // The clip gives the solid background its shape. Use that same
        // geometry for hit testing without drawing a second animated path.
        let layout = controller.layout
        let activities = controller.compactActivities
        let mode = controller.resolvePresentation(activities)
        let surface = self.surface(for: mode, layout: layout)
        let expansion = controller.expansion
        let base = layout.surfaceSize(for: mode, reveal: controller.surfaceReveal, expansion: expansion)
        let swell = mode == .compact && controller.pointerInside && !reduceMotion
        let parted = mode == .compact && controller.hud == nil && activities.bubble != nil
        let size = CGSize(width: base.width + (swell ? 8 : 0), height: base.height + (swell ? 2 : 0))
        // Keep the detached circle stationary as the main surface swells under the pointer.
        let offset = layout.bubbleOffset - (swell ? 4 : 0)
        CompactIsland(controller: controller, media: media, primary: activities.primary)
            .opacity(mode == .hidden ? 0 : controller.surfaceReveal)
            .frame(width: size.width, height: layout.headerHeight)
            .frame(width: size.width, height: size.height, alignment: .top)
            .overlay(alignment: .top) {
                // Keep the reveal modifier alive while the pane is absent so
                // the first insertion follows the same spring as a reopen.
                ZStack(alignment: .top) {
                    // A retained overview survives pane teardown. Avoid
                    // invalidating the entire surface when only its probe stops.
                    let content = controller.preparingOverview || controller.paneMounted
                    if content || controller.feedback != nil || controller.dropTargeted {
                        IslandPane(controller: controller, preferences: preferences, status: status, media: media,
                                   width: layout.size(for: expansion).width, notice: controller.showsNotice, showsContent: content)
                            .transition(.identity)
                    }
                }
                .modifier(IslandReveal(progress: controller.expanded ? 1 : 0, start: 0.58))
                .offset(y: controller.expanded || reduceMotion ? 0 : -5)
                .allowsHitTesting(controller.expanded)
                .accessibilityHidden(!controller.expanded)
            }
            .overlay(alignment: .topLeading) { playerArtwork(width: size.width, compact: mode == .compact && controller.hud == nil && activities.primary == .media) }
        .background { IslandGlass() }
        .clipShape(surface)
        // The island's own shape takes clicks; set before the activity bubble, which sits outside it and has its own.
        .contentShape(surface)
        .background(alignment: .topTrailing) {
            // Behind the island, so what shows is the droplet pulling away and never anything over the activity.
            ActivitySplit(progress: parted ? 1 : 0, side: layout.compactSize.height, gap: IslandLayout.bubbleGap)
                .offset(x: offset)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            if activities.bubble != nil {
                ActivityBubble(controller: controller)
                    .scaleEffect(parted ? 1 : 0.6)
                    .opacity(parted ? 1 : 0)
                    .offset(x: parted ? offset : 0)
                    .allowsHitTesting(parted)
                    .accessibilityHidden(!parted)
                    .transition(.offset(x: -offset).combined(with: .scale(scale: 0.6)).combined(with: .opacity))
            }
        }
        .opacity(layout.hasHardwareNotch ? 1 : controller.surfaceReveal)
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .opacity(!layout.hasHardwareNotch && mode == .hidden ? 0 : 1)
        .animation(reduceMotion || controller.surfaceAnimationsSuppressed ? nil : surfaceAnimation(for: mode), value: mode)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28, extraBounce: 0.04), value: controller.feedback?.noticeWidth)
        .animation(reduceMotion || !controller.expanded ? nil : IslandStyle.resize, value: controller.paneHeight)
        .animation(reduceMotion || !controller.expanded ? nil : IslandStyle.resize, value: controller.singleJob)
        .animation(reduceMotion ? nil : IslandStyle.quick, value: controller.hud)
        .animation(reduceMotion ? nil : IslandStyle.quick, value: swell)
        .animation(reduceMotion ? nil : IslandStyle.part, value: parted)
        .transaction { transaction in
            if reduceMotion || controller.surfaceAnimationsSuppressed { transaction.disablesAnimations = true; transaction.animation = nil }
        }
        .onDrop(of: [.fileURL, .url, .plainText, .image], delegate: ShelfDropDelegate(controller: controller, width: size.width))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(mode == .hidden)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Brim island")
        .accessibilityAction(named: controller.expanded ? "Collapse" : "Expand") { controller.setExpanded(!controller.expanded) }
    }

    @ViewBuilder private func playerArtwork(width: CGFloat, compact: Bool) -> some View {
        let open = expandedShowsArtwork
        if open || compact {
            let geometry = PlayerGeometry(layout: layout, width: width, expanded: open, tabs: controller.visibleTabs.count > 1)
            let opacity = open ? controller.paneOpacity : controller.surfaceReveal
            ZStack(alignment: .topLeading) {
                ArtworkTile(image: media.displayArtwork, appIcon: media.coverOnItsWay ? nil : media.sourceIcon)
                    .scaleEffect(geometry.scale, anchor: .topLeading)
                    .offset(x: geometry.coverOrigin.x, y: geometry.coverOrigin.y)
                if open || media.playing || media.sleepTimer.schedule == nil {
                    PlaybackActivity(playing: media.playing, tint: media.artworkTint)
                        .offset(x: geometry.barsCenter.x - 10.5, y: geometry.barsCenter.y - 8)
                }
            }
            .opacity(opacity).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct IslandPane: View {
    let controller: NotchController
    let preferences: Preferences
    let status: SystemStatus
    let media: MediaService

    // Height and reveal progress change during a transition. Neither changes
    // the content's width or requires rebuilding the entire measured pane.
    let width: CGFloat
    let notice: Bool
    let showsContent: Bool

    var body: some View {
        expandedPane
            .fixedSize(horizontal: false, vertical: !notice && controller.paneFitsContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if !controller.showsNotice { controller.receivePaneHeight(height) }
            }
            .frame(width: width - 2 * IslandLayout.paneInset,
                   height: notice ? IslandLayout.noticeContentHeight : IslandLayout.paneMaxHeight, alignment: .top)
            .padding(.top, controller.layout.headerHeight + IslandLayout.paneTopGap)
    }

    private var expandedPane: some View {
        VStack(spacing: IslandLayout.tabGap) {
            if showsContent && controller.feedback == nil {
                RevealingSections(controller: controller, preferences: preferences)
            }
            if let feedback = controller.feedback { feedbackContent(feedback) }
            else if controller.dropTargeted && controller.dropIsFiles && controller.airDropAvailable {
                DropZonesView(zone: controller.dropZone).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if showsContent {
                IslandPaneContent(controller: controller, preferences: preferences, status: status, media: media)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .opacity(controller.paneOpacity)
                    .allowsHitTesting(controller.displayedTab == controller.selectedTab)
            }
        }
    }
    @ViewBuilder private func feedbackContent(_ feedback: IslandFeedback) -> some View {
        switch feedback.content {
        case .accessory(let device):
            AccessoryFeedbackView(device: device)
        case .screenshot(let image, let url):
            VStack(spacing: 8) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 104)
                    .clipShape(RoundedRectangle(cornerRadius: IslandStyle.smallRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: IslandStyle.smallRadius, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
                    .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                    .help("Drag the screenshot anywhere")
                Text(verbatim: feedback.text).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notice(let action):
            HStack(spacing: 12) {
                Image(systemName: feedback.symbol).font(.system(size: 17, weight: .semibold)).symbolRenderingMode(.hierarchical)
                    .foregroundStyle(feedback.tint)
                    .frame(width: 36, height: 36).background(feedback.tint.opacity(0.16), in: Circle())
                    .symbolEffect(.bounce, value: feedback.text)
                Text(verbatim: feedback.text).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 0)
                if let action {
                    Button {
                        NSWorkspace.shared.open(action.url); controller.dismissFeedback()
                    } label: {
                        Label(action.title, systemImage: "video.fill").font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6).fixedSize()
                            .background(Color.green, in: Capsule()).foregroundStyle(.black)
                    }.buttonStyle(.plain)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Observe expansion here so a reversal updates the reveal independently
/// of the labels and action closures in IslandSections.
private struct RevealingSections: View {
    let controller: NotchController
    let preferences: Preferences

    var body: some View {
        IslandSections(controller: controller, preferences: preferences)
            .modifier(IslandReveal(progress: controller.expanded ? 1 : 0, start: 0.88))
    }
}

private struct IslandSections: View {
    let controller: NotchController
    let preferences: Preferences

    var body: some View {
        @Bindable var bound = controller
        let tabs = controller.visibleTabs
        if tabs.count > 1 {
            IslandTabBar(selection: $bound.selectedTab,
                         tabs: IslandTabBar.items(for: tabs, downloads: preferences.liveTransfers || controller.transfers.hasRunning))
        }
    }
}

private struct IslandPaneContent: View {
    let controller: NotchController
    let preferences: Preferences
    let status: SystemStatus
    let media: MediaService

    var body: some View {
        switch controller.displayedTab {
        case .files: FileShelfView(shelf: controller.shelf, dropTargeted: controller.dropTargeted)
        case .clipboard: ClipboardShelfView(shelf: controller.clipboard, pinClipboard: { controller.pinClipboard() })
        case .timer: IslandClockView(clock: controller.clock, timer: controller.countdown, calendar: controller.calendar)
        case .transfers:
            TransfersPaneView(transfers: controller.transfers, activities: controller.activities, enabled: preferences.liveTransfers, enable: { controller.connectTransfers() },
                              addToShelf: controller.shows(.files) ? { (url: URL) in controller.shelf.add([url]); controller.selectedTab = .files } : nil,
                              showsTabs: controller.visibleTabs.count > 1)
        case .music:
            if media.source == nil || !preferences.mediaEnabled {
                // Nothing playing: a calm glance at the time, the next event and the battery instead of an empty player.
                IslandOverview(status: status, calendar: controller.calendar, media: media, mediaEnabled: preferences.mediaEnabled,
                               connectMedia: { controller.connectMedia() }, allowPlayers: { controller.allowPlayerAccess() })
                    .modifier(IdleSessionCheck(controller: controller, preferences: preferences, media: media))
            } else {
                NowPlayingPane(media: media,
                               allowPlayerAccess: controller.allowPlayerAccess, openSettings: controller.openSettings)
            }
        }
    }
}

/// Only the probe needs the mount flag. Keep the measured overview and its
/// minute timeline independent of the delayed teardown and subsequent reopen.
private struct IdleSessionCheck: ViewModifier {
    let controller: NotchController
    let preferences: Preferences
    let media: MediaService

    func body(content: Content) -> some View {
        let mounted = controller.paneMounted
        content.task(id: mounted) {
            if mounted && preferences.mediaEnabled && controller.expanded { media.checkIdleSession() }
        }
    }
}

/// Reveal from the actual spring position so reversing a hover also reverses
/// the fade. The tabs stay hidden until the moving artwork has cleared them.
nonisolated private struct IslandReveal: AnimatableModifier {
    var progress: Double
    let start: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        content.opacity(min(1, max(0, (progress - start) / (1 - start))))
    }
}

/// The island's sections as a quiet strip of symbols with one sliding highlight. The island already opens
/// at what's happening, so this is a way to look elsewhere, not the main way in.
struct IslandTabBar: View {
    typealias Item = (tab: IslandTab, symbol: String, title: String)
    @Binding var selection: IslandTab
    let tabs: [Item]
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    /// The last tab is named for whether it's holding downloads or only a script's activity.
    static func items(for tabs: [IslandTab], downloads: Bool = true) -> [Item] {
        tabs.map { tab in
            switch tab {
            case .music: (tab, "play.fill", String(localized: "Now Playing"))
            case .files: (tab, "tray.fill", String(localized: "Files"))
            case .clipboard: (tab, "pin.fill", String(localized: "Clipboard"))
            case .timer: (tab, "clock.fill", String(localized: "Clock"))
            case .transfers: downloads ? (tab, "arrow.down.circle.fill", String(localized: "Downloads & AirDrop")) : (tab, "gauge.with.dots.needle.33percent", String(localized: "Activity"))
            }
        }
    }
    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.tab) { item in
                let selected = selection == item.tab
                Button {
                    withAnimation(reduceMotion ? nil : IslandStyle.quick) { selection = item.tab }
                } label: {
                    Image(systemName: item.symbol).font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(selected ? 1 : (contrast == .increased ? 1 : 0.72)))
                        .frame(maxWidth: .infinity, minHeight: IslandLayout.tabHeight - 4)
                        .background {
                            if selected {
                                Capsule().fill(.white.opacity(contrast == .increased ? 0.28 : 0.17))
                                    .overlay { if contrast == .increased { Capsule().strokeBorder(.white) } }
                                    .frame(maxWidth: 48)
                                    .matchedGeometryEffect(id: "tab", in: highlight)
                            }
                        }
                        .contentShape(Capsule())
                }.buttonStyle(.plain)
                    .help(item.title).accessibilityLabel(item.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.white.opacity(contrast == .increased ? 0.1 : 0), in: Capsule())
        .accessibilityElement(children: .contain).accessibilityLabel("Island section")
    }
}

/// A shared empty state: one symbol, a title, a line of detail and an optional action.
struct IslandEmptyState<Actions: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var minHeight: CGFloat = 100
    @ViewBuilder var actions: () -> Actions
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 24, weight: .light)).foregroundStyle(.tertiary)
            Text(title).font(.system(size: 13, weight: .semibold))
            if let detail {
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 12)
            }
            actions().padding(.top, 2)
        }.frame(maxWidth: .infinity, minHeight: minHeight)
    }
}
extension IslandEmptyState where Actions == EmptyView {
    init(symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey? = nil, minHeight: CGFloat = 100) {
        self.init(symbol: symbol, title: title, detail: detail, minHeight: minHeight) { EmptyView() }
    }
}

/// Scales slightly while pressed, the way Dynamic Island controls respond to touch.
struct IslandPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.88 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(reduceMotion ? nil : IslandStyle.quick, value: configuration.isPressed)
    }
}

/// Keeps one indicator alive across pause/play so bars settle and grow instead of being replaced. The motion is
/// handed to Core Animation, which plays it on its own, as the iPhone's island does: Brim describes each bar's wave
/// once and isn't woken for every frame.
struct PlaybackActivity: View {
    var playing: Bool
    var tint: ArtworkTint.RGB
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        PlaybackBarsLayer(playing: playing, tint: tint, reduceMotion: reduceMotion)
            .frame(width: 21, height: 16).accessibilityLabel(playing ? "Media playing" : "Media paused")
    }
}

/// The bars' shape, shared by the live layer and the still picture: five bars on one wave, each a little later.
private enum PlaybackWave {
    static let count = 5
    static let speed = 4.5
    static let spacing = 1.8
    static let width: CGFloat = 2.5
    static let gap: CGFloat = 4.5
    static let rest: CGFloat = 2.5
    static func height(index: Int, time: Double, activity: Double = 1) -> CGFloat {
        let wave = (sin(time * speed + Double(index) * spacing) + 1) * 5
        return rest + CGFloat(activity * (1.5 + wave))
    }
}

/// A still picture of the bars, for previews that render an image rather than a live layer.
private struct PlaybackBars: View {
    var activity: Double
    var time: Double
    var tint: ArtworkTint.RGB
    var body: some View {
        Canvas { context, size in
            for index in 0..<PlaybackWave.count {
                let height = PlaybackWave.height(index: index, time: time, activity: activity)
                let rect = CGRect(x: Double(index) * PlaybackWave.gap, y: (size.height - height) / 2, width: PlaybackWave.width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: PlaybackWave.width / 2), with: .color(tint.mixed(fromGray: 0.55, by: activity)))
            }
        }
    }
}

private struct PlaybackBarsLayer: NSViewRepresentable {
    var playing: Bool
    var tint: ArtworkTint.RGB
    var reduceMotion: Bool
    func makeNSView(context: Context) -> PlaybackBarsView { PlaybackBarsView() }
    func updateNSView(_ view: PlaybackBarsView, context: Context) {
        let color = playing ? NSColor(red: tint.red, green: tint.green, blue: tint.blue, alpha: 1) : NSColor(white: 0.55, alpha: 1)
        view.update(playing: playing, color: color, reduceMotion: reduceMotion)
    }
}

/// Five layers whose heights Core Animation moves along the wave forever while playing; pausing settles them into
/// dots, and playing grows them back into the wave, each in 0.3 seconds.
final class PlaybackBarsView: NSView {
    private var bars: [CALayer] = []
    private var shown: (playing: Bool, reduceMotion: Bool)?
    private static let settle = 0.3
    private static var period: Double { 2 * .pi / PlaybackWave.speed }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for index in 0..<PlaybackWave.count {
            let bar = CALayer()
            bar.cornerRadius = PlaybackWave.width / 2
            bar.bounds = CGRect(x: 0, y: 0, width: PlaybackWave.width, height: PlaybackWave.rest)
            bar.position = CGPoint(x: CGFloat(index) * PlaybackWave.gap + PlaybackWave.width / 2, y: 8)
            layer?.addSublayer(bar); bars.append(bar)
        }
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            bar.position = CGPoint(x: CGFloat(index) * PlaybackWave.gap + PlaybackWave.width / 2, y: bounds.midY)
        }
        CATransaction.commit()
    }
    func update(playing: Bool, color: NSColor, reduceMotion: Bool) {
        if bars.first?.backgroundColor != color.cgColor {
            CATransaction.begin()
            CATransaction.setDisableActions(shown == nil || reduceMotion)
            CATransaction.setAnimationDuration(0.18)
            for bar in bars { bar.backgroundColor = color.cgColor }
            CATransaction.commit()
        }
        guard shown.map({ $0.playing != playing || $0.reduceMotion != reduceMotion }) ?? true else { return }
        let first = shown == nil
        shown = (playing, reduceMotion)
        for (index, bar) in bars.enumerated() {
            let current = bar.presentation()?.bounds.height ?? bar.bounds.height
            bar.removeAnimation(forKey: "wave")
            let target: CGFloat
            if !playing { target = PlaybackWave.rest } else { target = PlaybackWave.height(index: index, time: 0) }
            setHeight(bar, target, from: first ? nil : current)
            guard playing, !reduceMotion else { continue }
            // One cycle of the wave, starting where this bar's growth ends, repeated by Core Animation forever.
            let loop = CAKeyframeAnimation(keyPath: "bounds.size.height")
            let samples = 24
            loop.values = (0...samples).map { PlaybackWave.height(index: index, time: Self.period * Double($0) / Double(samples)) }
            loop.calculationMode = .cubic
            loop.duration = Self.period
            loop.repeatCount = .infinity
            loop.beginTime = CACurrentMediaTime() + (first ? 0 : Self.settle)
            loop.fillMode = .forwards
            loop.isRemovedOnCompletion = false
            bar.add(loop, forKey: "wave")
        }
    }
    private func setHeight(_ bar: CALayer, _ height: CGFloat, from current: CGFloat?) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        bar.bounds.size.height = height
        CATransaction.commit()
        guard let current, abs(current - height) > 0.1 else { return }
        let move = CABasicAnimation(keyPath: "bounds.size.height")
        move.fromValue = current; move.toValue = height
        move.duration = Self.settle; move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        bar.add(move, forKey: "settle")
    }
}

/// The bubble's way out of the island: a droplet that stretches a neck of black and then lets go, as on iPhone.
/// Blurring the two shapes together and cutting at half opacity is what makes them flow into each other.
private struct ActivitySplit: View, Animatable {
    nonisolated var progress: Double
    let side: CGFloat
    let gap: CGFloat
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    var body: some View {
        if progress > 0.001 {
            Canvas { context, size in
                context.addFilter(.alphaThreshold(min: 0.5, color: .black))
                context.addFilter(.blur(radius: 3.5))
                context.drawLayer { layer in
                    // The canvas starts one bubble inside the island, whose rounded end this repeats.
                    layer.fill(Path(roundedRect: CGRect(x: -side, y: 0, width: side * 2, height: side), cornerRadius: side / 2), with: .color(.black))
                    let travel = progress * (side + gap)
                    layer.fill(Path(ellipseIn: CGRect(x: travel, y: 0, width: side, height: side)), with: .color(.black))
                }
            }
            .frame(width: side + gap + side, height: side)
        }
    }
}

#if DEBUG
/// A moving droplet and live colors can't be judged from one screenshot of a settled island, so the smoke test draws them.
@MainActor enum IslandMotionPreview {
    static func image() -> Data? {
        let side: CGFloat = 32, gap = IslandLayout.bubbleGap
        let content = VStack(alignment: .leading, spacing: 14) {
            ForEach([0.15, 0.3, 0.45, 0.6, 0.8, 1.0], id: \.self) { progress in
                RoundedRectangle(cornerRadius: side / 2, style: .continuous).fill(.black).frame(width: 160, height: side)
                    .background(alignment: .topTrailing) {
                        ActivitySplit(progress: progress, side: side, gap: gap).offset(x: side + gap)
                    }
            }
            HStack(spacing: 14) {
                ForEach(Array([NSColor.systemRed, .systemBlue, .systemYellow, .systemPurple, NSColor(white: 0.5, alpha: 1)].enumerated()), id: \.offset) { _, color in
                    PlaybackBars(activity: 1, time: 1, tint: ArtworkTint.rgb(of: ArtworkTint.swatch(color)))
                        .frame(width: 24, height: 18).padding(8).background(.black, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }.padding(16).padding(.trailing, 60).background(.white)
        let renderer = ImageRenderer(content: content); renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }
}
#endif

/// While files are dragged over the island: drop on the left to keep them on the shelf, on the right to AirDrop them.
struct DropZonesView: View {
    let zone: DropZone
    var body: some View {
        HStack(spacing: 10) {
            tile(.shelf, symbol: "tray.and.arrow.down.fill", title: String(localized: "Files"), tint: .white)
            tile(.airDrop, symbol: "dot.radiowaves.up.forward", title: "AirDrop", tint: .blue)
        }
        .animation(IslandStyle.quick, value: zone)
    }
    private func tile(_ kind: DropZone, symbol: String, title: String, tint: Color) -> some View {
        let active = zone == kind
        return VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28, weight: .medium)).foregroundStyle(active ? tint : .white.opacity(0.4))
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(active ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white.opacity(active ? 0.12 : 0.04), in: RoundedRectangle(cornerRadius: IslandStyle.largeRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: IslandStyle.largeRadius, style: .continuous)
            .strokeBorder(active ? tint.opacity(0.7) : .white.opacity(0.1), style: StrokeStyle(lineWidth: 1.5, dash: active ? [] : [4, 3])))
        .scaleEffect(active ? 1 : 0.97)
        .accessibilityElement(children: .combine).accessibilityAddTraits(active ? .isSelected : [])
    }
}
