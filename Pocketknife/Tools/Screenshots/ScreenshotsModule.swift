import SwiftUI
import PocketknifeKit

@MainActor
final class ScreenshotsModule: PocketknifeModule {
    let id = "screenshots"
    let name = "Screenshot"
    let summary = "Recent captures"
    let symbol = "camera.viewfinder"
    let color: Color = .pink

    var utilities: [UtilityItem] {
        [UtilityItem(id: "screenshots", title: name, subtitle: summary, symbol: symbol,
                     color: color, order: 10) {
            ScreenshotsPanel()
        }]
    }
}
