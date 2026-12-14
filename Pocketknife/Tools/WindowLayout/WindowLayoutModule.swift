import SwiftUI
import PocketknifeKit

extension SettingsPane {
    static let windowLayout = SettingsPane(
        id: "windowLayout", title: "Window Layout",
        subtitle: "Snap, split and move windows with shortcuts.",
        symbol: "rectangle.split.2x1.fill", color: .blue, section: .tools, order: 40
    ) {
        WindowLayoutSettingsView()
    }
}

@MainActor
final class WindowLayoutModule: PocketknifeModule {
    let id = "windowLayout"
    let name = "Window Layout"
    let summary = "Snap windows into place"
    let symbol = "rectangle.split.2x1.fill"
    let color: Color = .blue

    var utilities: [UtilityItem] {
        [UtilityItem(id: "windowLayout", title: "Window layout", subtitle: summary,
                     symbol: symbol, color: color, order: 90) {
            WindowLayoutPanel()
        }]
    }

    var settingsPanes: [SettingsPane] { [.windowLayout] }

    func start() {
        WindowLayoutManager.shared.start()
    }
}
