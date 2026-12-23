import SwiftUI

/// The panel is as wide as its windows, like the system's app switcher, and scrolls only past the screen's width.
enum SwitcherLayout {
    static let tile = CGSize(width: 150, height: 94)
    static let tileInset: CGFloat = 7
    static let spacing: CGFloat = 2
    static let padding: CGFloat = 8
    static let labelHeight: CGFloat = 30
    /// A lone window still needs room to name itself.
    static let minimumWidth: CGFloat = 300
    static func panelSize(count: Int, available: CGFloat) -> CGSize {
        let items = CGFloat(max(0, count))
        let row = items * (tile.width + tileInset * 2) + max(0, items - 1) * spacing + padding * 2
        return CGSize(width: min(available, max(minimumWidth, row)), height: padding + tile.height + tileInset * 2 + labelHeight)
    }
}

/// Windows speak for themselves, as apps do in the system's switcher: a soft highlight and one name, the selected one's.
/// The keys are listed in Settings rather than on a panel that's only seen for a moment.
struct SwitcherView: View {
    @Bindable var controller: WindowSwitcher
    private var selectedWindow: SwitcherWindow? {
        controller.shown.indices.contains(controller.selected) ? controller.shown[controller.selected] : nil
    }
    private func showSelection(_ proxy: ScrollViewProxy) {
        if let selectedWindow { proxy.scrollTo(selectedWindow.id, anchor: .center) }
    }
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                GeometryReader { geometry in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: SwitcherLayout.spacing) {
                            ForEach(Array(controller.shown.enumerated()), id: \.element.id) { index, window in
                                Button { controller.choose(index) } label: {
                                    SwitcherTile(window: window, selected: controller.selected == index)
                                }.buttonStyle(.plain)
                            }
                        }.frame(minWidth: geometry.size.width)
                    }
                }.frame(height: SwitcherLayout.tile.height + SwitcherLayout.tileInset * 2)
                .onAppear { showSelection(proxy) }
                .onChange(of: controller.selected) { withAnimation(.easeOut(duration: 0.15)) { showSelection(proxy) } }
            }
            caption
                .font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 12)
                .frame(height: SwitcherLayout.labelHeight)
        }
        .padding([.horizontal, .top], SwitcherLayout.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
    @ViewBuilder private var caption: some View {
        if controller.searching {
            Label(controller.query.isEmpty ? String(localized: "Type to search") : controller.query, systemImage: "magnifyingglass")
                .foregroundStyle(controller.query.isEmpty ? .secondary : .primary)
        } else if let selectedWindow {
            Text(verbatim: selectedWindow.title)
        }
    }
}

private struct SwitcherTile: View {
    let window: SwitcherWindow
    let selected: Bool
    private var appName: String { window.app.localizedName ?? String(localized: "Application") }
    var body: some View {
        Group {
            if let thumbnail = window.thumbnail {
                Image(nsImage: thumbnail).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        if let icon = window.icon {
                            Image(nsImage: icon).resizable().frame(width: 28, height: 28).offset(x: 6, y: 6)
                        }
                    }
            } else if let icon = window.icon {
                // No preview to show, or a minimized window: the app's icon says enough, and fades when it's put away.
                Image(nsImage: icon).resizable().frame(width: 52, height: 52).opacity(window.minimized ? 0.6 : 1)
            }
        }
        .frame(width: SwitcherLayout.tile.width, height: SwitcherLayout.tile.height)
        .padding(SwitcherLayout.tileInset)
        .background(selected ? Color.primary.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(appName), \(window.title)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
