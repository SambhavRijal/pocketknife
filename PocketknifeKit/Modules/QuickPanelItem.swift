import SwiftUI

/// One action the Quick Panel can show.
public struct QuickPanelItem: Identifiable {
    /// Stable id, persisted in the favourites list (e.g. "tool.grabText", "scratchpad").
    public let id: String
    public let title: String
    public let symbol: String
    public let color: Color
    public let action: @MainActor () -> Void

    public init(id: String, title: String, symbol: String, color: Color, action: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.color = color
        self.action = action
    }
}
