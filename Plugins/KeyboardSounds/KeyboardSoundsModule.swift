import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

extension SettingsPane {
    static let keyboardSounds = SettingsPane(
        id: "keyboardSounds", title: "Keyboard Sounds",
        subtitle: "Mechanical switch sounds with pitch, tone, room and feel.",
        symbol: "keyboard.fill", color: .orange, section: .tools, order: 60
    ) {
        KeyboardSoundsSettingsView()
    }
}

@MainActor
final class KeyboardSoundsModule: PocketknifeModule {
    let id = "keyboardSounds"
    let name = "Keyboard Sounds"
    let summary = "Mechanical switch clicks, EQ & bass"
    let symbol = "keyboard.fill"
    let color: Color = .orange

    var utilities: [UtilityItem] {
        [UtilityItem(id: "keyboardSounds", title: "Keyboard sounds", subtitle: summary, symbol: symbol,
                     color: color, shortcut: KeyboardShortcuts.Name.keyboardSounds.rawValue, order: 120) {
            KeyboardSoundsPanel()
        }]
    }

    var settingsPanes: [SettingsPane] { [.keyboardSounds] }

    var quickPanelItems: [QuickPanelItem] {
        [QuickPanelItem(id: "keyboardSounds", title: name, symbol: symbol, color: color) {
            KeyboardSoundEngine.shared.toggle()
        }]
    }

    func start() {
        KeyboardSoundEngine.shared.registerShortcut()
        KeyboardSoundEngine.shared.start()
    }

    func stop() {
        KeyboardSoundEngine.shared.stop()
    }
}
