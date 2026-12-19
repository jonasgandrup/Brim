import SwiftUI

struct NowPlayingPane: View {
    let media: MediaService
    let allowPlayerAccess: () -> Void
    let openSettings: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    private var detail: Color { .white.opacity(contrast == .increased ? 1 : 0.68) }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button { media.openPlayer() } label: {
                    // The cover stays in IslandView when this pane opens or closes.
                    Color.clear.frame(width: PlayerGeometry.cover, height: PlayerGeometry.cover).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Open \(media.sourceName)")
                VStack(alignment: .leading, spacing: 3) {
                    Button { media.openPlayer() } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: media.title).font(.system(size: 16, weight: .semibold))
                            Text(verbatim: media.artist.isEmpty ? media.sourceName : media.artist)
                                .font(.system(size: 13)).foregroundStyle(detail)
                        }
                        .lineLimit(1).contentTransition(.identity)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if media.offersArtworkAccess {
                        Button("Show Artwork", action: allowPlayerAccess).buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .help("macOS asks once for access to Music and Spotify.")
                    }
                }
                PlayerMenu(media: media, openSettings: openSettings)
                    .frame(width: PlayerGeometry.menuWidth)
                    .overlay(alignment: .trailing) {
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(detail).allowsHitTesting(false)
                    }
                    .accessibilityValue(Text(verbatim: media.sourceName))
            }
            .frame(height: PlayerGeometry.rowHeight)
            if let message = media.message {
                Text(verbatim: message).font(.system(size: 10)).foregroundStyle(detail).lineLimit(1)
                    .frame(height: 22).help(message)
            } else if let timeline = media.timeline, timeline.usable {
                MediaProgress(media: media, timeline: timeline)
            }
            HStack(spacing: 26) {
                playbackButton("backward.fill", label: "Previous track in \(media.sourceName)", help: "Previous track in \(media.sourceName) only", command: "previous track")
                Button { media.command("playpause") } label: {
                    Image(systemName: media.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 23, weight: .semibold)).frame(width: 44, height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel(media.playing ? "Pause \(media.sourceName)" : "Play \(media.sourceName)")
                .help(media.playing ? "Pause \(media.sourceName) only" : "Play \(media.sourceName) only")
                playbackButton("forward.fill", label: "Next track in \(media.sourceName)", help: "Next track in \(media.sourceName) only", command: "next track")
            }
            .buttonStyle(IslandPressStyle())
            .disabled(media.source == nil || media.commandPending || media.selectionLoading)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) { SleepTimerMenu(media: media) }
            .overlay(alignment: .trailing) {
                AirPlayButton().frame(width: 26, height: 26).help("Choose where audio plays")
            }
        }
        .help(media.message ?? String(localized: "Now Playing from \(media.sourceName)"))
    }
    private func playbackButton(_ symbol: String, label: LocalizedStringKey, help: LocalizedStringKey, command: String) -> some View {
        Button { media.command(command) } label: {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).frame(width: 40, height: 40).contentShape(Rectangle())
        }.accessibilityLabel(label).help(help)
    }
}

private struct MediaProgress: View {
    let media: MediaService
    let timeline: MediaTimeline
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: !media.playing)) { context in
            let elapsed = media.scrubPosition ?? timeline.elapsed(at: context.date)
            HStack(spacing: 10) {
                Text(MediaTimeline.label(elapsed)).fixedSize()
                GeometryReader { proxy in
                    let width = max(1, proxy.size.width)
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(contrast == .increased ? 0.42 : 0.22))
                        Capsule().fill(.white.opacity(media.holdingScrubber || contrast == .increased ? 1 : 0.82))
                            .frame(width: width * min(1, max(0, elapsed / timeline.duration)))
                    }
                    .frame(height: media.holdingScrubber ? 7 : 4)
                    .frame(height: proxy.size.height).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { media.previewSeek($0.location.x / width * timeline.duration) }
                        .onEnded { seek($0.location.x / width * timeline.duration) })
                }
                .focusable(media.canSeek)
                .onMoveCommand { direction in
                    guard direction == .left || direction == .right else { return }
                    seek(elapsed + (direction == .left ? -5 : 5))
                }
                .accessibilityRepresentation {
                    Slider(value: Binding(get: { elapsed }, set: { value in seek(value) }), in: 0...timeline.duration)
                        .accessibilityLabel("Playback position")
                        .accessibilityValue("\(MediaTimeline.label(elapsed)) of \(MediaTimeline.label(timeline.duration))")
                }
                .disabled(!media.canSeek)
                .help(media.canSeek ? "Click or drag to seek" : "This player doesn’t support seeking")
                Text("−" + MediaTimeline.label(timeline.duration - elapsed)).fixedSize()
            }
            .font(.system(size: 11, weight: .medium)).monospacedDigit()
            .foregroundStyle(.white.opacity(contrast == .increased ? 1 : 0.68))
        }
        .frame(height: 22)
        .onDisappear { media.cancelActiveScrub() }
    }

    private func seek(_ position: Double) {
        media.previewSeek(position)
        media.commitSeek()
    }
}
