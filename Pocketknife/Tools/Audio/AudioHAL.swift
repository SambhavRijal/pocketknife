import AudioToolbox
import CoreAudio
import Foundation
import PocketknifeKit

// Thin Swift wrappers over the Core Audio HAL property API (AudioObjectGetPropertyData & co),
// a property-listener handle, and the `AudioDevice` value the Audio tab shows.

/// Output or input side of a device.
enum AudioScope: String, CaseIterable, Identifiable {
    case output
    case input

    var id: String { rawValue }

    var caScope: AudioObjectPropertyScope {
        self == .output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
    }

    /// The system-object property holding the default device for this side.
    var defaultDeviceSelector: AudioObjectPropertySelector {
        self == .output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice
    }
}

/// Small helpers for reading and writing HAL object properties.
enum AudioHAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(object, &address)
    }

    static func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(object, &address),
              AudioObjectIsPropertySettable(object, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }

    /// Size in bytes of a property's value (0 if missing).
    static func dataSize(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> UInt32 {
        var address = address
        var size: UInt32 = 0
        guard AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return 0 }
        return size
    }

    /// Reads a plain-value property (UInt32, Float32, pid_t, AudioStreamBasicDescription…).
    static func get<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, initial: T) -> T? {
        var address = address
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        return status == noErr ? value : nil
    }

    /// Writes a plain-value property.
    @discardableResult
    static func set<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> OSStatus {
        var address = address
        var value = value
        return withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), pointer)
        }
    }

    /// Reads a CFString property (names, UIDs, bundle IDs).
    static func string(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> String? {
        var address = address
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &ref) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let ref else { return nil }
        return ref.takeRetainedValue() as String
    }

    /// Reads a property holding an array of object IDs (device list, stream list, process list).
    static func objectIDs(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var address = address
        var size: UInt32 = 0
        guard AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func defaultDevice(_ scope: AudioScope) -> AudioObjectID {
        get(system, address(scope.defaultDeviceSelector), initial: AudioObjectID(0)) ?? 0
    }

    static func deviceUID(_ device: AudioObjectID) -> String? {
        guard device != 0 else { return nil }
        return string(device, address(kAudioDevicePropertyDeviceUID))
    }
}

/// A registered HAL property listener; call `remove()` to unregister.
/// The handler runs on the main thread.
final class AudioPropertyListener {
    let object: AudioObjectID
    private let address: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock
    private var isRegistered = true

    init?(object: AudioObjectID, address: AudioObjectPropertyAddress, handler: @escaping @MainActor () -> Void) {
        self.object = object
        self.address = address
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { handler() }
        }
        self.block = block
        var address = address
        guard AudioObjectHasProperty(object, &address),
              AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block) == noErr else {
            return nil
        }
    }

    func remove() {
        guard isRegistered else { return }
        isRegistered = false
        var address = address
        AudioObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.main, block)
    }
}

/// An audio device as listed in the Audio tab.
struct AudioDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32
    let hasOutput: Bool
    let hasInput: Bool
    /// Built-in output currently routed to the headphone jack.
    let headphonesPlugged: Bool

    /// Reads a device's details; nil for hidden devices and devices without a UID.
    static func load(_ id: AudioObjectID) -> AudioDevice? {
        guard let uid = AudioHAL.deviceUID(id) else { return nil }
        if (AudioHAL.get(id, AudioHAL.address(kAudioDevicePropertyIsHidden), initial: UInt32(0)) ?? 0) != 0 {
            return nil
        }
        let streams = { (scope: AudioObjectPropertyScope) in
            AudioHAL.dataSize(id, AudioHAL.address(kAudioDevicePropertyStreams, scope)) > 0
        }
        let dataSource = AudioHAL.get(id, AudioHAL.address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput),
                                      initial: UInt32(0))
        return AudioDevice(
            id: id,
            uid: uid,
            name: AudioHAL.string(id, AudioHAL.address(kAudioObjectPropertyName)) ?? "Unknown Device",
            transport: AudioHAL.get(id, AudioHAL.address(kAudioDevicePropertyTransportType), initial: UInt32(0)) ?? 0,
            hasOutput: streams(kAudioObjectPropertyScopeOutput),
            hasInput: streams(kAudioObjectPropertyScopeInput),
            headphonesPlugged: dataSource == 0x6864_706E // 'hdpn'
        )
    }

    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// "Built-in", "Bluetooth", "HDMI"… for the subtitle under the device name.
    var transportName: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "Built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeAirPlay: return "AirPlay"
        case kAudioDeviceTransportTypeThunderbolt: return "Thunderbolt"
        case kAudioDeviceTransportTypeVirtual: return "Virtual"
        case kAudioDeviceTransportTypeAggregate: return "Aggregate"
        default: return "External"
        }
    }
}
