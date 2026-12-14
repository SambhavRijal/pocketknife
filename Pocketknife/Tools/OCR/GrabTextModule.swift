import SwiftUI
import PocketknifeKit

@MainActor
final class GrabTextModule: PocketknifeModule {
    let id = "grabText"
    let name = "Grab Text"
    let summary = "Select any area of the screen and copy its text"
    let symbol = "text.viewfinder"
    let color: Color = .blue

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .grabText, title: name, summary: summary, symbol: symbol,
                        group: .capture, tint: color, requiredPermissions: [.screenRecording]) { _ in
            Task { await GrabText.run() }
        }]
    }
}
