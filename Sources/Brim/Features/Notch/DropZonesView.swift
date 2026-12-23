import SwiftUI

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
