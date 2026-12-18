import SwiftUI

/// One image plane for both sizes. All movement is outside the clip, so a cover
/// swap can dissolve without resizing the artwork or changing its path.
struct ArtworkTile: View {
    let image: NSImage?
    let appIcon: NSImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                    .frame(width: PlayerGeometry.cover, height: PlayerGeometry.cover)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .id(ObjectIdentifier(image))
                    .transition(.opacity)
                    .blendMode(.plusLighter)
            } else if let appIcon {
                Image(nsImage: appIcon).resizable().scaledToFit()
            } else {
                Image(systemName: "music.note").font(.system(size: 34, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .frame(width: PlayerGeometry.cover, height: PlayerGeometry.cover)
        .compositingGroup()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: image.map(ObjectIdentifier.init))
        .accessibilityHidden(true)
    }
}

/// What the island shows when nothing is playing: the time, the next event and the battery, then the player's state.
struct IslandOverview: View {
    let status: SystemStatus
    let calendar: CalendarPeek
    let media: MediaService
    let mediaEnabled: Bool
    let connectMedia: () -> Void
    var allowPlayers: () -> Void = {}
    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(context.date, format: .dateTime.hour().minute())
                            .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text(context.date, format: .dateTime.weekday(.wide).month(.wide).day())
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if let level = status.battery {
                        HStack(spacing: 6) {
                            Text("\(level)%").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(BatteryTint.color(level: level, charging: status.details.charging, lowPower: status.details.lowPowerMode))
                            BatteryGlyph(level: level, charging: status.details.charging, lowPower: status.details.lowPowerMode, height: 13)
                        }.padding(.top, 8)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(status.details.charging ? Text("Battery \(level) percent, charging") : Text("Battery \(level) percent"))
                    }
                }
                if let event = calendar.next {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar").foregroundStyle(.red)
                        Text(event.title).lineLimit(1)
                        Text(event.relative(at: context.date)).foregroundStyle(.secondary).fixedSize()
                        Spacer(minLength: 4)
                        if let link = event.meetingURL {
                            Button("Join") { NSWorkspace.shared.open(link) }
                                .buttonStyle(.plain).font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 9).padding(.vertical, 2)
                                .background(Color.green, in: Capsule()).foregroundStyle(.black)
                                .help(link.host.map { String(localized: "Join \($0)") } ?? String(localized: "Join the meeting"))
                        }
                    }.font(.system(size: 12))
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Image(systemName: "play.circle")
                    Text(mediaEnabled ? (media.message ?? String(localized: "Nothing playing")) : String(localized: "Now Playing is off")).lineLimit(1)
                    Spacer(minLength: 4)
                    if !mediaEnabled {
                        Button("Turn On", action: connectMedia).buttonStyle(.plain).font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 9).padding(.vertical, 2).background(IslandStyle.raisedFill, in: Capsule())
                    } else if media.sleepTimer.schedule != nil {
                        SleepTimerMenu(media: media)
                    } else if media.offersPlayerAccess {
                        Button("Use Music & Spotify", action: allowPlayers).buttonStyle(.plain).font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 9).padding(.vertical, 2).background(IslandStyle.raisedFill, in: Capsule()).fixedSize()
                    } else if media.pinnedPlayer != nil {
                        // A pinned player that stopped publishing can be unpinned right here.
                        PlayerMenu(media: media)
                    }
                }.font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}
