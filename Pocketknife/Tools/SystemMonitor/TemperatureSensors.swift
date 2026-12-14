import Foundation
import PocketknifeKit

/// Reads temperature sensors through IOKit's HID event system.
///
/// macOS has no public API for CPU temperatures. This uses the same (undocumented)
/// IOHIDEventSystemClient functions as tools like Stats, loaded at runtime with dlsym so
/// nothing breaks at build or launch time if Apple removes them. If anything is missing,
/// `read()` returns nil and the UI shows macOS's official thermal state instead.
final class TemperatureSensors {
    struct Reading {
        /// Average of the CPU/SoC die sensors.
        let cpu: Double?
        /// Hottest CPU/SoC die sensor.
        let cpuMax: Double?
        let battery: Double?
        /// SSD (NAND) sensors, when reported.
        var ssd: Double? = nil
    }

    private typealias ClientCreate = @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?
    private typealias SetMatching = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> Int32
    private typealias CopyServices = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
    private typealias CopyProperty = @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> UnsafeMutableRawPointer?
    private typealias CopyEvent = @convention(c) (UnsafeRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    private typealias GetFloatValue = @convention(c) (UnsafeRawPointer, Int32) -> Double

    private static let temperatureEventType: Int64 = 15 // kIOHIDEventTypeTemperature
    private static let temperatureField = Int32(15 << 16)

    private var client: UnsafeMutableRawPointer?
    private var copyServices: CopyServices?
    private var copyProperty: CopyProperty?
    private var copyEvent: CopyEvent?
    private var getFloatValue: GetFloatValue?

    init() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let createSymbol = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let matchingSymbol = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let servicesSymbol = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let propertySymbol = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let eventSymbol = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let floatSymbol = dlsym(handle, "IOHIDEventGetFloatValue")
        else { return }

        let create = unsafeBitCast(createSymbol, to: ClientCreate.self)
        let setMatching = unsafeBitCast(matchingSymbol, to: SetMatching.self)
        guard let client = create(nil) else { return }

        // Apple's vendor-defined temperature sensors.
        let matching = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5] as CFDictionary
        _ = setMatching(client, Unmanaged.passUnretained(matching).toOpaque())

        self.client = client
        copyServices = unsafeBitCast(servicesSymbol, to: CopyServices.self)
        copyProperty = unsafeBitCast(propertySymbol, to: CopyProperty.self)
        copyEvent = unsafeBitCast(eventSymbol, to: CopyEvent.self)
        getFloatValue = unsafeBitCast(floatSymbol, to: GetFloatValue.self)
    }

    var isAvailable: Bool { client != nil }

    func read() -> Reading? {
        guard let client, let copyServices, let copyProperty, let copyEvent, let getFloatValue,
              let servicesPointer = copyServices(client)
        else { return nil }
        let services = Unmanaged<CFArray>.fromOpaque(servicesPointer).takeRetainedValue()

        let productKey = "Product" as CFString
        var cpuValues: [Double] = []
        var batteryValues: [Double] = []
        var ssdValues: [Double] = []

        for index in 0..<CFArrayGetCount(services) {
            guard let service = CFArrayGetValueAtIndex(services, index) else { continue }

            var name = ""
            if let namePointer = copyProperty(service, Unmanaged.passUnretained(productKey).toOpaque()) {
                name = (Unmanaged<AnyObject>.fromOpaque(namePointer).takeRetainedValue() as? String) ?? ""
            }
            guard let eventPointer = copyEvent(service, Self.temperatureEventType, 0, 0) else { continue }
            let value = getFloatValue(eventPointer, Self.temperatureField)
            Unmanaged<AnyObject>.fromOpaque(eventPointer).release()

            guard value > 0, value < 130 else { continue }
            let lower = name.lowercased()
            if lower.contains("battery") {
                batteryValues.append(value)
            } else if lower.contains("nand") {
                ssdValues.append(value)
            } else if lower.contains("tdie") || lower.contains("cpu") || lower.contains("soc") || lower.contains("temp sensor") {
                cpuValues.append(value)
            }
        }

        guard !cpuValues.isEmpty || !batteryValues.isEmpty else { return nil }
        return Reading(
            cpu: cpuValues.isEmpty ? nil : cpuValues.reduce(0, +) / Double(cpuValues.count),
            cpuMax: cpuValues.max(),
            battery: batteryValues.isEmpty ? nil : batteryValues.reduce(0, +) / Double(batteryValues.count),
            ssd: ssdValues.max()
        )
    }
}
