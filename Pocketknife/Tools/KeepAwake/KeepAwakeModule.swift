import SwiftUI
import PocketknifeKit

@MainActor
final class KeepAwakeModule: PocketknifeModule {
    let id = "keepAwake"
    let name = "Keep Awake"
    let summary = "Stop the screen or Mac from sleeping"
    let symbol = "mug"
    let color: Color = .orange

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .keepAwake, title: name, summary: summary, symbol: symbol,
                        activeSymbol: "mug.fill", group: .power, tint: color,
                        isToggle: true, dismissesMenu: false) { source in
            let keepAwake = KeepAwake.shared
            keepAwake.toggle()
            if source == .hotkey {
                Toast.shared.show(
                    keepAwake.isActive ? "Keep Awake on" : "Keep Awake off",
                    message: keepAwake.isActive ? "\(keepAwake.mode.title) · \(keepAwake.duration.label)" : "Your Mac can sleep normally again.",
                    symbol: keepAwake.isActive ? "mug.fill" : "mug"
                )
            }
        }]
    }

    func stop() {
        KeepAwake.shared.stop()
    }
}
