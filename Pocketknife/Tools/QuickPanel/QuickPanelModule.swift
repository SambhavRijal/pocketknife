import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

extension SettingsPane {
    static let quickPanel = SettingsPane(
        id: "quickPanel", title: "Quick Panel",
        subtitle: "The floating panel of quick actions.",
        symbol: "rectangle.stack.fill", color: .pink, section: .tools, order: 30
    ) {
        QuickPanelSettingsView()
    }
}

@MainActor
final class QuickPanelModule: PocketknifeModule {
    let id = "quickPanel"
    let name = "Quick Panel"
    let summary = "Your favourite tools, anywhere"
    let symbol = "square.grid.2x2.fill"
    let color: Color = .orange

    var utilities: [UtilityItem] {
        [UtilityItem(id: "quickPanel", title: "Quick panel", subtitle: summary, symbol: symbol,
                     color: color, shortcut: KeyboardShortcuts.Name.quickPanel.rawValue, order: 30) {
            QuickPanelPanel()
        }]
    }

    var settingsPanes: [SettingsPane] { [.quickPanel] }

    func start() {
        QuickPanel.shared.registerShortcut()
    }
}
