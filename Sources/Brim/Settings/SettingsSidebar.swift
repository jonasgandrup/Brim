import SwiftUI

/// The fixed set of destinations fits even at the minimum window height.
/// Keep keyboard navigation within the sidebar, including from the tour.
struct SettingsSidebar: View {
    let model: BrimAppModel
    @FocusState private var focused: SettingsPage?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                BrimMark(size: 34)
                Text("Brim").font(.system(size: 15, weight: .semibold))
            }
            .padding(.horizontal, 8).padding(.bottom, 12)
            .accessibilityElement(children: .combine)
            ForEach(SettingsPage.sidebar) { page in
                let selected = model.page == page
                Button {
                    model.page = page
                    focused = page
                } label: {
                    HStack(spacing: 9) {
                        SettingsIcon(symbol: page.symbol, tint: page.tint)
                        Text(page.title)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .background(selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
                                in: RoundedRectangle(cornerRadius: 7))
                    .foregroundStyle(selected ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
                }
                .buttonStyle(.plain)
                .focused($focused, equals: page)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.top, 14)
        .onMoveCommand { direction in
            guard let focused, direction == .up || direction == .down,
                  let next = focused.adjacent(forward: direction == .down) else { return }
            self.focused = next
            model.page = next
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
    }
}
