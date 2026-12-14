import SwiftUI
import PocketknifeKit

extension SettingsPane {
    static let scrolling = SettingsPane(
        id: "scrolling", title: "Scroll Reverser",
        subtitle: "Scroll direction for each mouse and trackpad, and the swipe between desktops.",
        symbol: "computermouse.fill", color: .mint, section: .tools, order: 50
    ) {
        ScrollingSettingsView()
    }
}

@MainActor
final class ScrollReverserModule: PocketknifeModule {
    let id = "scrollReverser"
    let name = "Scroll Reverser"
    let summary = "Per-device scroll direction and desktop swipe"
    let symbol = "arrow.up.arrow.down"
    let color: Color = .mint

    var settingsPanes: [SettingsPane] { [.scrolling] }

    var quickPanelItems: [QuickPanelItem] {
        [QuickPanelItem(id: "scrollReverser", title: name, symbol: symbol, color: color) {
            let reverser = ScrollReverser.shared
            reverser.isEnabled.toggle()
            Toast.shared.show(reverser.isEnabled ? "Scroll Reverser on" : "Scroll Reverser off",
                              message: reverser.needsAccessibility ? "Allow Accessibility in Settings ▸ Scroll Reverser." : nil,
                              symbol: "arrow.up.arrow.down")
        }]
    }

    func start() {
        ScrollReverser.shared.start()
    }
}
