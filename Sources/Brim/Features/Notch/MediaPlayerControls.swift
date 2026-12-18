import SwiftUI
import AVKit

struct PlayerMenu: View {
    let media: MediaService
    var openSettings: (() -> Void)? = nil
    var body: some View {
        Menu {
            Section("Player") {
                Button { media.selectPlayer(nil) } label: {
                    Label("Automatic", systemImage: media.pinnedPlayer == nil ? "checkmark" : "waveform")
                }
                ForEach(media.players) { player in
                    Button { media.selectPlayer(player) } label: {
                        Label(player.name, systemImage: media.pinnedPlayer?.source == player.source ? "pin.fill" : "play.rectangle")
                    }
                }
                if let pin = media.pinnedPlayer, !media.players.contains(where: { $0.source == pin.source }) {
                    Text("\(pin.name) · unavailable")
                }
                Button("Refresh players") { Task { await media.refreshPlayers() } }
            }
            if media.source != nil {
                Divider()
                Button("Open \(media.sourceName)") { media.openPlayer() }
            }
            if let openSettings {
                Divider()
                Button("Island settings", action: openSettings)
            }
        } label: {
            if openSettings != nil {
                // The shared moving equalizer is drawn above this button by IslandView.
                Color.clear.frame(width: PlayerGeometry.menuWidth, height: 36).contentShape(Rectangle())
            } else {
                HStack(spacing: 4) {
                    if media.selectionLoading { ProgressView().controlSize(.mini).frame(width: 12, height: 12) }
                    else if media.pinnedPlayer != nil { Image(systemName: "pin.fill").font(.system(size: 9)) }
                    else if let icon = media.sourceIcon { Image(nsImage: icon).resizable().frame(width: 13, height: 13) }
                    Text(media.pinnedPlayer?.name ?? (media.source == nil ? String(localized: "Automatic") : media.sourceName)).lineLimit(1).frame(maxWidth: 82, alignment: .leading)
                }
            }
        }.menuStyle(.borderlessButton).menuIndicator(openSettings == nil ? .automatic : .hidden)
            .fixedSize().disabled(media.commandPending)
            .help(media.pinnedPlayer == nil ? "Choose and pin a player" : "Player pinned · choose Automatic to follow macOS")
            .accessibilityLabel("Player picker")
    }
}

struct SleepTimerMenu: View {
    let media: MediaService
    var body: some View {
        Menu {
            if let schedule = media.sleepTimer.schedule {
                Text(schedule.endOfTrack ? "Pause \(schedule.player.name) at end of track" : "Pause \(schedule.player.name) in \(MediaTimeline.label(media.sleepTimer.remaining))")
                Button("Cancel sleep timer") { media.sleepTimer.cancel() }
            } else {
                if let status = media.sleepTimer.status { Text(status) }
                Button("End of Current Track") { media.startTrackEndSleepTimer() }
                    .disabled(!media.canSleepAtTrackEnd || media.sleepTimer.firing)
                if !media.canSleepAtTrackEnd { Text("Requires track duration and playback information") }
                Divider()
                ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                    Button("Pause \(media.sourceName) after \(minutes) min") { media.startSleepTimer(minutes: minutes) }
                        .disabled(media.currentPlayer == nil || media.selectionLoading || media.sleepTimer.firing)
                }
                Text("Keep Brim running · pauses on wake if asleep")
            }
        } label: {
            Image(systemName: media.sleepTimer.schedule == nil ? "moon" : "moon.zzz.fill").frame(width: 20, height: 20)
                .foregroundStyle(media.sleepTimer.schedule == nil ? Color.white.opacity(0.7) : .orange)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Media sleep timer")
            .help(media.sleepTimer.schedule.map { $0.endOfTrack ? "Pauses \($0.player.name) at end of track" : "Pauses \($0.player.name) in \(MediaTimeline.label(media.sleepTimer.remaining))" } ?? "Set a sleep timer for this player")
    }
}

/// The system AirPlay picker, the same list as Control Center's: HomePods, Apple TVs and AirPlay speakers.
struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(NSColor.white.withAlphaComponent(0.75), for: .normal)
        picker.setRoutePickerButtonColor(.white, for: .normalHighlighted)
        picker.setRoutePickerButtonColor(.systemBlue, for: .active)
        picker.setRoutePickerButtonColor(.systemBlue, for: .activeHighlighted)
        picker.setAccessibilityLabel("AirPlay")
        return picker
    }
    func updateNSView(_ picker: AVRoutePickerView, context: Context) {}
}
