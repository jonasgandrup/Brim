import SwiftUI

struct CompactIsland: View {
    let controller: NotchController
    let media: MediaService
    let primary: CompactActivities.Activity?

    var body: some View {
        let activity = controller.expanded || controller.hud != nil ? nil : primary
        Button {
            guard !controller.recentlyForceClicked else { return }
            if controller.expanded { controller.setExpanded(false) }
            else { controller.clickCompactActivity(controller.compactTab) }
        } label: {
            if controller.expanded || (activity == nil && controller.hud == nil && controller.feedback == nil) {
                // Both wings are empty. The window surface already fills the
                // camera area black, so only the click target is needed.
                Color.clear.contentShape(Rectangle())
            } else {
                CompactWings(controller: controller, media: media, activity: activity)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label(activity))
    }

    private func label(_ activity: CompactActivities.Activity?) -> Text {
        if controller.expanded { return Text("Collapse island") }
        if let hud = controller.hud { return Text(verbatim: hud.announcement) }
        let tab = activity?.tab ?? .music
        if activity == .media && controller.clickOpensApp(tab) { return Text("Open \(media.sourceName)") }
        switch tab {
        case .music: return Text("Open Now Playing")
        case .timer: return Text("Open Clock")
        case .files: return Text("Files")
        case .clipboard: return Text("Clipboard")
        case .transfers: return Text("Activity")
        }
    }
}

private struct CompactWings: View {
    let controller: NotchController
    let media: MediaService
    let activity: CompactActivities.Activity?
    private var layout: IslandLayout { controller.layout }
    private var countdown: IslandTimer { controller.countdown }

    var body: some View {
        HStack(spacing: 0) {
            leading(activity).frame(width: 38, height: layout.headerHeight)
            Spacer(minLength: 0)
            if layout.hasHardwareNotch {
                Color.black.frame(width: layout.cutoutWidth, height: layout.menuBarHeight)
            } else {
                Text(controller.hud?.label ?? "")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .lineLimit(1).contentTransition(.opacity).frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
            trailing(activity).frame(width: 38, height: layout.headerHeight)
        }.padding(.horizontal, 8).contentShape(Rectangle())
    }

    @ViewBuilder private func leading(_ activity: CompactActivities.Activity?) -> some View {
        if let hud = controller.hud {
            if let battery = hud.battery {
                BatteryGlyph(level: battery, charging: hud.charging, height: 11, tint: hud.tint)
            } else { symbol(hud.symbol, hud.tint) }
        } else {
            switch activity {
            case .media: Color.clear
            case .countdown: symbol(countdown.compactSymbol, countdown.compactTint)
            case .stopwatch: symbol("stopwatch", .orange)
            case .alarm: symbol("alarm.fill", .orange)
            case .transfers:
                symbol(controller.transfers.hasRunning ? "arrow.down.circle.fill" : controller.activities.running.last?.symbol ?? "bolt.fill", .blue)
            case .clipboard: symbol("pin.fill", .yellow)
            case .files, .drag: symbol("tray.full.fill", .white)
            case .sleep: symbol("moon.zzz.fill", .orange)
            case nil:
                if let feedback = controller.feedback { symbol(feedback.symbol, feedback.tint) }
            }
        }
    }

    private func symbol(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name).font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
            .contentTransition(.symbolEffect(.replace))
    }

    @ViewBuilder private func trailing(_ activity: CompactActivities.Activity?) -> some View {
        if let hud = controller.hud {
            if let battery = hud.battery {
                Text("\(battery)%").font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit().foregroundStyle(hud.tint).minimumScaleFactor(0.7)
            } else { Circle().fill(hud.tint).frame(width: 7, height: 7) }
        } else {
            switch activity {
            case .media:
                if media.sleepTimer.schedule != nil && !media.playing { symbol("moon.zzz.fill", .orange) }
                else { Color.clear }
            case .countdown: CompactCountdown(timer: countdown)
            case .stopwatch, .alarm: CompactStopwatch(clock: controller.clock)
            case .transfers: TransferRing(fraction: controller.transferProgress)
            case .clipboard: CountBadge(count: controller.clipboard.pins.count)
            case .files: CountBadge(count: controller.shelf.files.count)
            case .drag: symbol("plus.circle.fill", .white)
            case .sleep: symbol("pause.fill", .orange)
            case nil:
                if let feedback = controller.feedback { symbol(feedback.symbol, feedback.tint) }
            }
        }
    }
}

struct ActivityBubble: View {
    let controller: NotchController
    var body: some View {
        let side = controller.layout.compactSize.height
        let bubble = controller.compactActivities.bubble
        Button {
            if let bubble { controller.openCompactActivity(bubble.tab) }
        } label: {
            Group {
                switch bubble {
                case .countdown:
                    let timer = controller.countdown
                    CountdownRing(timer: timer, tint: timer.compactTint, symbol: timer.compactSymbol,
                                  animated: controller.showsActivityBubble).padding(7)
                case .transfers:
                    if controller.showsActivityBubble { TransferRing(fraction: controller.transferProgress) }
                case nil: Color.clear
                }
            }
            .frame(width: side, height: side)
            .background(.black, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .help(bubble == .countdown ? "Open timer" : "Activity")
    }
}

private extension IslandTimer {
    var compactTint: Color { focus?.phase == .focus ? .red : .orange }
    var compactSymbol: String {
        switch state.phase {
        case .paused: "pause.fill"
        case .finished: "checkmark"
        default: focus == nil ? "timer" : "brain.head.profile"
        }
    }
}

private struct CountBadge: View {
    let count: Int
    var body: some View {
        Text("\(count)").font(.system(size: 10, weight: .bold)).monospacedDigit()
            .padding(.horizontal, 5).frame(minWidth: 17, minHeight: 17)
            .background(IslandStyle.raisedFill, in: Capsule())
    }
}

// The parts that change every second are views of their own: a tick then redraws just them, not the whole island.

private struct CompactCountdown: View {
    let timer: IslandTimer
    var body: some View {
        CountdownText(timer: timer)
            .font(.system(size: 10, weight: .semibold)).monospacedDigit()
            .foregroundStyle(timer.compactTint).minimumScaleFactor(0.6)
    }
}

/// Counts up on its own from when the stopwatch started, like the countdown; paused, it's plain text.
private struct CompactStopwatch: View {
    let clock: ClockTools
    var body: some View {
        Group {
            if let start = clock.stopwatchStart, !clock.ringing {
                Text(timerInterval: start...Date.distantFuture, countsDown: false)
            } else {
                Text(clock.label)
            }
        }
        .font(.system(size: 10, weight: .semibold)).monospacedDigit()
        .foregroundStyle(.orange).minimumScaleFactor(0.6)
    }
}

/// The timer's progress around its symbol, in the second activity's small island. It's always there, faded out until
/// a second activity parts from the island, so it only animates while it shows.
private struct CountdownRing: View {
    let timer: IslandTimer
    let tint: Color
    let symbol: String
    var animated = true
    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.25), lineWidth: 2.5)
            CountdownProgress(timer: timer, live: animated) { progress in
                Circle().trim(from: 0, to: 1 - progress)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
            }
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Timer")
        // Counted by the system as it's read, rather than the time left when the bubble appeared.
        .accessibilityValue(timer.state.end.map { end in Text(timerInterval: Date()...max(Date(), end), countsDown: true) } ?? Text(verbatim: timer.label))
    }
}
