import AudioToolbox
import CoreAudio
import Foundation
import Observation
import PocketknifeKit

/// Output and input devices, the default of each, and the default devices' volume and mute.
/// Listens to Core Audio so plugging in headphones, switching in Control Center or pressing
/// the volume keys shows up live.
@Observable
@MainActor
final class AudioDeviceManager {
    static let shared = AudioDeviceManager()

    /// Volume and mute of one side of a device.
    struct VolumeState: Equatable {
        var level: Float
        var isMuted: Bool
        var canSetVolume: Bool
        var canMute: Bool
    }

    private(set) var outputDevices: [AudioDevice] = []
    private(set) var inputDevices: [AudioDevice] = []
    private(set) var defaultOutputID: AudioObjectID = 0
    private(set) var defaultInputID: AudioObjectID = 0
    private(set) var outputVolume: VolumeState?
    private(set) var inputVolume: VolumeState?

    @ObservationIgnored private var systemListeners: [AudioPropertyListener] = []
    @ObservationIgnored private var deviceListeners: [AudioPropertyListener] = []
    @ObservationIgnored private var boundOutputID: AudioObjectID = 0
    @ObservationIgnored private var boundInputID: AudioObjectID = 0
    @ObservationIgnored private var isStarted = false

    private init() {}

    // MARK: Lifecycle

    /// Loads devices and starts listening. Safe to call repeatedly.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        let selectors = [kAudioHardwarePropertyDevices,
                         kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDefaultInputDevice]
        for selector in selectors {
            if let listener = AudioPropertyListener(object: AudioHAL.system, address: AudioHAL.address(selector), handler: { [weak self] in
                self?.reload()
            }) {
                systemListeners.append(listener)
            }
        }
        reload()
    }

    /// Stops listening.
    func stop() {
        systemListeners.forEach { $0.remove() }
        deviceListeners.forEach { $0.remove() }
        systemListeners = []
        deviceListeners = []
        boundOutputID = 0
        boundInputID = 0
        isStarted = false
    }

    // MARK: Reading

    func devices(for scope: AudioScope) -> [AudioDevice] {
        scope == .output ? outputDevices : inputDevices
    }

    func defaultDevice(for scope: AudioScope) -> AudioDevice? {
        let id = scope == .output ? defaultOutputID : defaultInputID
        return devices(for: scope).first { $0.id == id }
    }

    func volume(for scope: AudioScope) -> VolumeState? {
        scope == .output ? outputVolume : inputVolume
    }

    /// Re-reads the device list, defaults and volumes.
    func reload() {
        let devices = AudioHAL.objectIDs(AudioHAL.system, AudioHAL.address(kAudioHardwarePropertyDevices))
            .compactMap(AudioDevice.load)
            // Our own per-app volume routes are private aggregate devices, but this process
            // still sees them; never offer them as a device (picking one would loop audio).
            .filter { !$0.uid.hasPrefix("com.pocketknife.app-volume.") }
        let outputs = devices.filter(\.hasOutput)
        let inputs = devices.filter(\.hasInput)
        if outputs != outputDevices { outputDevices = outputs }
        if inputs != inputDevices { inputDevices = inputs }

        let output = AudioHAL.defaultDevice(.output)
        let input = AudioHAL.defaultDevice(.input)
        if output != defaultOutputID { defaultOutputID = output }
        if input != defaultInputID { defaultInputID = input }

        rebindDeviceListeners()
        reloadVolumes()
    }

    private func reloadVolumes() {
        let output = AudioVolumeControl.state(of: defaultOutputID, scope: .output)
        let input = AudioVolumeControl.state(of: defaultInputID, scope: .input)
        if output != outputVolume { outputVolume = output }
        if input != inputVolume { inputVolume = input }
    }

    /// Watches volume, mute and (for built-in output) the headphone jack on the current defaults.
    private func rebindDeviceListeners() {
        guard defaultOutputID != boundOutputID || defaultInputID != boundInputID else { return }
        deviceListeners.forEach { $0.remove() }
        deviceListeners = []
        boundOutputID = defaultOutputID
        boundInputID = defaultInputID

        for (device, scope) in [(defaultOutputID, AudioScope.output), (defaultInputID, AudioScope.input)] where device != 0 {
            var addresses = AudioVolumeControl.volumeAddresses(device, scope: scope)
            addresses.append(AudioHAL.address(kAudioDevicePropertyMute, scope.caScope))
            for address in addresses {
                if let listener = AudioPropertyListener(object: device, address: address, handler: { [weak self] in
                    self?.reloadVolumes()
                }) {
                    deviceListeners.append(listener)
                }
            }
            if scope == .output,
               let listener = AudioPropertyListener(object: device,
                                                    address: AudioHAL.address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput),
                                                    handler: { [weak self] in self?.reload() }) {
                deviceListeners.append(listener)
            }
        }
    }

    // MARK: Changing

    /// Makes `device` the system default output or input.
    func setDefault(_ device: AudioDevice, scope: AudioScope) {
        let status = AudioHAL.set(AudioHAL.system, AudioHAL.address(scope.defaultDeviceSelector), device.id)
        if status != noErr {
            Toast.shared.show("Couldn't switch device", message: device.name, symbol: "exclamationmark.triangle.fill")
        }
        reload()
    }

    /// Sets the default device's volume (0…1). Raising the output volume also unmutes, like the volume keys.
    func setVolume(_ level: Float, scope: AudioScope) {
        let device = scope == .output ? defaultOutputID : defaultInputID
        guard device != 0 else { return }
        let level = min(max(level, 0), 1)
        for address in AudioVolumeControl.volumeAddresses(device, scope: scope) where AudioHAL.isSettable(device, address) {
            AudioHAL.set(device, address, Float32(level))
        }
        if scope == .output, level > 0, volume(for: scope)?.isMuted == true {
            setMuted(false, scope: scope)
        }
        reloadVolumes()
    }

    func toggleMute(scope: AudioScope) {
        guard let state = volume(for: scope) else { return }
        setMuted(!state.isMuted, scope: scope)
    }

    func setMuted(_ muted: Bool, scope: AudioScope) {
        let device = scope == .output ? defaultOutputID : defaultInputID
        let address = AudioHAL.address(kAudioDevicePropertyMute, scope.caScope)
        guard device != 0, AudioHAL.isSettable(device, address) else { return }
        AudioHAL.set(device, address, UInt32(muted ? 1 : 0))
        reloadVolumes()
    }
}

/// Finds where a device keeps its volume: the virtual main volume most devices offer,
/// else a main-element scalar, else per-channel scalars.
enum AudioVolumeControl {
    static func volumeAddresses(_ device: AudioObjectID, scope: AudioScope) -> [AudioObjectPropertyAddress] {
        let virtual = AudioHAL.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope.caScope)
        if AudioHAL.has(device, virtual) { return [virtual] }
        let main = AudioHAL.address(kAudioDevicePropertyVolumeScalar, scope.caScope, kAudioObjectPropertyElementMain)
        if AudioHAL.has(device, main) { return [main] }
        let channels: [AudioObjectPropertyElement] = [1, 2]
        return channels
            .map { AudioHAL.address(kAudioDevicePropertyVolumeScalar, scope.caScope, $0) }
            .filter { AudioHAL.has(device, $0) }
    }

    static func state(of device: AudioObjectID, scope: AudioScope) -> AudioDeviceManager.VolumeState? {
        guard device != 0 else { return nil }
        let addresses = volumeAddresses(device, scope: scope)
        let level = addresses.first.flatMap { AudioHAL.get(device, $0, initial: Float32(0)) }
        let muteAddress = AudioHAL.address(kAudioDevicePropertyMute, scope.caScope)
        let muted = (AudioHAL.get(device, muteAddress, initial: UInt32(0)) ?? 0) != 0
        return AudioDeviceManager.VolumeState(
            level: level ?? 1,
            isMuted: muted,
            canSetVolume: level != nil && addresses.contains { AudioHAL.isSettable(device, $0) },
            canMute: AudioHAL.isSettable(device, muteAddress)
        )
    }
}
