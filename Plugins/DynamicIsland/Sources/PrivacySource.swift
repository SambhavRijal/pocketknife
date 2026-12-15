import CoreAudio
import CoreMediaIO
import Foundation
import Observation

/// A dot while any app uses the microphone or a camera, from CoreAudio and CoreMediaIO
/// "is running somewhere" listeners. No polling, no permission.
@Observable
@MainActor
final class PrivacySource: IslandSource {
    static let shared = PrivacySource()

    let name = "Microphone & camera"
    private(set) var status: SourceStatus = .off
    private(set) var micInUse = false
    private(set) var cameraInUse = false

    @ObservationIgnored private var inputDevice: AudioObjectID = 0
    @ObservationIgnored private var defaultInputListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var micListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var cameraListeners: [(CMIOObjectID, CMIOObjectPropertyListenerBlock)] = []

    private init() {}

    func start() {
        guard status == .off else { return }
        var address = AudioHUDSource.address(kAudioHardwarePropertyDefaultInputDevice)
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { PrivacySource.shared.bindMicrophone() }
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        defaultInputListener = listener
        bindMicrophone()
        bindCameras()
        status = .running
    }

    func stop() {
        guard status != .off else { return }
        unbindMicrophone()
        if let defaultInputListener {
            var address = AudioHUDSource.address(kAudioHardwarePropertyDefaultInputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, defaultInputListener)
        }
        defaultInputListener = nil
        for (device, block) in cameraListeners {
            var address = Self.cameraRunningAddress
            CMIOObjectRemovePropertyListenerBlock(device, &address, .main, block)
        }
        cameraListeners = []
        micInUse = false
        cameraInUse = false
        status = .off
        IslandCenter.shared.end(kind: .microphone)
        IslandCenter.shared.end(kind: .camera)
    }

    // MARK: - Microphone

    private func bindMicrophone() {
        unbindMicrophone()
        var address = AudioHUDSource.address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        inputDevice = id
        guard id != 0 else { return }
        var running = AudioHUDSource.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { PrivacySource.shared.updateMicrophone() }
        }
        AudioObjectAddPropertyListenerBlock(id, &running, .main, listener)
        micListener = listener
        updateMicrophone()
    }

    private func unbindMicrophone() {
        if let micListener, inputDevice != 0 {
            var running = AudioHUDSource.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
            AudioObjectRemovePropertyListenerBlock(inputDevice, &running, .main, micListener)
        }
        micListener = nil
        inputDevice = 0
    }

    private func updateMicrophone() {
        var address = AudioHUDSource.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(inputDevice, &address, 0, nil, &size, &value)
        let inUse = value != 0
        guard inUse != micInUse else { return }
        micInUse = inUse
        if inUse {
            IslandCenter.shared.show(IslandActivity(
                kind: .microphone, leading: .dot(.orange), trailing: .symbol("mic.fill", .orange),
                title: "Microphone in use"))
        } else {
            IslandCenter.shared.end(kind: .microphone)
        }
    }

    // MARK: - Camera

    private static var cameraRunningAddress: CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func cameraDevices() -> [CMIOObjectID] {
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices)
        return devices
    }

    private func bindCameras() {
        for device in Self.cameraDevices() {
            var address = Self.cameraRunningAddress
            let block: CMIOObjectPropertyListenerBlock = { _, _ in
                MainActor.assumeIsolated { PrivacySource.shared.updateCamera() }
            }
            if CMIOObjectAddPropertyListenerBlock(device, &address, .main, block) == 0 {
                cameraListeners.append((device, block))
            }
        }
        updateCamera()
    }

    private func updateCamera() {
        let inUse = cameraListeners.contains { listener in
            let device = listener.0
            var address = Self.cameraRunningAddress
            var value = UInt32(0)
            var used: UInt32 = 0
            CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value)
            return value != 0
        }
        guard inUse != cameraInUse else { return }
        cameraInUse = inUse
        if inUse {
            IslandCenter.shared.show(IslandActivity(
                kind: .camera, leading: .dot(.green), trailing: .symbol("video.fill", .green),
                title: "Camera in use"))
        } else {
            IslandCenter.shared.end(kind: .camera)
        }
    }
}
