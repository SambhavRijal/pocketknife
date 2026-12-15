import Foundation
import IOKit.ps
import Observation

/// Charging and low battery, from IOKit power notifications (pushed by the system, no polling).
@Observable
@MainActor
final class PowerSource: IslandSource {
    static let shared = PowerSource()

    struct BatteryState: Equatable {
        var fraction: Double
        var isCharging: Bool
        var onAC: Bool
        /// Minutes; nil while macOS is still estimating.
        var minutesToFull: Int?
        var minutesToEmpty: Int?
        var adapterWatts: Int?
    }

    let name = "Battery"
    private(set) var status: SourceStatus = .off
    private(set) var state: BatteryState?

    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var lowShown = false

    private init() {}

    func start() {
        guard runLoopSource == nil else { return }
        guard let initial = Self.read() else {
            status = .unavailable("This Mac has no battery")
            return
        }
        state = initial
        let callback: IOPowerSourceCallbackType = { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { PowerSource.shared.refresh() }
            }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = source
        }
        status = .running
        checkLowBattery(initial)
    }

    func stop() {
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode) }
        runLoopSource = nil
        status = .off
        lowShown = false
        IslandCenter.shared.end(kind: .charging)
        IslandCenter.shared.end(kind: .lowBattery)
    }

    private func refresh() {
        guard let new = Self.read() else { return }
        let old = state
        state = new
        let settings = IslandSettings.shared

        if let old, !old.onAC, new.onAC, settings.config.battery.chargingAnimation {
            IslandCenter.shared.show(chargingActivity(new))
        } else if let old, old.onAC, !new.onAC {
            IslandCenter.shared.end(kind: .charging)
        } else if IslandCenter.shared.activities[ActivityKind.charging.rawValue] != nil {
            IslandCenter.shared.update(id: ActivityKind.charging.rawValue) { $0 = chargingActivity(new) }
        }
        checkLowBattery(new)
    }

    private func chargingActivity(_ state: BatteryState) -> IslandActivity {
        var details: [String] = []
        if IslandSettings.shared.config.battery.showWattsAndTime {
            if let watts = state.adapterWatts { details.append("\(watts) W adapter") }
            if let minutes = state.minutesToFull, minutes > 0 {
                details.append("full in \(minutes / 60 > 0 ? "\(minutes / 60) h " : "")\(minutes % 60) min")
            }
        }
        return IslandActivity(
            kind: .charging, leading: .symbol("bolt.fill", .green),
            trailing: .battery(state.fraction, true),
            title: state.isCharging ? "Charging" : "Connected to power",
            subtitle: details.isEmpty ? nil : details.joined(separator: " · "))
    }

    private func checkLowBattery(_ state: BatteryState) {
        let threshold = IslandSettings.shared.config.battery.lowThreshold / 100
        if !state.onAC, state.fraction <= threshold {
            guard !lowShown else {
                IslandCenter.shared.update(id: ActivityKind.lowBattery.rawValue) {
                    $0.trailing = .battery(state.fraction, false)
                }
                return
            }
            lowShown = true
            var subtitle = "Plug in soon"
            if let minutes = state.minutesToEmpty, minutes > 0 { subtitle = "About \(minutes) min left" }
            IslandCenter.shared.show(IslandActivity(
                kind: .lowBattery, leading: .symbol("battery.25percent", .red),
                trailing: .battery(state.fraction, false),
                title: "Low Battery", subtitle: subtitle, isTransient: false, isCritical: true))
        } else if state.onAC || state.fraction > threshold + 0.02 {
            if lowShown { IslandCenter.shared.end(kind: .lowBattery) }
            lowShown = false
        }
    }

    static func read() -> BatteryState? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            let onAC = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let toFull = description[kIOPSTimeToFullChargeKey] as? Int
            let toEmpty = description[kIOPSTimeToEmptyKey] as? Int
            var watts: Int?
            if onAC, let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
                watts = adapter[kIOPSPowerAdapterWattsKey] as? Int
            }
            return BatteryState(
                fraction: Double(current) / Double(max),
                isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
                onAC: onAC,
                minutesToFull: (toFull ?? -1) >= 0 ? toFull : nil,
                minutesToEmpty: (toEmpty ?? -1) >= 0 ? toEmpty : nil,
                adapterWatts: watts)
        }
        return nil
    }
}
