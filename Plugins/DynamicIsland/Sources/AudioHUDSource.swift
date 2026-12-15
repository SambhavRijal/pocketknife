import CoreAudio
import Foundation
import Observation

/// Shows the volume HUD whenever the output volume or mute changes, by listening to CoreAudio
/// (no polling, no permission). Also lists and switches output devices for Now Playing.
@Observable
@MainActor
final class AudioHUDSource: IslandSource {
    static let shared = AudioHUDSource()

    let name = "Volume"
    private(set) var status: SourceStatus = .off

    @ObservationIgnored private var device: AudioObjectID = 0
    @ObservationIgnored private var deviceListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var volumeListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var boundAddresses: [AudioObjectPropertyAddress] = []
    @ObservationIgnored private var lastShown: (Float, Bool)?

    private init() {}

    func start() {
        guard status == .off else { return }
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { AudioHUDSource.shared.bindDefaultDevice() }
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        deviceListener = listener
        bindDefaultDevice()
        status = .running
    }

    func stop() {
        guard status != .off else { return }
        unbindDevice()
        if let deviceListener {
            var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, deviceListener)
        }
        deviceListener = nil
        status = .off
        IslandCenter.shared.end(kind: .volumeHUD)
    }

    private func bindDefaultDevice() {
        unbindDevice()
        device = Self.defaultOutput()
        guard device != 0 else { return }
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { AudioHUDSource.shared.volumeChanged() }
        }
        volumeListener = listener
        for element in [kAudioObjectPropertyElementMain, 1, 2] as [AudioObjectPropertyElement] {
            for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
                var address = Self.address(selector, scope: kAudioDevicePropertyScopeOutput, element: element)
                if AudioObjectHasProperty(device, &address) {
                    AudioObjectAddPropertyListenerBlock(device, &address, .main, listener)
                    boundAddresses.append(address)
                }
            }
        }
        lastShown = (Self.volume(device), Self.isMuted(device))
    }

    private func unbindDevice() {
        if let volumeListener {
            for var address in boundAddresses {
                AudioObjectRemovePropertyListenerBlock(device, &address, .main, volumeListener)
            }
        }
        boundAddresses = []
        volumeListener = nil
        device = 0
    }

    private func volumeChanged() {
        let level = Self.volume(device), muted = Self.isMuted(device)
        if let lastShown, abs(lastShown.0 - level) < 0.001, lastShown.1 == muted { return }
        lastShown = (level, muted)
        showHUD(level: Double(level), muted: muted)
    }

    func showHUD(level: Double, muted: Bool) {
        let symbol: String = muted || level <= 0.001 ? "speaker.slash.fill"
            : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        IslandCenter.shared.show(IslandActivity(
            kind: .volumeHUD, leading: .symbol(symbol, .white),
            trailing: .bar(muted ? 0 : level, .white),
            title: muted ? "Muted" : "Volume \(Int((level * 100).rounded()))%"))
    }

    // MARK: - CoreAudio helpers

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func defaultOutput() -> AudioObjectID {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return id
    }

    static func volume(_ device: AudioObjectID) -> Float {
        for element in [kAudioObjectPropertyElementMain, 1] as [AudioObjectPropertyElement] {
            var address = Self.address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: element)
            guard AudioObjectHasProperty(device, &address) else { continue }
            var value = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr { return value }
        }
        return 0
    }

    static func isMuted(_ device: AudioObjectID) -> Bool {
        var address = Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        return value != 0
    }

    /// Sets the default output's volume (0…1), on whichever controls it has.
    static func setVolume(_ level: Float) {
        let device = defaultOutput()
        var value = max(0, min(1, level))
        var didSet = false
        for element in [kAudioObjectPropertyElementMain, 1, 2] as [AudioObjectPropertyElement] {
            var address = Self.address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: element)
            var settable = DarwinBoolean(false)
            guard AudioObjectHasProperty(device, &address),
                  AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { continue }
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
            didSet = true
            if element == kAudioObjectPropertyElementMain { break }
        }
        if didSet, value > 0, isMuted(device) { setMuted(false) }
    }

    static func setMuted(_ muted: Bool) {
        let device = defaultOutput()
        var address = Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &address) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    struct OutputDevice: Identifiable {
        let id: AudioObjectID
        let name: String
        let isDefault: Bool
    }

    static func outputDevices() -> [OutputDevice] {
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids)
        let current = defaultOutput()
        return ids.compactMap { id in
            var streams = Self.address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            var nameAddress = Self.address(kAudioObjectPropertyName)
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &nameAddress, 0, nil, &nameSize, &name) == noErr,
                  let cfName = name?.takeRetainedValue() else { return nil }
            return OutputDevice(id: id, name: cfName as String, isDefault: id == current)
        }
    }

    static func setDefaultOutput(_ id: AudioObjectID) {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = id
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                   UInt32(MemoryLayout<AudioObjectID>.size), &device)
    }
}
