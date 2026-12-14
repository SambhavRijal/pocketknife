import SwiftUI
import PocketknifeKit

@MainActor
final class PinToScreenModule: PocketknifeModule {
    let id = "pinToScreen"
    let name = "Pin to Screen"
    let summary = "Capture an area and float it above all windows"
    let symbol = "pin"
    let color: Color = .orange

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .pinToScreen, title: name, summary: summary, symbol: symbol,
                        group: .capture, tint: color, requiredPermissions: [.screenRecording]) { _ in
            Task { await PinManager.shared.pinRegion() }
        }]
    }
}
