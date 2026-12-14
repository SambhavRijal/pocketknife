import SwiftUI
import PocketknifeKit

@MainActor
final class UninstallerModule: PocketknifeModule {
    let id = "uninstaller"
    let name = "Uninstaller"
    let summary = "Remove apps and their leftovers"
    let symbol = "xmark.app.fill"
    let color: Color = .red

    var utilities: [UtilityItem] {
        [UtilityItem(id: "uninstaller", title: name, subtitle: summary, symbol: symbol,
                     color: color, order: 100) {
            UninstallerPanel()
        }]
    }
}
