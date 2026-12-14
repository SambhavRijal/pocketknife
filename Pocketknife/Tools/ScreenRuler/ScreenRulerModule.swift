import SwiftUI
import PocketknifeKit

@MainActor
final class ScreenRulerModule: PocketknifeModule {
    let id = "screenRuler"
    let name = "Screen Ruler"
    let summary = "Measure anything on screen in points and pixels"
    let symbol = "ruler"
    let color: Color = .teal

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .screenRuler, title: name, summary: summary, symbol: symbol,
                        group: .capture, tint: color) { _ in
            ScreenRuler.shared.start()
        }]
    }
}
