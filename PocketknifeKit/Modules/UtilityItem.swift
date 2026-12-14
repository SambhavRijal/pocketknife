import SwiftUI

/// One row in the Utilities tab, contributed by a module. Opening it shows `panel` in the popover.
public struct UtilityItem: Identifiable, Hashable {
    /// Stable id, persisted as the open row (e.g. "clipboard").
    public let id: String
    public let title: String
    public let subtitle: String
    public let symbol: String
    public let color: Color
    /// Name of the global shortcut (a `KeyboardShortcuts.Name` raw value) shown as a chip on the row.
    public let shortcut: String?
    /// Rows are sorted by this across all modules.
    public let order: Double
    public let panel: @MainActor () -> AnyView

    public init<Panel: View>(
        id: String,
        title: String,
        subtitle: String,
        symbol: String,
        color: Color,
        shortcut: String? = nil,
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

    public static func == (lhs: UtilityItem, rhs: UtilityItem) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
