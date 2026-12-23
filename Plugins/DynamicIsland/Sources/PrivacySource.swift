import CoreAudio
import CoreMediaIO
import Foundation
import Observation

/// Knows when any app uses a microphone or a camera, from CoreAudio and CoreMediaIO listeners.
/// No polling, no permission, and it never opens a camera or microphone itself.
///
/// It feeds two things: the small dots (`micInUse`, `cameraInUse`, on every island) and the
/// microphone and camera activities, which only show when switched on. Every camera and every real
/// microphone counts, built in, plugged in or an iPhone, and so do ones connected later.
@Observable
@MainActor
final class PrivacySource: IslandSource {
    static let shared = PrivacySource()

    let name = "Microphone & camera"
    private(set) var status: SourceStatus = .off
    private(set) var micInUse = false
    private(set) var cameraInUse = false

    /// What a listener was added to, so exactly that can be removed again.
    private struct AudioListener {
        let object: AudioObjectID
        let address: AudioObjectPropertyAddress
        let proc: AudioObjectPropertyListenerProc
    }

    @ObservationIgnored private var micListeners: [AudioListener] = []
    /// Devices that only record: running means recording.
    @ObservationIgnored private var microphones: [AudioObjectID] = []
    /// Devices that also play (most audio interfaces): running may just mean music.
    @ObservationIgnored private var combinedDevices: [AudioObjectID] = []
    @ObservationIgnored private var cameras: [CMIOObjectID] = []

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let cameraSystem = CMIOObjectID(kCMIOObjectSystemObject)

    private init() {}

    func start() {
        guard status == .off else {
            publish() // one of the activities may have been switched on just now
            return
        }
        status = .running
        listenForDevices(true)
        bindMicrophones()
        bindCameras()
    }

    func stop() {
        guard status != .off else { return }
        listenForDevices(false)
        unbindMicrophones()
        unbindCameras()
        micInUse = false
        cameraInUse = false
        status = .off
        IslandCenter.shared.end(kind: .microphone)
        IslandCenter.shared.end(kind: .camera)
    }

    /// Devices coming and going.
    private func listenForDevices(_ on: Bool) {
        var audio = AudioHUDSource.address(kAudioHardwarePropertyDevices)
        var video = Self.cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        if on {
            AudioObjectAddPropertyListener(Self.system, &audio, microphonesChanged, nil)
            CMIOObjectAddPropertyListener(Self.cameraSystem, &video, camerasChanged, nil)
        } else {
            AudioObjectRemovePropertyListener(Self.system, &audio, microphonesChanged, nil)
            CMIOObjectRemovePropertyListener(Self.cameraSystem, &video, camerasChanged, nil)
        }
    }

    // MARK: - Microphone

    fileprivate func bindMicrophones() {
        unbindMicrophones()
        guard status == .running else { return }
        let running = AudioHUDSource.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        for device in Self.objects(Self.system, AudioHUDSource.address(kAudioHardwarePropertyDevices)) {
            guard Self.hasStreams(device, kAudioObjectPropertyScopeInput) else { continue }
            // Virtual and grouped devices aren't microphones; the real one behind them reports itself.
            let transport = Self.number(device, AudioHUDSource.address(kAudioDevicePropertyTransportType)) ?? 0
            guard transport != kAudioDeviceTransportTypeVirtual, transport != kAudioDeviceTransportTypeAggregate else { continue }
            if Self.hasStreams(device, kAudioObjectPropertyScopeOutput) {
                combinedDevices.append(device)
            } else {
                microphones.append(device)
            }
            listen(device, running, microphoneStateChanged)
        }
        // For a device that also plays, the apps themselves say whether they're recording.
        if !combinedDevices.isEmpty {
            let list = AudioHUDSource.address(kAudioHardwarePropertyProcessObjectList)
            listen(Self.system, list, microphonesChanged)
            for process in Self.objects(Self.system, list) {
                listen(process, AudioHUDSource.address(kAudioProcessPropertyIsRunningInput), microphoneStateChanged)
                listen(process, AudioHUDSource.address(kAudioProcessPropertyIsRunning), microphoneStateChanged)
                listen(process, AudioHUDSource.address(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput),
                       microphoneStateChanged)
            }
        }
        updateMicrophone()
    }

    private func listen(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress,
                        _ proc: @escaping AudioObjectPropertyListenerProc) {
        var copy = address
        guard AudioObjectAddPropertyListener(object, &copy, proc, nil) == noErr else { return }
        micListeners.append(AudioListener(object: object, address: address, proc: proc))
    }

    private func unbindMicrophones() {
        for listener in micListeners {
            var address = listener.address
            AudioObjectRemovePropertyListener(listener.object, &address, listener.proc, nil)
        }
        micListeners = []
        microphones = []
        combinedDevices = []
    }

    fileprivate func updateMicrophone() {
        guard status == .running else { return }
        let inUse = microphones.contains { Self.isRunning($0) }
            || (combinedDevices.contains { Self.isRunning($0) } && Self.someAppIsRecording())
        if inUse != micInUse { micInUse = inUse }
        publish()
    }

    private static func isRunning(_ device: AudioObjectID) -> Bool {
        (number(device, AudioHUDSource.address(kAudioDevicePropertyDeviceIsRunningSomewhere)) ?? 0) != 0
    }

    /// Whether any other app has audio input running. If macOS won't say, assume it does: a dot too
    /// many is better than a missing one.
    private static func someAppIsRecording() -> Bool {
        let processes = objects(system, AudioHUDSource.address(kAudioHardwarePropertyProcessObjectList))
        guard !processes.isEmpty else { return true }
        let me = UInt32(getpid())
        for process in processes {
            let recording = number(process, AudioHUDSource.address(kAudioProcessPropertyIsRunningInput)) ?? 0
            let pid = number(process, AudioHUDSource.address(kAudioProcessPropertyPID)) ?? 0
            if recording != 0, pid != me { return true }
        }
        return false
    }

    // MARK: - CoreAudio helpers

    private static func objects(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var address = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// A 32-bit value (all the ones read here are: flags, codes and process ids).
    private static func number(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> UInt32? {
        var address = address
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func hasStreams(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioHUDSource.address(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    // MARK: - Camera

    private static func cameraAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector,
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static var cameraRunningAddress: CMIOObjectPropertyAddress {
        cameraAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
    }

    private static func cameraDevices() -> [CMIOObjectID] {
        var address = cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(cameraSystem, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(cameraSystem, &address, 0, nil, size, &used, &devices) == noErr else { return [] }
        return Array(devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    fileprivate func bindCameras() {
        unbindCameras()
        guard status == .running else { return }
        cameras = Self.cameraDevices()
        for camera in cameras {
            var address = Self.cameraRunningAddress
            CMIOObjectAddPropertyListener(camera, &address, cameraStateChanged, nil)
        }
        updateCamera()
    }

    private func unbindCameras() {
        for camera in cameras {
            var address = Self.cameraRunningAddress
            CMIOObjectRemovePropertyListener(camera, &address, cameraStateChanged, nil)
        }
        cameras = []
    }

    fileprivate func updateCamera() {
        guard status == .running else { return }
        var inUse = false
        for camera in cameras {
            var address = Self.cameraRunningAddress
            var value = UInt32(0)
            var used: UInt32 = 0
            let result = CMIOObjectGetPropertyData(camera, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value)
            if result == noErr, value != 0 { inUse = true }
        }
        if inUse != cameraInUse { cameraInUse = inUse }
        publish()
    }

    // MARK: - Activities

    /// Matches the two activities to the state. The center ignores a kind that's switched off.
    private func publish() {
        show(micInUse, .microphone, "Microphone in use", .dot(.orange), .symbol("mic.fill", .orange))
        show(cameraInUse, .camera, "Camera in use", .dot(.green), .symbol("video.fill", .green))
    }

    private func show(_ inUse: Bool, _ kind: ActivityKind, _ title: String, _ leading: IslandGlyph, _ trailing: IslandGlyph) {
        let isShown = IslandCenter.shared.activities[kind.rawValue] != nil
        if inUse, !isShown {
            IslandCenter.shared.show(IslandActivity(kind: kind, leading: leading, trailing: trailing, title: title))
        } else if !inUse, isShown {
            IslandCenter.shared.end(kind: kind)
        }
    }
}

// The C callbacks. CoreAudio and CoreMediaIO may call them on threads of their own, so each one only
// hops to the main thread. They're plain functions, not blocks: Swift can wrap a closure in a new block
// on every call, and then the listener that was added can't be found again to remove it.

private let microphonesChanged: AudioObjectPropertyListenerProc = { _, _, _, _ in
    DispatchQueue.main.async { MainActor.assumeIsolated { PrivacySource.shared.bindMicrophones() } }
    return noErr
}

private let microphoneStateChanged: AudioObjectPropertyListenerProc = { _, _, _, _ in
    DispatchQueue.main.async { MainActor.assumeIsolated { PrivacySource.shared.updateMicrophone() } }
    return noErr
}

private let camerasChanged: CMIOObjectPropertyListenerProc = { _, _, _, _ in
    DispatchQueue.main.async { MainActor.assumeIsolated { PrivacySource.shared.bindCameras() } }
    return noErr
}

private let cameraStateChanged: CMIOObjectPropertyListenerProc = { _, _, _, _ in
    DispatchQueue.main.async { MainActor.assumeIsolated { PrivacySource.shared.updateCamera() } }
    return noErr
}
