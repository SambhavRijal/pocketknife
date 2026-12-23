import PocketknifeKit
import SwiftUI

extension ExpandedPanel {
    /// The name on the selected tab and in the More grid.
    var shortTitle: String {
        switch self {
        case .nowPlaying: "Music"
        case .timers: "Timers"
        case .shelf: "Shelf"
        case .calendar: "Calendar"
        case .activities: "Activity"
        case .claude: "Claude"
        case .notes: "Notes"
        case .mirror: "Mirror"
        case .watch: "Watch"
        case .agents: "Agents"
        case .menuBar: "Menu bar"
        }
    }
}

/// The tabs: icons, with a name on the selected one. At most six places; the rest are in More.
struct IslandTabRow: View {
    let panels: [ExpandedPanel]
    let selected: ExpandedPanel
    @Binding var showsMore: Bool

    private var center: IslandCenter { .shared }
    @Namespace private var selection
    @State private var rowWidth: CGFloat?

    private static let iconWidth: CGFloat = 36
    private static let spacing: CGFloat = 2
    private static let gearWidth: CGFloat = 32

    var body: some View {
        let shown = visibleTabs
        let hasMore = shown.count < panels.count

        HStack(spacing: Self.spacing) {
            ForEach(shown) { panel in
                IslandTab(symbol: panel.symbol, title: panel.shortTitle, help: panel.title,
                          isSelected: panel == selected && !showsMore, isWaiting: isWaiting(panel),
                          namespace: selection) { pick(panel) }
            }
            if hasMore {
                IslandTab(symbol: "ellipsis", title: "More", help: "More tabs", isSelected: showsMore,
                          isWaiting: panels.contains { !shown.contains($0) && isWaiting($0) },
                          namespace: selection) {
                    withAnimation(IslandTheme.shift) { showsMore.toggle() }
                }
            }
            Spacer(minLength: 0)
            IslandIconButton(symbol: "gearshape.fill", size: 14, help: "Dynamic Island settings",
                             box: Self.gearWidth, tint: IslandTheme.inkFaint) {
                center.collapse()
                PocketknifeHost.openSettings(.dynamicIsland)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            rowWidth = width
        }
    }

    private func pick(_ panel: ExpandedPanel) {
        withAnimation(IslandTheme.shift) {
            showsMore = false
            center.choosePanel(panel)
        }
    }

    private func isWaiting(_ panel: ExpandedPanel) -> Bool {
        panel == .agents && !AskSource.shared.pending.isEmpty
    }

    // MARK: - What fits

    private var visibleTabs: [ExpandedPanel] {
        let places = places
        guard panels.count > places else { return panels }
        var shown = Array(panels.prefix(max(1, places - 1)))
        // The selected tab is always in the row: it takes the last place before More.
        if !shown.contains(selected), panels.contains(selected) { shown[shown.count - 1] = selected }
        return shown
    }

    /// Six, or fewer when the island is narrow or the text is large.
    private var places: Int {
        let config = IslandSettings.shared.config
        let width = rowWidth ?? CGFloat(min(max(config.openWidth, 360), 700)) - 2 * IslandTheme.bodyPadding
        let names = panels.map(\.shortTitle) + ["More"]
        let widestName = names.map { IslandTheme.width(of: $0, .label) }.max() ?? 60
        // Icon, gap and padding around the name, and a little for rounding.
        let named = widestName + 14 + 6 + 24 + 4
        let free = width - named - Self.gearWidth - Self.spacing * 2
        return min(6, max(2, 1 + Int(free / (Self.iconWidth + Self.spacing))))
    }
}

/// One tab. Only the selected one shows its name.
private struct IslandTab: View {
    let symbol: String
    let title: String
    let help: String
    let isSelected: Bool
    let isWaiting: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .frame(height: 32)
                .background {
                    // One capsule that slides between tabs instead of blinking.
                    if isSelected {
                        Capsule().fill(IslandTheme.surfaceHover)
                            .matchedGeometryEffect(id: "tab", in: namespace)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isWaiting {
                        Circle().fill(IslandTheme.attention)
                            .frame(width: 6, height: 6)
                            .padding(3)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .foregroundStyle(isSelected || hovering ? IslandTheme.ink : IslandTheme.inkFaint)
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
        .help(help)
        .accessibilityLabel(isWaiting ? "\(help), a question is waiting" : help)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(IslandTheme.icon(14))
                .symbolRenderingMode(.hierarchical)
            if isSelected {
                Text(title)
                    .font(IslandTheme.font(.label))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, isSelected ? IslandTheme.spaceM : 0)
        .frame(minWidth: 36)
    }
}

/// Every tab as a tile. Inside the island rather than in a menu, so the pointer never leaves it.
struct IslandMoreGrid: View {
    let panels: [ExpandedPanel]
    let selected: ExpandedPanel
    let choose: (ExpandedPanel) -> Void

    var body: some View {
        FittedScroll(maxHeight: IslandTheme.panelMaxHeight) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: IslandTheme.spaceS), count: 3),
                      spacing: IslandTheme.spaceS) {
                ForEach(panels) { panel in
                    IslandMoreTile(panel: panel, isSelected: panel == selected) { choose(panel) }
                }
            }
        }
    }
}

private struct IslandMoreTile: View {
    let panel: ExpandedPanel
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: IslandTheme.spaceS) {
                Image(systemName: panel.symbol)
                    .font(IslandTheme.icon(14))
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 18)
                Text(panel.shortTitle)
                    .font(IslandTheme.font(.body))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, IslandTheme.spaceM)
            .frame(maxWidth: .infinity, minHeight: 52)
            .islandCard(isSelected || hovering ? IslandTheme.surfaceHover : IslandTheme.surface)
            .contentShape(RoundedRectangle(cornerRadius: IslandTheme.cardRadius, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
        .help(panel.title)
        .accessibilityLabel(panel.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
