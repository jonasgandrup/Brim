import SwiftUI

struct TransferRing: View {
    let fraction: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let fraction {
                ZStack {
                    Circle().stroke(.white.opacity(0.22), lineWidth: 2.5)
                    Circle().trim(from: 0, to: min(1, max(0, fraction)))
                        .stroke(Color.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : IslandStyle.progress, value: fraction)
                }.frame(width: 16, height: 16)
            } else {
                ProgressView().controlSize(.mini).frame(width: 16, height: 16)
            }
        }.accessibilityLabel(fraction.map { Text("Transfer \(Int($0 * 100)) percent") } ?? Text("Transfer in progress"))
    }
}

struct TransfersPaneView: View {
    let transfers: TransferTracker
    let activities: ScriptActivities
    let enabled: Bool
    let enable: () -> Void
    let addToShelf: ((URL) -> Void)?
    var showsTabs = true

    var body: some View {
        let count = activities.running.count + transfers.running.count + transfers.recent.count
        let history = !transfers.recent.isEmpty
        VStack(alignment: .leading, spacing: IslandLayout.transferGap) {
            if history {
                IslandPaneHeader { Button("Clear") { transfers.clearRecent() } }
            }
            if count > 2 {
                ScrollView(.vertical) { rows }
                    .frame(height: IslandLayout.transferListHeight(tabs: showsTabs, history: history))
            } else if count > 0 {
                rows
            } else if !enabled {
                IslandEmptyState(symbol: "arrow.down.circle", title: "Watch Downloads and AirDrops",
                                 detail: "Files still arriving in Downloads, and AirDrops you send from Files.") {
                    Button("Turn On Downloads & AirDrop", action: enable)
                        .buttonStyle(.borderedProminent).controlSize(.small).tint(.blue)
                }
            } else {
                IslandEmptyState(symbol: "arrow.down.circle", title: transfers.accessProblem.map { LocalizedStringKey($0) } ?? "No Downloads or AirDrops",
                                 detail: transfers.accessProblem == nil ? "Downloads from Safari, Chrome and Firefox appear here while they arrive." : nil)
            }
        }.foregroundStyle(.white)
    }

    private var rows: some View {
        VStack(spacing: IslandLayout.transferGap) {
            ForEach(activities.running, id: \.runID) { activity in
                TransferRow(title: activity.title, symbol: activity.symbol, fraction: activity.progress) {
                    Button { activities.end(id: activity.id, finished: false) } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                            .frame(width: 24, height: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss \(activity.title)")
                }
            }
            ForEach(transfers.running) { row($0) }
            ForEach(transfers.recent) { row($0) }
        }
    }

    private func row(_ activity: TransferActivity) -> some View {
        TransferRow(title: activity.name, symbol: activity.symbol, fraction: activity.fraction,
                    bytes: activity.bytes, state: activity.state) {
            if activity.state == .finished, let url = activity.url {
                TransferFileActions(url: url, addToShelf: addToShelf)
            }
        }
    }
}

private struct TransferRow<Actions: View>: View {
    let title: String
    let symbol: String
    let fraction: Double?
    var bytes: Int64? = nil
    var state: TransferActivity.State = .running
    @ViewBuilder let actions: () -> Actions
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var secondary: Color { .white.opacity(contrast == .increased ? 1 : 0.8) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                .foregroundStyle(.blue).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(verbatim: title).font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).help(title)
                    Spacer(minLength: 0)
                    if state == .running {
                        Text(verbatim: detail).font(.system(size: 11, weight: .medium))
                            .monospacedDigit().foregroundStyle(secondary).fixedSize()
                    }
                }
                switch state {
                case .running:
                    if let fraction {
                        Capsule().fill(.white.opacity(contrast == .increased ? 0.35 : 0.16))
                            .frame(height: 4)
                            .overlay(alignment: .leading) {
                                GeometryReader { proxy in
                                    Capsule().fill(.blue).frame(width: proxy.size.width * min(1, max(0, fraction)))
                                }
                            }
                            .animation(reduceMotion ? nil : IslandStyle.progress, value: fraction)
                            .accessibilityHidden(true)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.mini)
                    }
                case .finished:
                    Label("Done", systemImage: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(.green)
                case .failed(let message):
                    Text(verbatim: message).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(1)
                }
            }.accessibilityElement(children: .combine)
            actions().foregroundStyle(secondary)
        }
        .padding(.horizontal, 10)
        .frame(height: IslandLayout.transferRowHeight)
        .background(IslandStyle.tileFill, in: RoundedRectangle(cornerRadius: IslandStyle.smallRadius, style: .continuous))
    }

    private var detail: String {
        var parts: [String] = []
        if let fraction { parts.append(String(localized: "\(Int(fraction * 100))%")) }
        if let bytes { parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
        return parts.isEmpty ? String(localized: "In progress") : parts.joined(separator: " · ")
    }
}

private struct TransferFileActions: View {
    let url: URL
    let addToShelf: ((URL) -> Void)?
    @State private var available = false

    var body: some View {
        HStack(spacing: 10) {
            if available {
                if let addToShelf {
                    Button { addToShelf(url) } label: { Image(systemName: "tray.and.arrow.down") }
                        .buttonStyle(IslandPressStyle()).help("Add to Files").accessibilityLabel("Add to Files")
                }
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(IslandPressStyle()).help("Reveal in Finder").accessibilityLabel("Reveal in Finder")
            }
        }
        .task(id: url) {
            let exists = await Self.exists(url)
            if !Task.isCancelled { available = exists }
        }
    }

    @concurrent private static func exists(_ url: URL) async -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}
