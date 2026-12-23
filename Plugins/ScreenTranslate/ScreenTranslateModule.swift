import SwiftUI
import PocketknifeKit

extension ToolID {
    static let screenTranslate = ToolID("screenTranslate")
}

extension SettingsPane {
    static let screenTranslate = SettingsPane(
        id: "screenTranslate", title: "Screen Translate",
        subtitle: "Translate everything on screen in place, in any app or video.",
        symbol: "translate", color: .teal, section: .tools, order: 25
    ) {
        ScreenTranslateSettingsView()
    }
}

@MainActor
final class ScreenTranslateModule: PocketknifeModule {
    let id = "screenTranslate"
    let name = "Screen Translate"
    let summary = "Translate everything on screen, right where it is"
    let symbol = "translate"
    let color: Color = .teal

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .screenTranslate, title: "Translate Screen", summary: summary, symbol: symbol,
                        group: .capture, tint: color,
                        requiredPermissions: [.screenRecording]) { _ in
            ScreenTranslator.shared.toggle()
        }]
    }

    var settingsPanes: [SettingsPane] { [.screenTranslate] }

    var quickPanelItems: [QuickPanelItem] {
        [QuickPanelItem(id: "screenTranslate.live", title: "Translate Screen (Live)", symbol: "translate", color: color) {
            ScreenTranslator.shared.toggle(live: true)
        }]
    }

    func start() {
        TranslateMenuBarItem.shared.sync()
        ScreenTranslator.shared.warmUp()
    }

    func stop() {
        ScreenTranslator.shared.dismiss()
        TranslateMenuBarItem.shared.remove()
    }
}
