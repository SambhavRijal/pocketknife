import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

extension SettingsPane {
    static let cleanURL = SettingsPane(
        id: "cleanURL", title: "Clean URL",
        subtitle: "Strip tracking parameters out of copied links.",
        symbol: "link", color: .green, section: .utilities, order: 30
    ) {
        CleanURLSettingsView()
    }
}

@MainActor
final class CleanURLModule: PocketknifeModule {
    let id = "cleanURL"
    let name = "Clean URL"
    let summary = "Strip tracking from links"
    let symbol = "link"
    let color: Color = .green

    var utilities: [UtilityItem] {
        [UtilityItem(id: "cleanURL", title: name, subtitle: summary, symbol: symbol,
                     color: color, shortcut: KeyboardShortcuts.Name.cleanURL.rawValue, order: 110) {
            CleanURLPanel()
        }]
    }

    var settingsPanes: [SettingsPane] { [.cleanURL] }

    var quickPanelItems: [QuickPanelItem] {
        [QuickPanelItem(id: "cleanURL", title: "Clean Link", symbol: symbol, color: color) {
            CleanURLService.shared.cleanClipboard()
        }]
    }

    func start() {
        CleanURLService.shared.registerShortcut()
        CleanURLService.shared.start()
    }
}
