import SwiftUI
import PocketknifeKit

@MainActor
final class SystemMonitorModule: PocketknifeModule {
    let id = "systemMonitor"
    let name = "System Monitor"
    let summary = "CPU, memory, storage, temperature and top processes"
    let symbol = "cpu"
    let color: Color = .blue

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .systemMonitor, title: name, summary: summary, symbol: symbol,
                        group: .system, tint: color, dismissesMenu: false) { source in
            if source == .menu {
                AppState.shared.requestedTab = "cpu" // the stat tabs replace the old System card
            } else {
                Task {
                    let summary = await SystemMonitor.shared.summary()
                    Toast.shared.show("System", message: summary, symbol: "cpu", duration: 4)
                }
            }
        }]
    }
}
