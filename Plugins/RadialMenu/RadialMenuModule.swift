import SwiftUI
import PocketknifeKit

extension SettingsPane {
    static let radialMenu = SettingsPane(
        id: "radialMenu", title: "Radial Menu",
        subtitle: "A ring of actions that opens around your pointer.",
        symbol: "circle.circle.fill", color: .purple, section: .tools, order: 20
    ) {
        RadialMenuSettingsView()
    }
}

@MainActor
final class RadialMenuModule: PocketknifeModule {
    let id = "radialMenu"
    let name = "Radial Menu"
    let summary = "A ring of actions that opens around your pointer"
    let symbol = "circle.circle.fill"
    let color: Color = .purple

    var settingsPanes: [SettingsPane] { [.radialMenu] }

    func start() {
        RadialMenuController.shared.start()
        if RadialMenuController.shared.slots.contains(where: { $0.kind == .brightness }) {
            _ = PocketknifeHost.displays() // starts brightness control, so the action works straight away
        }
    }
}
