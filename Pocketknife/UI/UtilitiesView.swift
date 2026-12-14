import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

/// One row in the Utilities tab, contributed by a module. Opening it shows `panel` in the popover.
struct UtilityItem: Identifiable, Hashable {
    /// Stable id, persisted as the open row (e.g. "clipboard").
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let color: Color
    /// The global shortcut shown as a chip on the row, if one is set.
    let shortcut: KeyboardShortcuts.Name?
    /// Rows are sorted by this across all modules.
    let order: Double
    let panel: @MainActor () -> AnyView

    init<Panel: View>(
        id: String,
        title: String,
        subtitle: String,
        symbol: String,
        color: Color,
        shortcut: KeyboardShortcuts.Name? = nil,
        order: Double = 1000,
        @ViewBuilder panel: @escaping @MainActor () -> Panel
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.color = color
        self.shortcut = shortcut
        self.order = order
        self.panel = { AnyView(panel()) }
    }

    static func == (lhs: UtilityItem, rhs: UtilityItem) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// The Utilities tab: a list of rows, each opening its utility's panel with a back button.
struct UtilitiesView: View {
    @AppStorage("menu.openUtility") private var openRaw = ""
    @Environment(\.colorScheme) private var scheme

    private let registry = ModuleRegistry.shared

    private var open: UtilityItem? { openRaw.isEmpty ? nil : registry.utility(id: openRaw) }

    var body: some View {
        if let open {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { openRaw = "" }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .panelCard(cornerRadius: 7)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .help("Back to Utilities")

                    Label(open.title, systemImage: open.symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(open.color, .primary)
                        .lineLimit(1)
                    Spacer()
                }
                open.panel()
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
        } else {
            PKCard {
                VStack(spacing: 0) {
                    ForEach(Array(registry.utilities.enumerated()), id: \.element) { index, item in
                        if index > 0 { PKDivider() }
                        UtilityRow(item: item) {
                            withAnimation(.easeOut(duration: 0.15)) { openRaw = item.id }
                        }
                    }
                }
            }
            .transition(.opacity)
        }
    }
}

private struct UtilityRow: View {
    let item: UtilityItem
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(item.color)
                    .frame(width: 26, height: 26)
                    .background(item.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 12.5, weight: .medium))
                    Text(item.subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if let name = item.shortcut, let shortcut = KeyboardShortcuts.getShortcut(for: name) {
                    Text(shortcut.description)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(hovering ? 0.06 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
