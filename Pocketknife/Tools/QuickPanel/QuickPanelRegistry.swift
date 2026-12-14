import SwiftUI
import PocketknifeKit

/// One action the Quick Panel can show.
struct QuickPanelItem: Identifiable {
    /// Stable id, persisted in the favourites list (e.g. "tool.grabText", "scratchpad").
    let id: String
    let title: String
    let symbol: String
    let color: Color
    let action: @MainActor () -> Void

    init(id: String, title: String, symbol: String, color: Color, action: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.color = color
        self.action = action
    }
}

/// Everything that can be put in the Quick Panel: every enabled tool, then each module's own
/// actions (`PocketknifeModule.quickPanelItems`), in module order.
/// Ids are unique; the first item with a given id wins.
@MainActor
enum QuickPanelRegistry {
    static var allItems: [QuickPanelItem] {
        let tools = ToolID.allCases
            .filter { ToolSettings.shared.isEnabled($0) }
            .map(toolItem)
        var seen = Set<String>()
        return (tools + ModuleRegistry.shared.quickPanelItems).filter { seen.insert($0.id).inserted }
    }

    static func item(id: String) -> QuickPanelItem? {
        allItems.first { $0.id == id }
    }

    static func toolItemID(_ tool: ToolID) -> String {
        "tool.\(tool.rawValue)"
    }

    private static func toolItem(_ tool: ToolID) -> QuickPanelItem {
        QuickPanelItem(id: toolItemID(tool), title: tool.title, symbol: tool.symbol, color: tool.tint) {
            ToolRunner.shared.run(tool, from: .hotkey)
        }
    }
}
