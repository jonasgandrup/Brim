import SwiftUI

struct NowPlayingPane: View {
    let media: MediaService
    let artworkSpace: Namespace.ID
    let allowPlayerAccess: () -> Void
    let openSettings: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.colorSchemeContrast) private var contrast
    private var detail: Color { .white.opacity(contrast == .increased ? 1 : 0.8) }
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button { media.openPlayer() } label: {
                    Color.clear.frame(width: 58, height: 58)
                        .matchedGeometryEffect(id: ArtworkSlot.expanded, in: artworkSpace)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Open \(media.sourceName)")
                VStack(alignment: .leading, spacing: 3) {
                    Button { media.openPlayer() } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: media.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                .contentTransition(.opacity)
                            if !media.artist.isEmpty {
                                Text(verbatim: media.artist).font(.system(size: 12)).foregroundStyle(detail)
                                    .lineLimit(1).contentTransition(.opacity)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .animation(reduceMotion ? nil : IslandStyle.quick, value: media.title)
                    HStack(spacing: 10) {
                        PlayerMenu(media: media)
                        if media.offersArtworkAccess {
                            Button("Show Artwork", action: allowPlayerAccess).buttonStyle(.plain)
                                .fixedSize().help("macOS asks once for access to Music and Spotify.")
                        }
                    }
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(detail)
                }
                Button(action: openSettings) {
                    Image(systemName: "gearshape").font(.system(size: 13))
                        .frame(width: 26, height: 26).background(IslandStyle.tileFill, in: Circle())
                }
                .buttonStyle(IslandPressStyle()).foregroundStyle(detail)
                .help("Island settings").accessibilityLabel("Open island settings")
            }
            if let message = media.message {
                Text(verbatim: message).font(.system(size: 10)).foregroundStyle(detail).lineLimit(1)
                    .frame(height: 22).help(message)
            } else if let timeline = media.timeline, timeline.usable {
                MediaProgress(media: media, timeline: timeline)
            }
            HStack(spacing: 24) {
                playbackButton("backward.fill", label: "Previous track in \(media.sourceName)", help: "Previous track in \(media.sourceName) only", command: "previous track")
                playControl
                playbackButton("forward.fill", label: "Next track in \(media.sourceName)", help: "Next track in \(media.sourceName) only", command: "next track")
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) { SleepTimerMenu(media: media) }
            .overlay(alignment: .trailing) {
                AirPlayButton().frame(width: 26, height: 26).help("Choose where audio plays")
            }
        }
        .help(media.message ?? String(localized: "Now Playing from \(media.sourceName)"))
    }
    @ViewBuilder private var playControl: some View {
        if contrast == .increased {
            playButton.buttonStyle(.plain)
                .background(IslandStyle.raisedFill, in: Circle())
                .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
        } else if #available(macOS 26.0, *) {
            playButton.buttonStyle(.glass).buttonBorderShape(.circle).tint(playTint)
        } else {
            playButton.buttonStyle(.plain).background(playTint.opacity(0.23), in: Circle())
        }
    }
    private var playTint: Color {
        media.artwork == nil ? .white : media.artworkTint.mixed(fromGray: 0.9, by: 0.9)
    }
    private var playButton: some View {
        Button { media.command("playpause") } label: {
            Image(systemName: media.playing ? "pause.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
                .animation(reduceMotion ? nil : IslandStyle.standard, value: media.playing)
                .font(.system(size: 19, weight: .semibold)).foregroundStyle(.white).frame(width: 38, height: 32)
        }.disabled(media.source == nil || media.commandPending || media.selectionLoading)
            .foregroundStyle(.white.opacity(media.source == nil ? 0.22 : 1))
            .accessibilityLabel(media.playing ? "Pause \(media.sourceName)" : "Play \(media.sourceName)")
            .help(media.playing ? "Pause \(media.sourceName) only" : "Play \(media.sourceName) only")
    }
    private func playbackButton(_ symbol: String, label: LocalizedStringKey, help: LocalizedStringKey, command: String) -> some View {
        Button { media.command(command) } label: {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).frame(width: 34, height: 30).contentShape(Rectangle())
        }.buttonStyle(IslandPressStyle()).disabled(media.source == nil || media.commandPending || media.selectionLoading)
            .foregroundStyle(.white.opacity(media.source == nil ? 0.22 : 0.85)).accessibilityLabel(label).help(help)
    }
}

private struct MediaProgress: View {
    let media: MediaService
    let timeline: MediaTimeline
    @Environment(\.colorSchemeContrast) private var contrast
    private var detail: Color { .white.opacity(contrast == .increased ? 1 : 0.8) }
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: !media.playing)) { context in
            let elapsed = media.scrubPosition ?? timeline.elapsed(at: context.date)
            VStack(spacing: 1) {
                Slider(value: Binding(get: { media.scrubPosition ?? timeline.elapsed(at: context.date) },
                                      set: { media.previewSeek($0) }), in: 0...timeline.duration,
                       onEditingChanged: { editing in
                    if editing { media.beginScrub() } else { media.commitSeek() }
                })
                .controlSize(.mini).tint(media.artworkTint.mixed(fromGray: 0.9, by: 0.65))
                .disabled(!media.canSeek).frame(height: 12)
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(MediaTimeline.label(elapsed)) of \(MediaTimeline.label(timeline.duration))")
                .help(media.canSeek ? "Click or drag to seek" : "This player doesn’t support seeking")
                HStack {
                    Text(MediaTimeline.label(elapsed))
                    Spacer()
                    Text("−" + MediaTimeline.label(timeline.duration - elapsed))
                }.font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(detail)
            }
        }.frame(height: 22)
    }
}
