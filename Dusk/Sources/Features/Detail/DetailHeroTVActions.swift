#if os(tvOS)
import SwiftUI

/// The tvOS movie and series hero actions, stacked like the iPad hero: Play
/// on top (with the version dropdown beside it when the item has several
/// versions), the icon-only secondaries in one row beneath it. Both rows are
/// one width: the icon row's, unless the top row cannot shrink that far, in
/// which case the icons spread out to the top row's width.
struct DetailHeroTVActionStack<Primary: View, Secondary: View>: View {
    @ViewBuilder var primary: Primary
    @ViewBuilder var secondary: Secondary

    /// The width the version dropdown's resolution-only label frees, kept in
    /// the block so Play takes it.
    @State private var playReserve: CGFloat = 0

    var body: some View {
        DetailHeroTVActionStackLayout(spacing: detailHeroActionSpacing, primaryReserve: playReserve) {
            HStack(spacing: detailHeroActionSpacing) {
                primary
            }
            DetailHeroTVIconRowLayout(minimumSpacing: detailHeroActionSpacing) {
                secondary
            }
        }
        .onPreferenceChange(DetailHeroPlayReserveKey.self) { playReserve = $0 }
    }
}

/// Set by `DetailHeroVersionDropdown`: full label width minus collapsed width.
private struct DetailHeroPlayReserveKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Two rows, one width: the wider of the icon row's natural width and the
/// top row's smallest width (Play at its compact title plus the dropdown).
private struct DetailHeroTVActionStackLayout: Layout {
    var spacing: CGFloat
    var primaryReserve: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = blockWidth(proposal: proposal, subviews: subviews)
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let shown = heights.filter { $0 > 0 }
        return CGSize(
            width: width,
            height: shown.reduce(0, +) + spacing * CGFloat(max(shown.count - 1, 0))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for subview in subviews {
            let height = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            subview.place(
                at: CGPoint(x: bounds.minX, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: height)
            )
            if height > 0 { y += height + spacing }
        }
    }

    private func blockWidth(proposal: ProposedViewSize, subviews: Subviews) -> CGFloat {
        let icons = subviews.count > 1 ? subviews[1].sizeThatFits(.unspecified).width : 0
        let primaryMinimum = (subviews.first?.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width ?? 0)
            + primaryReserve
        let width = max(icons, primaryMinimum)
        guard let available = proposal.width, available.isFinite else { return width }
        return min(width, available)
    }
}

/// The icon row: packed at `minimumSpacing` at its natural width, the gaps
/// widening evenly when it is given more, so both edges meet the top row.
/// Secondaries that render nothing (no trailer, Downloads off) take no slot.
private struct DetailHeroTVIconRowLayout: Layout {
    var minimumSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = visibleSizes(subviews)
        let natural = sizes.reduce(0) { $0 + $1.width } + minimumSpacing * CGFloat(max(sizes.count - 1, 0))
        let height = sizes.map(\.height).max() ?? 0
        guard let proposed = proposal.width, proposed.isFinite, sizes.count > 1 else {
            return CGSize(width: natural, height: height)
        }
        return CGSize(width: max(natural, proposed), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let shown = sizes.filter(Self.isShown)
        let used = shown.reduce(0) { $0 + $1.width }
        let gap = shown.count > 1
            ? max(minimumSpacing, (bounds.width - used) / CGFloat(shown.count - 1))
            : 0
        var x = bounds.minX
        for (subview, size) in zip(subviews, sizes) {
            guard Self.isShown(size) else {
                subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .zero)
                continue
            }
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
            x += size.width + gap
        }
    }

    private func visibleSizes(_ subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }.filter(Self.isShown)
    }

    private static func isShown(_ size: CGSize) -> Bool {
        size.width > 0 && size.height > 0
    }
}

/// The compact version picker beside Play when an item has several versions
/// (like Infuse): shows the version Play will start, and a menu of the rest.
/// Picking one only changes what Play starts; the long-press "Play Version…"
/// entry still plays a version straight away.
struct DetailHeroVersionDropdown<ID: Hashable>: View {
    struct Option: Identifiable {
        let id: ID
        /// Short label: the version's name, else resolution + HDR/DV
        /// (`MediaTextFormatter.playbackVersionTitle`).
        let title: String
        /// The collapsed label: resolution only ("4K"), so Play gets the room.
        let compactTitle: String
        /// The server it streams from, then the Play Version details line;
        /// shown under the title in the menu.
        let detail: String?
    }

    let options: [Option]
    let selection: ID?
    let onSelect: (ID) -> Void

    @State private var fullLabelWidth: CGFloat = 0
    @State private var compactLabelWidth: CGFloat = 0

    var body: some View {
        Menu {
            Section("Version") {
                ForEach(options) { option in
                    // A Toggle keeps the details line under the checked
                    // title (a checkmark Label drops it).
                    Toggle(isOn: Binding(
                        get: { option.id == selection },
                        set: { _ in onSelect(option.id) }
                    )) {
                        Text(option.title)
                        if let detail = option.detail { Text(detail) }
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                // As wide as the widest option, so picking one never resizes
                // the button (and with it Play and the icon row).
                ZStack {
                    ForEach(Array(Set(options.map(\.compactTitle))), id: \.self) { title in
                        Text(title).hidden()
                    }
                    Text(selectedOption?.compactTitle ?? "")
                }
                .font(DuskFont.TV.buttonLabel)
                .lineLimit(1)
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { compactLabelWidth = $0 }
                // The full titles' width, never shown: what the label frees
                // goes to Play (`DetailHeroTVActionStack`).
                .background(alignment: .leading) {
                    ZStack {
                        ForEach(Array(Set(options.map(\.title))), id: \.self) { title in
                            Text(title)
                        }
                    }
                    .font(DuskFont.TV.buttonLabel)
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fullLabelWidth = $0 }
                }
                Image(systemName: "chevron.down")
                    .font(DuskFont.TV.glyphSmall.weight(.semibold))
            }
            .fixedSize()
            .frame(minHeight: detailHeroActionLabelMinHeight)
            .contentShape(Capsule())
        }
        .detailHeroNativeSecondaryButtonStyle()
        .preference(key: DetailHeroPlayReserveKey.self, value: max(0, fullLabelWidth - compactLabelWidth))
        .accessibilityLabel("Version")
        .accessibilityValue(selectedTitle)
    }

    private var selectedOption: Option? {
        options.first { $0.id == selection } ?? options.first
    }

    private var selectedTitle: String {
        selectedOption?.title ?? ""
    }
}
#endif
