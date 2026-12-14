import SwiftUI
import PocketknifeKit

@MainActor
final class ColorPickerModule: PocketknifeModule {
    let id = "colorPicker"
    let name = "Color Picker"
    let summary = "Pick any pixel on screen and copy its color"
    let symbol = "eyedropper"
    let color: Color = .pink

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .colorPicker, title: name, summary: summary, symbol: symbol,
                        group: .capture, tint: color) { _ in
            ColorPickerTool.shared.pick()
        }]
    }
}
