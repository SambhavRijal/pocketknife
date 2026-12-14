import SwiftUI
import PocketknifeKit

@MainActor
final class HomebrewModule: PocketknifeModule {
    let id = "homebrew"
    let name = "Homebrew"
    let summary = "Install and remove packages"
    let symbol = "shippingbox.fill"
    let color: Color = .orange

    var utilities: [UtilityItem] {
        [UtilityItem(id: "homebrew", title: name, subtitle: summary, symbol: symbol,
                     color: color, order: 70) {
            HomebrewPanel()
        }]
    }
}
