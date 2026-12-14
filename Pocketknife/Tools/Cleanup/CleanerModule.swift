import SwiftUI
import PocketknifeKit

@MainActor
final class CleanerModule: PocketknifeModule {
    let id = "cleaner"
    let name = "Cleaner"
    let summary = "Caches, logs and leftovers"
    let symbol = "sparkles"
    let color: Color = .purple

    var utilities: [UtilityItem] {
        [UtilityItem(id: "cleaner", title: name, subtitle: summary, symbol: symbol,
                     color: color, order: 60) {
            CleanerPanel()
        }]
    }

    func start() {
        CleanupReminder.shared.checkOnLaunch()
    }
}
