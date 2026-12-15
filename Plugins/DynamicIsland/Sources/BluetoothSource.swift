import Foundation
import IOBluetooth
import Observation

/// Devices sliding in when they connect (AirPods with each bud's battery where macOS reports
/// it), from IOBluetooth's connect notifications.
@Observable
@MainActor
final class BluetoothSource: NSObject, IslandSource {
    static let shared = BluetoothSource()

    let name = "Bluetooth"
    private(set) var status: SourceStatus = .off

    @ObservationIgnored private var connectNotification: IOBluetoothUserNotification?
    @ObservationIgnored private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    @ObservationIgnored private var startedAt = Date.distantPast

    private override init() { super.init() }

    func start() {
        guard connectNotification == nil else { return }
        // macOS ends the app if it touches Bluetooth without this key in its Info.plist.
        guard Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil else {
            status = .unavailable("Needs a newer Pocketknife (Bluetooth access)")
            return
        }
        startedAt = Date()
        connectNotification = IOBluetoothDevice.register(forConnectNotifications: self,
                                                         selector: #selector(deviceConnected(_:device:)))
        status = .running
    }

    func stop() {
        connectNotification?.unregister()
        connectNotification = nil
        for note in disconnectNotifications.values { note.unregister() }
        disconnectNotifications = [:]
        status = .off
        IslandCenter.shared.end(kind: .bluetooth)
    }

    @objc private func deviceConnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let address = device.addressString ?? UUID().uuidString
        if disconnectNotifications[address] == nil {
            disconnectNotifications[address] = device.register(forDisconnectNotification: self,
                                                               selector: #selector(deviceDisconnected(_:device:)))
        }
        // Registering reports every device already connected; only announce new connections.
        guard Date().timeIntervalSince(startedAt) > 2 else { return }
        announce(device, connected: true)
    }

    @objc private func deviceDisconnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let address = device.addressString ?? ""
        disconnectNotifications[address]?.unregister()
        disconnectNotifications[address] = nil
        announce(device, connected: false)
    }

    private func announce(_ device: IOBluetoothDevice, connected: Bool) {
        let name = device.name ?? "Bluetooth device"
        let options = IslandSettings.shared.config.bluetooth
        if !options.allowedDevices.isEmpty,
           !options.allowedDevices.contains(where: { name.localizedCaseInsensitiveContains($0) }) { return }

        let battery = Self.battery(of: device)
        var subtitle: String?
        var trailing: IslandGlyph = .symbol(connected ? "checkmark.circle.fill" : "xmark.circle.fill",
                                            connected ? .green : .secondary)
        if connected, let battery {
            if options.showEachBud, let left = battery.left, let right = battery.right {
                subtitle = "L \(left)%  ·  R \(right)%" + (battery.caseLevel.map { "  ·  Case \($0)%" } ?? "")
                trailing = .ring(Double(min(left, right)) / 100, .green)
            } else if let single = battery.single ?? battery.left ?? battery.right {
                subtitle = "\(single)%"
                trailing = .ring(Double(single) / 100, single <= 20 ? .red : .green)
            }
        }
        IslandCenter.shared.show(IslandActivity(
            id: "bluetooth", kind: .bluetooth,
            leading: .symbol(Self.symbol(for: device), .white), trailing: trailing,
            title: connected ? name : "\(name) disconnected", subtitle: subtitle))
    }

    struct Battery { var left: Int?; var right: Int?; var caseLevel: Int?; var single: Int? }

    /// macOS keeps these on the device object without a public API; read them only if present.
    private static func battery(of device: IOBluetoothDevice) -> Battery? {
        func level(_ key: String) -> Int? {
            guard device.responds(to: NSSelectorFromString(key)),
                  let value = device.value(forKey: key) as? NSNumber, value.intValue > 0 else { return nil }
            return value.intValue
        }
        let battery = Battery(left: level("batteryPercentLeft"), right: level("batteryPercentRight"),
                              caseLevel: level("batteryPercentCase"), single: level("batteryPercentSingle"))
        if battery.left == nil, battery.right == nil, battery.single == nil { return nil }
        return battery
    }

    private static func symbol(for device: IOBluetoothDevice) -> String {
        let name = (device.name ?? "").lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpodspro" }
        if name.contains("airpods") { return "airpods" }
        if name.contains("beats") { return "beats.headphones" }
        if name.contains("keyboard") { return "keyboard" }
        if name.contains("mouse") { return "magicmouse" }
        if name.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
        switch device.deviceClassMajor {
        case UInt32(kBluetoothDeviceClassMajorAudio): return "headphones"
        case UInt32(kBluetoothDeviceClassMajorPeripheral): return "keyboard"
        case UInt32(kBluetoothDeviceClassMajorPhone): return "iphone"
        default: return "dot.radiowaves.left.and.right"
        }
    }
}
