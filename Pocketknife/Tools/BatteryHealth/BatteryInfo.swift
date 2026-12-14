import Foundation
import IOKit
import PocketknifeKit

/// A snapshot of the battery, read from `AppleSmartBattery` in the IORegistry.
struct BatteryInfo {
    var cycleCount: Int?
    /// mAh the battery held when new.
    var designCapacity: Int?
    /// mAh the battery holds now when full.
    var maxCapacity: Int?
    var chargePercent: Int?
    /// mAh left right now.
    var remainingCapacity: Int?
    /// Cycles the battery is rated for (e.g. 1000).
    var designCycleCount: Int?
    var temperatureCelsius: Double?
    var voltage: Double?
    var isCharging = false
    var isPluggedIn = false
    var isFullyCharged = false
    var adapterWatts: Int?
    /// Amps flowing into (+) or out of (−) the battery right now.
    var amperage: Double?
    /// Whole-Mac power draw in watts (Apple Silicon telemetry), if reported.
    var systemWatts: Double?
    /// Watts arriving from the charger right now (Apple Silicon telemetry), if reported.
    var adapterInputWatts: Double?
    var timeRemainingMinutes: Int?

    /// Watts into (+) or out of (−) the battery.
    var batteryWatts: Double? {
        guard let amperage, let voltage else { return nil }
        return amperage * voltage
    }

    var healthPercent: Int? {
        guard let design = designCapacity, let max = maxCapacity, design > 0 else { return nil }
        return Int((Double(max) / Double(design) * 100).rounded())
    }

    /// Mirrors System Settings' rule of thumb: below 80% Apple recommends service.
    var condition: String {
        guard let health = healthPercent else { return "Unknown" }
        return health >= 80 ? "Normal" : "Service Recommended"
    }

    var chargingState: String {
        if isPluggedIn && isFullyCharged { return "Fully charged" }
        if isCharging { return "Charging" }
        if isPluggedIn { return "Not charging" }
        return "On battery"
    }

    /// Returns `nil` on Macs without a battery.
    static func read() -> BatteryInfo? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let properties = unmanaged?.takeRetainedValue(),
              let dict = properties as NSDictionary as? [String: Any]
        else { return nil }

        // Newer macOS versions move most numbers into a nested "BatteryData" dictionary,
        // so look at the top level first, then there.
        let batteryData = dict["BatteryData"] as? [String: Any] ?? [:]
        func number(_ key: String) -> NSNumber? {
            (dict[key] as? NSNumber) ?? (batteryData[key] as? NSNumber)
        }
        func int(_ key: String) -> Int? {
            guard let value = number(key)?.intValue, value > 0 else { return nil }
            return value
        }
        func bool(_ key: String) -> Bool { number(key)?.boolValue ?? false }

        if dict["BatteryInstalled"] != nil && !bool("BatteryInstalled") { return nil }

        var info = BatteryInfo()
        info.cycleCount = int("CycleCount")
        info.designCycleCount = int("DesignCycleCount9C") ?? int("DesignCycleCount")
        info.designCapacity = int("DesignCapacity")

        // Apple Silicon reports MaxCapacity as a percentage (100). The mAh value that
        // matches System Settings' "Maximum Capacity" is NominalChargeCapacity; older
        // releases expose AppleRawMaxCapacity, and Intel reports mAh in MaxCapacity.
        let maxCapacityKey = int("MaxCapacity")
        info.maxCapacity = int("NominalChargeCapacity")
            ?? int("AppleRawMaxCapacity")
            ?? int("FullChargeCapacity")
            ?? maxCapacityKey.flatMap { $0 > 100 ? $0 : nil }
        info.remainingCapacity = int("AppleRawCurrentCapacity") ?? int("RemainingCapacity")

        if let current = int("CurrentCapacity"), let max = maxCapacityKey, max > 0 {
            info.chargePercent = max == 100 ? current : Int((Double(current) / Double(max) * 100).rounded())
        }

        // Reported in 0.01 °C; not exposed at all on some recent macOS versions.
        info.temperatureCelsius = (int("Temperature") ?? int("VirtualTemperature")).map { Double($0) / 100 }
        info.voltage = int("Voltage").map { Double($0) / 1000 }              // reported in mV
        info.isCharging = bool("IsCharging")
        info.isPluggedIn = bool("ExternalConnected")
        info.isFullyCharged = bool("FullyCharged")

        // Signed mA; some releases store it as an unsigned two's-complement value.
        if let raw = number("InstantAmperage") ?? number("Amperage") {
            info.amperage = Double(raw.int64Value) / 1000
        }
        if let telemetry = dict["PowerTelemetryData"] as? [String: Any] {
            if let load = (telemetry["SystemLoad"] as? NSNumber)?.doubleValue, load > 0 {
                info.systemWatts = load / 1000
            }
            if let input = (telemetry["SystemPowerIn"] as? NSNumber)?.doubleValue, input > 0 {
                info.adapterInputWatts = input / 1000
            }
        }
        if let minutes = int("TimeRemaining"), minutes < 65535 {
            info.timeRemainingMinutes = minutes
        }

        if info.isPluggedIn, let adapter = dict["AdapterDetails"] as? [String: Any] {
            info.adapterWatts = (adapter["Watts"] as? NSNumber)?.intValue
        }
        return info
    }
}
