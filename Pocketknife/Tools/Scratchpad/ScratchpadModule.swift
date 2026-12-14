import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

extension SettingsPane {
    static let scratchpad = SettingsPane(
        id: "scratchpad", title: "Scratchpad",
        subtitle: "A quick place for notes and snippets.",
        symbol: "note.text", color: .yellow, section: .utilities, order: 20
    ) {
        ScratchpadSettingsView()
    }
}

@MainActor
final class ScratchpadModule: PocketknifeModule {
    let id = "scratchpad"
    let name = "Scratchpad"
    let summary = "Quick notes in tabs"
    let symbol = "note.text"
    let color: Color = .yellow

    var utilities: [UtilityItem] {
        [UtilityItem(id: "scratchpad", title: name, subtitle: summary, symbol: symbol,
                     color: color, shortcut: KeyboardShortcuts.Name.scratchpad.rawValue, order: 130) {
            ScratchpadPanel()
        }]
    }

    var settingsPanes: [SettingsPane] { [.scratchpad] }

    var quickPanelItems: [QuickPanelItem] {
        [QuickPanelItem(id: "scratchpad", title: name, symbol: symbol, color: color) {
            Scratchpad.shared.showWindow()
        }]
    }

    func start() {
        Scratchpad.shared.registerShortcut()
    }

    func stop() {
        Scratchpad.shared.save()
    }
}
