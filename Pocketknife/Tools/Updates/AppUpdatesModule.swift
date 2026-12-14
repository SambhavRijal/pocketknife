import SwiftUI
import PocketknifeKit

@MainActor
final class AppUpdatesModule: PocketknifeModule {
    let id = "appUpdates"
    let name = "App updates"
    let summary = "Homebrew, App Store and developer updates"
    let symbol = "arrow.down.app.fill"
    let color: Color = .blue

    var utilities: [UtilityItem] {
        [UtilityItem(id: "appUpdates", title: name, subtitle: summary, symbol: symbol,
                     color: color, order: 50) {
            AppUpdatesPanel()
        }]
    }

    func start() {
        AppUpdates.shared.checkOnLaunchIfDue()
    }
}
