import Observation
import SwiftUI
import PocketknifeKit

/// Keeps a short history of battery readings while the Battery card is open, so the charts
/// survive switching tabs. Nothing runs while the card is hidden.
@Observable
@MainActor
final class BatteryMonitor {
    static let shared = BatteryMonitor()
    static let historyLength = 60 // 5 minutes at one reading every 5 s

    private(set) var info: BatteryInfo?
    private(set) var loaded = false
    private(set) var chargeHistory: [Double] = []
    private(set) var powerHistory: [Double] = []

    private init() {}

    func sample() {
        info = BatteryInfo.read()
        loaded = true
        guard let info else { return }
        if let charge = info.chargePercent {
            chargeHistory.appendCapped(Double(charge) / 100, capacity: Self.historyLength)
        }
        if let watts = info.systemWatts ?? info.batteryWatts.map({ abs($0) }) {
            powerHistory.appendCapped(watts, capacity: Self.historyLength)
        }
    }
}

/// The Battery card under the System tab: charge, power flow and health.
struct BatteryCardView: View {
    private let monitor = BatteryMonitor.shared

    var body: some View {
        Group {
            if let info = monitor.info {
                content(info)
            } else if monitor.loaded {
                PKCard {
                    PKCardSection {
                        Label("This Mac has no battery.", systemImage: "powerplug")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
        }
        .task {
            while !Task.isCancelled {
                monitor.sample()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    @ViewBuilder
    private func content(_ info: BatteryInfo) -> some View {
        let charge = Double(info.chargePercent ?? 0) / 100
        let color = chargeColor(charge)

        PKCard {
            // Charge: a ring with the percentage, the state and time beside it, then the history.
            PKCardSection {
                HStack(spacing: 14) {
                    BatteryRing(fraction: charge, color: color,
                                label: info.chargePercent.map { "\($0)%" } ?? "–",
                                isCharging: info.isCharging || info.isPluggedIn)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(info.chargingState)
                            .font(.system(size: 14, weight: .semibold))
                        if let time = timeText(info) {
                            Text(time)
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        PKBadge(text: info.condition, color: healthColor(info.healthPercent))
                            .padding(.top, 2)
                    }
                    Spacer(minLength: 0)
                }
                PKChart(values: monitor.chargeHistory, color: color, capacity: BatteryMonitor.historyLength, height: 26)
            }

            PKDivider()

            // Power flow as a grid of small readings.
            PKCardSection("Power") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    if let watts = info.systemWatts {
                        PKMiniStat(symbol: "bolt.fill", title: "System", value: Self.watts(watts), color: .orange)
                    }
                    if let batteryWatts = info.batteryWatts {
                        PKMiniStat(symbol: batteryWatts >= 0 ? "arrow.down.circle" : "arrow.up.circle",
                                   title: batteryWatts >= 0 ? "Into battery" : "From battery",
                                   value: Self.watts(abs(batteryWatts)), color: .green)
                    }
                    if info.isPluggedIn {
                        PKMiniStat(symbol: "powerplug.fill",
                                   title: info.adapterWatts.map { "Adapter · \($0) W" } ?? "Adapter",
                                   value: info.adapterInputWatts.map(Self.watts) ?? info.adapterWatts.map { "\($0) W" } ?? "–",
                                   color: .blue)
                    }
                    if let temperature = info.temperatureCelsius {
                        PKMiniStat(symbol: "thermometer.medium", title: "Temperature",
                                   value: String(format: "%.0f °C", temperature), color: .pink)
                    }
                }
                if info.systemWatts != nil {
                    PKChart(values: monitor.powerHistory, color: .orange, capacity: BatteryMonitor.historyLength,
                            maximum: nil, height: 26, scaleLabel: { Self.watts($0) })
                }
            }

            PKDivider()

            // Health: big number, a meter against design capacity, cycles and mAh underneath.
            PKCardSection("Health") {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(info.healthPercent.map { "\($0)%" } ?? "–")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(info.healthPercent.map { $0 < 80 ? healthColor($0) : .primary } ?? .primary)
                    Text("of original capacity")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                PKMeter(fraction: Double(info.healthPercent ?? 0) / 100, color: healthColor(info.healthPercent), height: 5)
                HStack {
                    if let cycles = cyclesText(info) {
                        Label(cycles, systemImage: "arrow.triangle.2.circlepath")
                    }
                    Spacer()
                    if let max = info.maxCapacity, let design = info.designCapacity {
                        Text("\(max.formatted()) / \(design.formatted()) mAh")
                    }
                }
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Helpers

    private static func watts(_ value: Double) -> String {
        String(format: value < 10 ? "%.1f W" : "%.0f W", value)
    }

    private func timeText(_ info: BatteryInfo) -> String? {
        guard let minutes = info.timeRemainingMinutes, minutes > 0, !info.isFullyCharged else { return nil }
        let time = minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
        return info.isCharging ? "\(time) until full" : "\(time) left"
    }

    private func cyclesText(_ info: BatteryInfo) -> String? {
        guard let cycles = info.cycleCount else { return nil }
        if let design = info.designCycleCount { return "\(cycles) of \(design) cycles" }
        return "\(cycles) cycles"
    }

    private func chargeColor(_ charge: Double) -> Color {
        if charge <= 0.1 { return .red }
        if charge <= 0.2 { return .orange }
        return .green
    }

    private func healthColor(_ health: Int?) -> Color {
        guard let health else { return .secondary }
        if health >= 80 { return .green }
        if health >= 60 { return .orange }
        return .red
    }
}

/// The charge as a ring with the percentage in the middle (and a bolt while on power).
private struct BatteryRing: View {
    let fraction: Double
    let color: Color
    let label: String
    let isCharging: Bool

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.10), lineWidth: 6)
                .padding(3)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(color.gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(3)
            VStack(spacing: 0) {
                if isCharging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(color)
                }
                Text(label)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        }
        .frame(width: 64, height: 64)
        .animation(PKMotion.shift, value: fraction)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery")
        .accessibilityValue(label)
    }
}
