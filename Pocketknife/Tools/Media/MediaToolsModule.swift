import SwiftUI
import PocketknifeKit

@MainActor
final class MediaToolsModule: PocketknifeModule {
    let id = "mediaTools"
    let name = "Media tools"
    let summary = "Compress, convert, GIFs, watermarks"
    let symbol = "photo.on.rectangle.angled"
    let color: Color = .indigo

    var utilities: [UtilityItem] {
        [UtilityItem(id: "mediaTools", title: name, subtitle: summary, symbol: symbol,
                     color: color, order: 80) {
            MediaToolsPanel()
        }]
    }
}
