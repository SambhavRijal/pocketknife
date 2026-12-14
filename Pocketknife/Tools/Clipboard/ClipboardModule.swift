import SwiftUI
import PocketknifeKit

extension SettingsPane {
    static let clipboard = SettingsPane(
        id: "clipboard", title: "Clipboard",
        subtitle: "Everything you've copied, kept and searchable.",
        symbol: "doc.on.clipboard.fill", color: .teal, section: .utilities, order: 10
    ) {
        ClipboardSettingsView()
    }
}

@MainActor
final class ClipboardModule: PocketknifeModule {
    let id = "clipboard"
    let name = "Clipboard"
    let summary = "Everything you've copied"
    let symbol = "doc.on.clipboard.fill"
    let color: Color = .teal

    var utilities: [UtilityItem] {
        [UtilityItem(id: "clipboard", title: name, subtitle: summary, symbol: symbol,
                     color: color, order: 40) {
            ClipboardPanel()
        }]
    }

    var settingsPanes: [SettingsPane] { [.clipboard] }

    var quickPanelItems: [QuickPanelItem] {
        [QuickPanelItem(id: "clipboard", title: name, symbol: symbol, color: color) {
            ClipboardWindowController.shared.show()
        }]
    }

    func start() {
        ClipboardHistory.shared.start()
    }

    func stop() {
        ClipboardHistory.shared.save()
    }
}
