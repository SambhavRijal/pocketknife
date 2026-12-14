import SwiftUI
import PocketknifeKit

@MainActor
final class BatteryHealthModule: PocketknifeModule {
    let id = "batteryHealth"
    let name = "Battery Health"
    let summary = "Cycle count, capacity and condition"
    let symbol = "battery.100"
    let color: Color = .green

    var tools: [ToolDescriptor] {
        [ToolDescriptor(id: .batteryHealth, title: name, summary: summary, symbol: symbol,
                        group: .system, tint: color, dismissesMenu: false) { source in
            if source == .menu {
                AppState.shared.requestedTab = "battery"
            } else if let info = BatteryInfo.read() {
                Toast.shared.show(
                    "Battery health \(info.healthPercent.map { "\($0)%" } ?? "unknown")",
                    message: "\(info.condition) · \(info.cycleCount.map { "\($0) cycles" } ?? "cycles unknown") · \(info.chargingState)",
                    symbol: "battery.100"
                )
            } else {
                Toast.shared.show("No battery", message: "This Mac doesn't have one.", symbol: "powerplug")
            }
        }]
    }
}
