import SwiftUI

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

/// Everything that can be put in the Quick Panel.
///
/// `allItems` = every enabled tool, then Scratchpad and Clean URL, then `extraItems`
/// (other features append theirs at launch, before the panel is first shown).
/// Ids are unique; the first item with a given id wins.
@MainActor
enum QuickPanelRegistry {
    /// Items added by other features at launch, e.g.
    /// `QuickPanelRegistry.extraItems.append(QuickPanelItem(id: "timer", …) { … })`.
    static var extraItems: [QuickPanelItem] = []

    static var allItems: [QuickPanelItem] {
        let tools = ToolID.allCases
            .filter { ToolSettings.shared.isEnabled($0) }
            .map(toolItem)
        var seen = Set<String>()
        return (tools + builtInItems + extraItems).filter { seen.insert($0.id).inserted }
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

    private static var builtInItems: [QuickPanelItem] {
        [
            QuickPanelItem(id: "scratchpad", title: "Scratchpad", symbol: "note.text", color: .yellow) {
                Scratchpad.shared.showWindow()
            },
            QuickPanelItem(id: "cleanURL", title: "Clean Link", symbol: "link", color: .green) {
                CleanURLService.shared.cleanClipboard()
            },
        ]
    }
}
