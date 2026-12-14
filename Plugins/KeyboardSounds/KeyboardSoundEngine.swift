import AppKit
import ApplicationServices
import AudioToolbox
import AVFoundation
import CoreAudio
import CoreGraphics
import KeyboardShortcuts
import Observation
import os
import PocketknifeKit

extension KeyboardShortcuts.Name {
    static let keyboardSounds = Self("keyboardSounds")
}

/// Real-time mechanical keyboard sound engine.
///
/// Latency path (a few ms from key to speaker on built-in or wired output):
/// 1. A `CGEventTap` runs on its own `.userInteractive` thread, so main-thread UI work never
///    delays a keystroke.
/// 2. Keystrokes go straight into `RealTimeKeyVoiceMixer` (an `os_unfair_lock` held for well under
///    a microsecond). No main-actor hops or CoreAudio calls happen on the way.
/// 3. An `AVAudioSourceNode` mixes voices on CoreAudio's render thread from clips that were decoded,
///    resampled to the hardware rate, loudness-matched and de-clicked when the pack loaded.
/// 4. A 4-band IIR EQ shapes Bass / Body / Presence / Air; an optional small reverb adds the room.
///    "Low-latency output" asks the device for a 128-frame I/O buffer.
@Observable
@MainActor
final class KeyboardSoundEngine {
    static let shared = KeyboardSoundEngine()

    /// Factory values, also used by the "Restore Defaults" button.
    enum Defaults {
        static let volume = 0.85
        static let pitch = 0.0
        static let eqPreset = KeyboardSoundEQPreset.deepThock
        static let room = KeyboardRoom.off
        static let roomAmount = 0.4
        static let keyUpEnabled = true
        static let keyUpVolume = 0.55
        static let stereoWidth = 0.55
        static let humanize = 0.5
        static let voicing = KeyboardVoicing.perKey
        static let dynamics = true
        static let lowLatency = true
    }

    private enum Keys {
        static let enabled = "keyboardSounds.enabled"
        static let packID = "keyboardSounds.packID"
        static let volume = "keyboardSounds.volume"
        static let pitch = "keyboardSounds.pitch"
        static let eqPreset = "keyboardSounds.eqPreset"
        static let eqBass = "keyboardSounds.eqBass"
        static let eqBody = "keyboardSounds.eqBody"
        static let eqPresence = "keyboardSounds.eqPresence"
        static let eqAir = "keyboardSounds.eqAir"
        static let room = "keyboardSounds.room"
        static let roomAmount = "keyboardSounds.roomAmount"
        static let keyUpEnabled = "keyboardSounds.keyUpEnabled"
        static let keyUpVolume = "keyboardSounds.keyUpVolume"
        static let stereoWidth = "keyboardSounds.stereoWidth"
        static let humanize = "keyboardSounds.humanize"
        static let voicing = "keyboardSounds.voicing"
        static let dynamics = "keyboardSounds.dynamics"
        static let lowLatency = "keyboardSounds.lowLatency"
        static let respectSystemMute = "keyboardSounds.respectSystemMute"
        static let pauseDuringRecording = "keyboardSounds.pauseDuringRecording"
        // Earlier builds stored a "quality" mode and a 0…0.45 room mix; read once to migrate.
        static let legacyQuality = "keyboardSounds.quality"
        static let legacyRoomMix = "keyboardSounds.roomMix"
    }

    // MARK: - Persisted Settings

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            applyTapState()
        }
    }

    var selectedPackID: String {
        didSet {
            guard selectedPackID != oldValue else { return }
            UserDefaults.standard.set(selectedPackID, forKey: Keys.packID)
            if audioEngine != nil { installActivePack() }
        }
    }

    var selectedPack: KeyboardSoundPack {
        get { KeyboardSoundPack.find(selectedPackID) }
        set { selectedPackID = newValue.id }
    }

    /// 0.0 … 1.5 (0% … 150%). Above 100% the soft limiter keeps peaks clean.
    var volume: Double {
        didSet {
            let c = min(max(volume, 0), 1.5)
            if c != volume { volume = c; return }
            UserDefaults.standard.set(volume, forKey: Keys.volume)
            syncMixerConfig()
        }
    }

    /// Global tuning in semitones (-4 … +4). Lower sounds heavier and deeper.
    var pitch: Double {
        didSet {
            let c = min(max(pitch, -4), 4)
            if c != pitch { pitch = c; return }
            UserDefaults.standard.set(pitch, forKey: Keys.pitch)
            syncMixerConfig()
        }
    }

    var eqPreset: KeyboardSoundEQPreset {
        didSet {
            UserDefaults.standard.set(eqPreset.rawValue, forKey: Keys.eqPreset)
            guard eqPreset != .custom else { return }
            let g = eqPreset.gains
            suppressPresetReset = true
            eqBass = g.bass
            eqBody = g.body
            eqPresence = g.presence
            eqAir = g.air
            suppressPresetReset = false
            applyEQ()
        }
    }

    /// Low-shelf bass in dB (-12 … +12) at 105 Hz.
    var eqBass: Double {
        didSet {
            let c = min(max(eqBass, -12), 12)
            if c != eqBass { eqBass = c; return }
            eqBandChanged(eqBass, key: Keys.eqBass)
        }
    }

    /// Low-mid body in dB (-12 … +12) at 340 Hz.
    var eqBody: Double {
        didSet {
            let c = min(max(eqBody, -12), 12)
            if c != eqBody { eqBody = c; return }
            eqBandChanged(eqBody, key: Keys.eqBody)
        }
    }

    /// Click / presence in dB (-12 … +12) at 2.6 kHz.
    var eqPresence: Double {
        didSet {
            let c = min(max(eqPresence, -12), 12)
            if c != eqPresence { eqPresence = c; return }
            eqBandChanged(eqPresence, key: Keys.eqPresence)
        }
    }

    /// Air / crispness in dB (-12 … +12) at 7.5 kHz.
    var eqAir: Double {
        didSet {
            let c = min(max(eqAir, -12), 12)
            if c != eqAir { eqAir = c; return }
            eqBandChanged(eqAir, key: Keys.eqAir)
        }
    }

    var room: KeyboardRoom {
        didSet {
            UserDefaults.standard.set(room.rawValue, forKey: Keys.room)
            applyRoom()
        }
    }

    /// 0 … 1 of the room's maximum wet mix.
    var roomAmount: Double {
        didSet {
            let c = min(max(roomAmount, 0), 1)
            if c != roomAmount { roomAmount = c; return }
            UserDefaults.standard.set(roomAmount, forKey: Keys.roomAmount)
            applyRoom()
        }
    }

    var keyUpEnabled: Bool {
        didSet {
            UserDefaults.standard.set(keyUpEnabled, forKey: Keys.keyUpEnabled)
            syncMixerConfig()
        }
    }

    /// 0.1 … 1.0 relative to the press volume.
    var keyUpVolume: Double {
        didSet {
            let c = min(max(keyUpVolume, 0.1), 1.0)
            if c != keyUpVolume { keyUpVolume = c; return }
            UserDefaults.standard.set(keyUpVolume, forKey: Keys.keyUpVolume)
            syncMixerConfig()
        }
    }

    /// 0.0 … 1.0 stereo spread across the keyboard's columns.
    var stereoWidth: Double {
        didSet {
            let c = min(max(stereoWidth, 0), 1)
            if c != stereoWidth { stereoWidth = c; return }
            UserDefaults.standard.set(stereoWidth, forKey: Keys.stereoWidth)
            syncMixerConfig()
        }
    }

    /// 0.0 … 1.0 per-stroke pitch and velocity variation.
    var humanize: Double {
        didSet {
            let c = min(max(humanize, 0), 1)
            if c != humanize { humanize = c; return }
            UserDefaults.standard.set(humanize, forKey: Keys.humanize)
            syncMixerConfig()
        }
    }

    var voicing: KeyboardVoicing {
        didSet {
            UserDefaults.standard.set(voicing.rawValue, forKey: Keys.voicing)
            syncMixerConfig()
        }
    }

    /// Fast bursts of typing land lighter than deliberate single presses.
    var dynamics: Bool {
        didSet {
            UserDefaults.standard.set(dynamics, forKey: Keys.dynamics)
            syncMixerConfig()
        }
    }

    /// Ask the output device for a small (128-frame) I/O buffer.
    var lowLatency: Bool {
        didSet {
            guard lowLatency != oldValue else { return }
            UserDefaults.standard.set(lowLatency, forKey: Keys.lowLatency)
            if audioEngine != nil { rebuildAudioEngine() }
        }
    }

    var respectSystemMute: Bool {
        didSet {
            UserDefaults.standard.set(respectSystemMute, forKey: Keys.respectSystemMute)
            refreshCachedPauseState()
        }
    }

    var pauseDuringRecording: Bool {
        didSet {
            UserDefaults.standard.set(pauseDuringRecording, forKey: Keys.pauseDuringRecording)
            refreshCachedPauseState()
        }
    }

    // MARK: - Live State

    private(set) var isRunning = false
    private(set) var needsAccessibility = false
    /// The default output is Bluetooth, which adds its own 100–200 ms of delay.
    private(set) var isOutputBluetooth = false

    // MARK: - Audio & Threading

    @ObservationIgnored private let mixer = RealTimeKeyVoiceMixer()
    @ObservationIgnored private let tapRunner = DedicatedKeyTapThread()
    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var sourceNode: AVAudioSourceNode?
    @ObservationIgnored private var eqNode: AVAudioUnitEQ?
    @ObservationIgnored private var reverbNode: AVAudioUnitReverb?
    @ObservationIgnored private var appliedReverbPreset: AVAudioUnitReverbPreset?
    @ObservationIgnored private var hardwareSampleRate: Double = 48000
    /// Decoded packs at `hardwareSampleRate`, so switching back and forth is instant.
    @ObservationIgnored private var bankCache: [String: SoundBank] = [:]

    @ObservationIgnored private var suppressPresetReset = false
    @ObservationIgnored private var previewIdleTask: Task<Void, Never>?
    @ObservationIgnored private var configObserver: NSObjectProtocol?
    @ObservationIgnored private var stateTimer: Timer?

    private init() {
        let defaults = UserDefaults.standard
        // Off on first install; only turns on when the user switches it on.
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? false
        selectedPackID = defaults.string(forKey: Keys.packID) ?? KeyboardSoundPack.defaultPack.id
        volume = defaults.object(forKey: Keys.volume) as? Double ?? Defaults.volume
        pitch = defaults.object(forKey: Keys.pitch) as? Double ?? Defaults.pitch

        let loadedPreset = defaults.string(forKey: Keys.eqPreset)
            .flatMap(KeyboardSoundEQPreset.init(rawValue:)) ?? Defaults.eqPreset
        eqPreset = loadedPreset
        let g = loadedPreset.gains
        eqBass = defaults.object(forKey: Keys.eqBass) as? Double ?? g.bass
        eqBody = defaults.object(forKey: Keys.eqBody) as? Double ?? g.body
        eqPresence = defaults.object(forKey: Keys.eqPresence) as? Double ?? g.presence
        eqAir = defaults.object(forKey: Keys.eqAir) as? Double ?? g.air

        // Room: new keys first, otherwise migrate the old quality mode + room mix.
        let legacyRoomMix = defaults.object(forKey: Keys.legacyRoomMix) as? Double ?? 0
        let loadedRoom: KeyboardRoom
        if let saved = defaults.string(forKey: Keys.room).flatMap(KeyboardRoom.init(rawValue:)) {
            loadedRoom = saved
        } else {
            switch defaults.string(forKey: Keys.legacyQuality) ?? "" {
            case "warmRoom": loadedRoom = .desk
            case "studio": loadedRoom = legacyRoomMix > 0.01 ? .desk : Defaults.room
            default: loadedRoom = Defaults.room
            }
        }
        room = loadedRoom
        roomAmount = defaults.object(forKey: Keys.roomAmount) as? Double
            ?? (legacyRoomMix > 0.01 ? min(1, legacyRoomMix / 0.45) : Defaults.roomAmount)

        keyUpEnabled = defaults.object(forKey: Keys.keyUpEnabled) as? Bool ?? Defaults.keyUpEnabled
        keyUpVolume = defaults.object(forKey: Keys.keyUpVolume) as? Double ?? Defaults.keyUpVolume
        stereoWidth = defaults.object(forKey: Keys.stereoWidth) as? Double ?? Defaults.stereoWidth
        humanize = defaults.object(forKey: Keys.humanize) as? Double ?? Defaults.humanize
        voicing = defaults.string(forKey: Keys.voicing).flatMap(KeyboardVoicing.init(rawValue:)) ?? Defaults.voicing
        dynamics = defaults.object(forKey: Keys.dynamics) as? Bool ?? Defaults.dynamics
        lowLatency = defaults.object(forKey: Keys.lowLatency) as? Bool ?? Defaults.lowLatency
        respectSystemMute = defaults.object(forKey: Keys.respectSystemMute) as? Bool ?? true
        pauseDuringRecording = defaults.object(forKey: Keys.pauseDuringRecording) as? Bool ?? true

        syncMixerConfig()
    }

    // MARK: - Lifecycle

    func start() {
        applyTapState()
    }

    func retryIfNeeded() {
        if isEnabled && !isRunning {
            applyTapState()
        }
    }

    func stop() {
        stateTimer?.invalidate()
        stateTimer = nil
        tapRunner.stop()
        isRunning = false
        needsAccessibility = false
        tearDownAudioEngine()
    }

    func registerShortcut() {
        KeyboardShortcuts.onKeyUp(for: .keyboardSounds) {
            Task { @MainActor in
                KeyboardSoundEngine.shared.toggle()
            }
        }
    }

    /// Turns sounds on or off and confirms it with a toast (shortcut, Quick Panel).
    func toggle() {
        isEnabled.toggle()
        Toast.shared.show(
            isEnabled ? "Keyboard Sounds on" : "Keyboard Sounds off",
            message: needsAccessibility
                ? "Allow Accessibility in Settings ▸ Keyboard Sounds."
                : (isEnabled ? selectedPack.name : nil),
            symbol: isEnabled ? "keyboard.fill" : "keyboard"
        )
    }

    func resetTone() {
        eqPreset = Defaults.eqPreset
    }

    /// Everything except on/off, the chosen switch and the shortcut.
    func restoreDefaults() {
        volume = Defaults.volume
        pitch = Defaults.pitch
        eqPreset = Defaults.eqPreset
        room = Defaults.room
        roomAmount = Defaults.roomAmount
        keyUpEnabled = Defaults.keyUpEnabled
        keyUpVolume = Defaults.keyUpVolume
        stereoWidth = Defaults.stereoWidth
        humanize = Defaults.humanize
        voicing = Defaults.voicing
        dynamics = Defaults.dynamics
        lowLatency = Defaults.lowLatency
        respectSystemMute = true
        pauseDuringRecording = true
    }

    // MARK: - Previews

    /// Plays one stroke regardless of the pause state (test pad, typing field).
    func playPreview(kind: KeyboardKeyKind = .generic, keyCode: UInt16? = nil, pan: Float = 0, isRelease: Bool = false) {
        ensureAudioEngineReady()
        mixer.trigger(kind: kind, keyCode: keyCode.map { Int($0) } ?? -1, pan: pan, isRelease: isRelease, bypassPause: true)
        schedulePreviewIdleStop()
    }

    /// Selects a pack and plays a short typed phrase (with key-ups) so you hear its character.
    func auditionPack(_ pack: KeyboardSoundPack) {
        if pack.id != selectedPackID { selectedPackID = pack.id }
        ensureAudioEngineReady()

        // (ms from start, kind, keyCode, isRelease): "h", "i", space, "o", return.
        let phrase: [(Int, KeyboardKeyKind, UInt16, Bool)] = [
            (0, .generic, 4, false), (70, .generic, 4, true),
            (120, .generic, 34, false), (185, .generic, 34, true),
            (250, .space, 49, false), (330, .space, 49, true),
            (390, .generic, 31, false), (455, .generic, 31, true),
            (560, .enter, 36, false), (650, .enter, 36, true),
        ]
        let id = pack.id
        Task { @MainActor in
            var elapsed = 0
            for (at, kind, code, isRelease) in phrase {
                if at > elapsed {
                    try? await Task.sleep(for: .milliseconds(at - elapsed))
                    elapsed = at
                }
                guard self.selectedPackID == id else { return }
                self.mixer.trigger(kind: kind, keyCode: Int(code), pan: KeyboardKeyMap.pan(for: code),
                                   isRelease: isRelease, bypassPause: true)
            }
            self.schedulePreviewIdleStop()
        }
    }

    // MARK: - Tap & State

    private func applyTapState() {
        syncMixerConfig()
        refreshCachedPauseState()

        guard isEnabled else {
            stateTimer?.invalidate()
            stateTimer = nil
            tapRunner.stop()
            isRunning = false
            needsAccessibility = false
            tearDownAudioEngine()
            return
        }

        startStateTimer()
        if !isRunning {
            isRunning = tapRunner.start(mixer: mixer)
            needsAccessibility = !isRunning
        }
        // Only spin up audio once keystrokes can actually reach us.
        if isRunning {
            ensureAudioEngineReady()
        }
    }

    /// Polls mute / cleaning / recording off the tap thread so keystrokes never wait on IPC,
    /// and starts listening by itself once Accessibility is granted.
    private func startStateTimer() {
        guard stateTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                let engine = KeyboardSoundEngine.shared
                engine.refreshCachedPauseState()
                if engine.isEnabled, !engine.isRunning, AXIsProcessTrusted() {
                    engine.applyTapState()
                }
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        stateTimer = timer
    }

    private func refreshCachedPauseState() {
        let cleaning = PocketknifeHost.isKeyboardLocked()
        let recording = pauseDuringRecording && PocketknifeHost.isScreenRecording()
        var muted = false
        var bluetooth = false
        if let device = Self.defaultOutputDevice() {
            muted = respectSystemMute && Self.isMuted(device)
            bluetooth = Self.isBluetooth(device)
        }
        mixer.setPaused(cleaning || recording || muted)
        if bluetooth != isOutputBluetooth { isOutputBluetooth = bluetooth }
    }

    private func syncMixerConfig() {
        mixer.updateConfig(MixerConfig(
            volume: Float(volume),
            pitchRate: pow(2.0, pitch / 12.0),
            keyUpEnabled: keyUpEnabled,
            keyUpVolume: Float(keyUpVolume),
            stereoWidth: Float(stereoWidth),
            humanize: Float(humanize),
            perKeyVoicing: voicing == .perKey,
            dynamics: dynamics
        ))
    }

    private func eqBandChanged(_ value: Double, key: String) {
        UserDefaults.standard.set(value, forKey: key)
        if !suppressPresetReset && eqPreset != .custom {
            eqPreset = .custom
        }
        applyEQ()
    }

    // MARK: - Audio Engine

    private func ensureAudioEngineReady() {
        previewIdleTask?.cancel()
        previewIdleTask = nil

        if audioEngine == nil {
            buildAudioEngine()
        }
        if let audioEngine, !audioEngine.isRunning {
            try? audioEngine.start()
        }
    }

    private func buildAudioEngine() {
        let engine = AVAudioEngine()
        if lowLatency {
            Self.requestSmallIOBuffer(on: engine)
        }

        let outRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let sampleRate = outRate >= 8000 ? outRate : 48000
        if sampleRate != hardwareSampleRate {
            bankCache.removeAll()
            hardwareSampleRate = sampleRate
        }

        guard let renderFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }
        let activeMixer = mixer

        let source = AVAudioSourceNode(format: renderFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let left = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            activeMixer.render(frameCount: Int(frameCount), left: left, right: right)
            return noErr
        }

        let eq = AVAudioUnitEQ(numberOfBands: 4)
        let bandSpecs: [(AVAudioUnitEQFilterType, Float, Float)] = [
            (.lowShelf, 105, 0.7),
            (.parametric, 340, 1.1),
            (.parametric, 2600, 1.2),
            (.highShelf, 7500, 0.7),
        ]
        for (index, spec) in bandSpecs.enumerated() {
            let band = eq.bands[index]
            band.filterType = spec.0
            band.frequency = spec.1
            band.bandwidth = spec.2
            band.gain = 0
            band.bypass = false
        }

        let reverb = AVAudioUnitReverb()
        reverb.bypass = true
        reverb.wetDryMix = 0
        appliedReverbPreset = nil

        engine.attach(source)
        engine.attach(eq)
        engine.attach(reverb)
        // Source → EQ → Reverb (bypassed when Dry) → main mixer.
        engine.connect(source, to: eq, format: renderFormat)
        engine.connect(eq, to: reverb, format: renderFormat)
        engine.connect(reverb, to: engine.mainMixerNode, format: renderFormat)

        audioEngine = engine
        sourceNode = source
        eqNode = eq
        reverbNode = reverb

        installActivePack()
        applyEQ()
        applyRoom()
        engine.prepare()
        try? engine.start()

        // Output device or sample rate changed (headphones, AirPods, display audio…): rebuild.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { _ in
            Task { @MainActor in
                let shared = KeyboardSoundEngine.shared
                guard shared.audioEngine != nil else { return }
                shared.rebuildAudioEngine()
            }
        }
        refreshCachedPauseState()
    }

    private func rebuildAudioEngine() {
        tearDownAudioEngine()
        buildAudioEngine()
        schedulePreviewIdleStop()
    }

    private func tearDownAudioEngine() {
        previewIdleTask?.cancel()
        previewIdleTask = nil
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        audioEngine?.stop()
        audioEngine = nil
        sourceNode = nil
        eqNode = nil
        reverbNode = nil
        appliedReverbPreset = nil
    }

    /// While sounds are off, previews keep the engine warm for a few seconds, then release it.
    private func schedulePreviewIdleStop() {
        previewIdleTask?.cancel()
        guard !(isEnabled && isRunning) else { return }
        previewIdleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, !(self.isEnabled && self.isRunning) else { return }
            self.tearDownAudioEngine()
        }
    }

    private func applyEQ() {
        guard let eq = eqNode else { return }
        eq.bands[0].gain = Float(eqBass)
        eq.bands[1].gain = Float(eqBody)
        eq.bands[2].gain = Float(eqPresence)
        eq.bands[3].gain = Float(eqAir)
    }

    private func applyRoom() {
        guard let reverb = reverbNode else { return }
        guard let preset = room.reverbPreset, roomAmount > 0.005 else {
            reverb.bypass = true
            reverb.wetDryMix = 0
            return
        }
        if appliedReverbPreset != preset {
            reverb.loadFactoryPreset(preset)
            appliedReverbPreset = preset
        }
        reverb.wetDryMix = Float(roomAmount * room.maxWetMix)
        reverb.bypass = false
    }

    private func installActivePack() {
        let pack = selectedPack
        let bank: SoundBank
        if let cached = bankCache[pack.id] {
            bank = cached
        } else {
            bank = SoundBank.load(pack: pack, targetSampleRate: hardwareSampleRate)
            bankCache[pack.id] = bank
        }
        mixer.install(bank: bank)
    }

    // MARK: - CoreAudio helpers

    private static func requestSmallIOBuffer(on engine: AVAudioEngine) {
        guard let unit = engine.outputNode.audioUnit else { return }
        var frames: UInt32 = 128
        _ = AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0,
                             &frames, UInt32(MemoryLayout<UInt32>.size))
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr,
              deviceID != 0 else { return nil }
        return deviceID
    }

    private static func isMuted(_ device: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &muted) == noErr else { return false }
        return muted != 0
    }

    private static func isBluetooth(_ device: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
}

// MARK: - Sound Bank

/// Immutable sound pack decoded once into contiguous Float clips at the hardware rate.
///
/// On load every pack is loudness-matched (so switching packs doesn't jump in volume) and each
/// clip gets a tiny fade-in and a short fade-out, so no recording can end on a click.
private final class SoundBank: @unchecked Sendable {
    let clips: [UnsafeMutableBufferPointer<Float>]
    let genericPressIDs: [Int]
    let specialPressIDs: [KeyboardKeyKind: Int]
    let genericReleaseIDs: [Int]
    let specialReleaseIDs: [KeyboardKeyKind: Int]

    private init(
        clips: [UnsafeMutableBufferPointer<Float>],
        genericPressIDs: [Int],
        specialPressIDs: [KeyboardKeyKind: Int],
        genericReleaseIDs: [Int],
        specialReleaseIDs: [KeyboardKeyKind: Int]
    ) {
        self.clips = clips
        self.genericPressIDs = genericPressIDs
        self.specialPressIDs = specialPressIDs
        self.genericReleaseIDs = genericReleaseIDs
        self.specialReleaseIDs = specialReleaseIDs
    }

    deinit {
        for buffer in clips {
            buffer.deallocate()
        }
    }

    /// Loudest-20 ms RMS that generic presses are matched to (about -21 dBFS).
    private static let targetLoudness: Float = 0.088
    private static let peakCeiling: Float = 0.95

    static func load(pack: KeyboardSoundPack, targetSampleRate: Double) -> SoundBank {
        let subdir = "KeyboardSounds/\(pack.id)"
        var samples: [[Float]] = []

        func append(_ name: String) -> Int? {
            guard let clip = decode(named: name, subdir: subdir, sampleRate: targetSampleRate) else { return nil }
            samples.append(clip)
            return samples.count - 1
        }

        let genericPressIDs = (0..<6).compactMap { append("generic_\($0)") }
        var specialPressIDs: [KeyboardKeyKind: Int] = [:]
        specialPressIDs[.space] = append("space")
        specialPressIDs[.enter] = append("enter")
        specialPressIDs[.backspace] = append("backspace")
        specialPressIDs[.shift] = append("shift")

        let genericReleaseIDs = (0..<3).compactMap { append("release_\($0)") }
        var specialReleaseIDs: [KeyboardKeyKind: Int] = [:]
        specialReleaseIDs[.space] = append("release_space")
        specialReleaseIDs[.enter] = append("release_enter")
        specialReleaseIDs[.backspace] = append("release_backspace")

        // One gain for the whole pack keeps its own press / release / space balance intact.
        let reference = genericPressIDs.isEmpty ? Array(samples.indices) : genericPressIDs
        let loudness = reference.map { loudestWindowRMS(samples[$0], sampleRate: targetSampleRate) }
        let average = loudness.isEmpty ? 0 : loudness.reduce(0, +) / Float(loudness.count)
        var gain: Float = average > 0.0001 ? targetLoudness / average : 1
        gain = min(max(gain, 0.5), 2.0)
        var peak: Float = 0
        for clip in samples {
            for s in clip { peak = max(peak, abs(s)) }
        }
        if peak * gain > peakCeiling, peak > 0 {
            gain = peakCeiling / peak
        }

        let fadeIn = max(1, Int(targetSampleRate * 0.0003))
        let fadeOut = max(1, Int(targetSampleRate * 0.004))
        let clips: [UnsafeMutableBufferPointer<Float>] = samples.map { clip in
            let count = clip.count
            let buffer = UnsafeMutableBufferPointer<Float>.allocate(capacity: count)
            let inLen = min(fadeIn, count / 8)
            let outLen = min(fadeOut, count / 4)
            for i in 0..<count {
                var s = clip[i] * gain
                if i < inLen { s *= Float(i) / Float(inLen) }
                let fromEnd = count - 1 - i
                if fromEnd < outLen { s *= Float(fromEnd) / Float(outLen) }
                buffer[i] = s
            }
            return buffer
        }

        return SoundBank(
            clips: clips,
            genericPressIDs: genericPressIDs,
            specialPressIDs: specialPressIDs,
            genericReleaseIDs: genericReleaseIDs,
            specialReleaseIDs: specialReleaseIDs
        )
    }

    private static func loudestWindowRMS(_ clip: [Float], sampleRate: Double) -> Float {
        let window = max(1, min(clip.count, Int(sampleRate * 0.02)))
        guard clip.count >= window else { return 0 }
        var sum: Float = 0
        for i in 0..<window { sum += clip[i] * clip[i] }
        var best = sum
        var i = window
        while i < clip.count {
            sum += clip[i] * clip[i] - clip[i - window] * clip[i - window]
            best = max(best, sum)
            i += 1
        }
        return (max(best, 0) / Float(window)).squareRoot()
    }

    /// Decodes a WAV from the bundle to mono Float at `sampleRate`.
    private static func decode(named name: String, subdir: String, sampleRate: Double) -> [Float]? {
        guard let url = Bundle(for: KeyboardSoundsPlugin.self).url(forResource: name, withExtension: "wav", subdirectory: subdir),
              let file = try? AVAudioFile(forReading: url),
              let targetFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            return nil
        }

        let inFrames = AVAudioFrameCount(file.length)
        guard inFrames > 0,
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: inFrames),
              (try? file.read(into: source)) != nil else {
            return nil
        }

        let output: AVAudioPCMBuffer
        if source.format.sampleRate == sampleRate && source.format.channelCount == 1 {
            output = source
        } else {
            let ratio = sampleRate / max(1, source.format.sampleRate)
            let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 64
            guard let converter = AVAudioConverter(from: source.format, to: targetFormat),
                  let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
                return nil
            }
            converter.downmix = true
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            var consumed = false
            var error: NSError?
            converter.convert(to: converted, error: &error) { _, status in
                if consumed {
                    status.pointee = .endOfStream
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return source
            }
            guard error == nil, converted.frameLength > 0 else { return nil }
            output = converted
        }

        guard let data = output.floatChannelData?[0], output.frameLength > 1 else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
    }
}

// MARK: - Real-Time Polyphonic Mixer

private struct MixerConfig {
    var volume: Float = 0.85
    var pitchRate: Double = 1
    var keyUpEnabled = true
    var keyUpVolume: Float = 0.55
    var stereoWidth: Float = 0.55
    var humanize: Float = 0.5
    var perKeyVoicing = true
    var dynamics = true
}

private struct ActiveVoice {
    var clipID: Int = 0
    var position: Double = 0
    var rate: Double = 1.0
    var gainLeft: Float = 0
    var gainRight: Float = 0
    var active: Bool = false
}

/// 32-voice mixer shared between the key-tap thread and CoreAudio's render thread.
private final class RealTimeKeyVoiceMixer: @unchecked Sendable {
    private static let voiceCount = 32

    private var lock = os_unfair_lock_s()
    private var bank: SoundBank?
    private var voices = [ActiveVoice](repeating: ActiveVoice(), count: RealTimeKeyVoiceMixer.voiceCount)
    private var config = MixerConfig()
    private var isPaused = false
    private var lastGenericIndex = -1
    private var lastReleaseIndex = -1
    private var lastPressNanos: UInt64 = 0

    func install(bank newBank: SoundBank) {
        os_unfair_lock_lock(&lock)
        bank = newBank
        for i in voices.indices {
            voices[i].active = false
        }
        lastGenericIndex = -1
        lastReleaseIndex = -1
        os_unfair_lock_unlock(&lock)
    }

    func updateConfig(_ newConfig: MixerConfig) {
        os_unfair_lock_lock(&lock)
        config = newConfig
        os_unfair_lock_unlock(&lock)
    }

    func setPaused(_ paused: Bool) {
        os_unfair_lock_lock(&lock)
        isPaused = paused
        os_unfair_lock_unlock(&lock)
    }

    /// - Parameter keyCode: the virtual key code, or -1 when there is no real key (previews).
    func trigger(kind: KeyboardKeyKind, keyCode: Int, pan: Float, isRelease: Bool, bypassPause: Bool = false) {
        let now = DispatchTime.now().uptimeNanoseconds

        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        if isPaused && !bypassPause { return }
        let cfg = config
        if isRelease && !cfg.keyUpEnabled { return }
        guard let bank else { return }

        let keyHash: UInt32? = (cfg.perKeyVoicing && keyCode >= 0) ? Self.hash(UInt32(keyCode)) : nil
        var rate = cfg.pitchRate
        var gain: Float = 1

        let clipID: Int
        if isRelease {
            if let special = bank.specialReleaseIDs[kind] {
                clipID = special
            } else if !bank.genericReleaseIDs.isEmpty {
                clipID = bank.genericReleaseIDs[pick(count: bank.genericReleaseIDs.count, keyHash: keyHash, last: &lastReleaseIndex)]
            } else {
                return
            }
            gain *= cfg.keyUpVolume
        } else {
            if let special = bank.specialPressIDs[kind] {
                clipID = special
            } else if !bank.genericPressIDs.isEmpty {
                clipID = bank.genericPressIDs[pick(count: bank.genericPressIDs.count, keyHash: keyHash, last: &lastGenericIndex)]
                // A big key without its own recording: same switch, a touch deeper.
                if kind != .generic { rate *= 0.93 }
            } else {
                return
            }
            if cfg.dynamics {
                let interval = lastPressNanos == 0 ? 1.0 : Double(now &- lastPressNanos) / 1_000_000_000
                let t = Float(min(max((interval - 0.035) / 0.2, 0), 1))
                gain *= 0.74 + 0.26 * t
            }
            lastPressNanos = now
        }

        // Each key gets its own fixed offset of up to ±1.5% in pitch.
        if let keyHash {
            rate *= 1 + (Double(keyHash % 1000) / 1000 - 0.5) * 0.03
        }

        let h = cfg.humanize
        if h > 0 {
            rate *= 1 + Double.random(in: -0.035...0.035) * Double(h)
            gain *= Float.random(in: (1 - 0.16 * h)...1)
        }

        // Equal-power stereo panning.
        let clampedPan = max(-1, min(1, pan * cfg.stereoWidth))
        let angle = (clampedPan + 1) * (Float.pi * 0.25)

        let slot = voiceSlot(clips: bank.clips)
        voices[slot] = ActiveVoice(
            clipID: clipID,
            position: 0,
            rate: max(0.5, min(2.0, rate)),
            gainLeft: gain * cosf(angle),
            gainRight: gain * sinf(angle),
            active: true
        )
    }

    /// CoreAudio real-time render entry point.
    func render(frameCount: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        left.initialize(repeating: 0, count: frameCount)
        right.initialize(repeating: 0, count: frameCount)

        os_unfair_lock_lock(&lock)
        guard let bank else {
            os_unfair_lock_unlock(&lock)
            return
        }
        let volume = config.volume
        let clips = bank.clips

        for index in voices.indices where voices[index].active {
            var voice = voices[index]
            guard voice.clipID >= 0, voice.clipID < clips.count, let samples = clips[voice.clipID].baseAddress else {
                voices[index].active = false
                continue
            }
            let count = clips[voice.clipID].count
            var position = voice.position
            let rate = voice.rate
            let gL = voice.gainLeft
            let gR = voice.gainRight

            var frame = 0
            while frame < frameCount {
                let i0 = Int(position)
                if i0 >= count - 1 {
                    voice.active = false
                    break
                }
                let frac = Float(position - Double(i0))
                let s = samples[i0] + frac * (samples[i0 + 1] - samples[i0])
                left[frame] += s * gL
                right[frame] += s * gR
                position += rate
                frame += 1
            }
            voice.position = position
            voices[index] = voice
        }
        os_unfair_lock_unlock(&lock)

        // Master volume, then a zero-lookahead soft knee so 150% or a fast burst never hard-clips.
        for i in 0..<frameCount {
            left[i] = Self.softLimit(left[i] * volume)
            right[i] = Self.softLimit(right[i] * volume)
        }
    }

    @inline(__always)
    private static func softLimit(_ x: Float) -> Float {
        let ax = abs(x)
        if ax <= 0.85 { return x }
        let excess = ax - 0.85
        let compressed = 0.85 + 0.15 * (excess / (0.15 + excess))
        return x >= 0 ? compressed : -compressed
    }

    /// A free voice, or else the one closest to finishing (its tail is the quietest to cut).
    private func voiceSlot(clips: [UnsafeMutableBufferPointer<Float>]) -> Int {
        var best = 0
        var bestProgress = -1.0
        for i in voices.indices {
            guard voices[i].active else { return i }
            let length = voices[i].clipID < clips.count ? Double(clips[voices[i].clipID].count) : 1
            let progress = voices[i].position / max(1, length)
            if progress > bestProgress {
                bestProgress = progress
                best = i
            }
        }
        return best
    }

    private func pick(count: Int, keyHash: UInt32?, last: inout Int) -> Int {
        guard count > 1 else { return 0 }
        if let keyHash {
            let index = Int((keyHash >> 10) % UInt32(count))
            last = index
            return index
        }
        var index = Int.random(in: 0..<count)
        if index == last {
            index = (index + 1) % count
        }
        last = index
        return index
    }

    private static func hash(_ x: UInt32) -> UInt32 {
        var h = (x &+ 1) &* 0x9E37_79B1
        h ^= h >> 15
        h = h &* 0x85EB_CA77
        h ^= h >> 13
        return h
    }
}

// MARK: - Dedicated High-Priority Event Tap Thread

/// Runs the global keystroke `CGEventTap` on a dedicated `.userInteractive` thread so main-thread
/// work never adds jitter between pressing a key and scheduling its sound.
private final class DedicatedKeyTapThread: @unchecked Sendable {
    private var stateLock = os_unfair_lock_s()
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    /// One bit per modifier key code (all < 64) that is currently held.
    private var modifiersDown: UInt64 = 0
    private weak var mixer: RealTimeKeyVoiceMixer?

    func start(mixer: RealTimeKeyVoiceMixer) -> Bool {
        os_unfair_lock_lock(&stateLock)
        if thread != nil {
            os_unfair_lock_unlock(&stateLock)
            return true
        }
        self.mixer = mixer
        os_unfair_lock_unlock(&stateLock)

        let ready = DispatchSemaphore(value: 0)
        var installedOK = false

        let t = Thread { [weak self] in
            guard let self else {
                ready.signal()
                return
            }
            let mask =
                (CGEventMask(1) << CGEventType.keyDown.rawValue) |
                (CGEventMask(1) << CGEventType.keyUp.rawValue) |
                (CGEventMask(1) << CGEventType.flagsChanged.rawValue)

            guard let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: Self.tapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ) else {
                ready.signal()
                return
            }

            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            let rl = CFRunLoopGetCurrent()
            CFRunLoopAddSource(rl, source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)

            os_unfair_lock_lock(&self.stateLock)
            self.tap = port
            self.runLoopSource = source
            self.runLoop = rl
            os_unfair_lock_unlock(&self.stateLock)

            installedOK = true
            ready.signal()
            CFRunLoopRun()
        }
        t.name = "com.sambhavrijal.Pocketknife.KeyboardSoundTap"
        t.qualityOfService = .userInteractive

        os_unfair_lock_lock(&stateLock)
        thread = t
        os_unfair_lock_unlock(&stateLock)

        t.start()
        ready.wait()

        if !installedOK {
            os_unfair_lock_lock(&stateLock)
            thread = nil
            os_unfair_lock_unlock(&stateLock)
        }
        return installedOK
    }

    func stop() {
        os_unfair_lock_lock(&stateLock)
        let tap = self.tap
        let source = self.runLoopSource
        let rl = self.runLoop
        self.tap = nil
        self.runLoopSource = nil
        self.runLoop = nil
        self.thread = nil
        os_unfair_lock_unlock(&stateLock)

        if let rl {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                self?.modifiersDown = 0
                if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
                if let source { CFRunLoopRemoveSource(rl, source, .commonModes) }
                if let tap { CFMachPortInvalidate(tap) }
                CFRunLoopStop(rl)
            }
            CFRunLoopWakeUp(rl)
        }
    }

    private static let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let runner = Unmanaged<DedicatedKeyTapThread>.fromOpaque(userInfo).takeUnretainedValue()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = runner.tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        runner.handle(type: type, event: event)
        return Unmanaged.passUnretained(event)
    }

    private func handle(type: CGEventType, event: CGEvent) {
        guard let mixer else { return }
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let pan = KeyboardKeyMap.pan(for: keyCode)

        switch type {
        case .flagsChanged:
            // Caps Lock only reports when it toggles, so treat every report as a press.
            if keyCode == 57 {
                mixer.trigger(kind: .shift, keyCode: 57, pan: pan, isRelease: false)
                return
            }
            guard keyCode < 64, let mask = Self.deviceModifierMask(for: keyCode) else { return }
            let isDown = (event.flags.rawValue & mask) != 0
            let bit = UInt64(1) << UInt64(keyCode)
            let wasDown = (modifiersDown & bit) != 0
            guard isDown != wasDown else { return }
            if isDown { modifiersDown |= bit } else { modifiersDown &= ~bit }
            mixer.trigger(kind: .shift, keyCode: Int(keyCode), pan: pan, isRelease: !isDown)

        case .keyDown:
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
            mixer.trigger(kind: KeyboardKeyMap.kind(for: keyCode), keyCode: Int(keyCode), pan: pan, isRelease: false)

        case .keyUp:
            mixer.trigger(kind: KeyboardKeyMap.kind(for: keyCode), keyCode: Int(keyCode), pan: pan, isRelease: true)

        default:
            break
        }
    }

    /// Left/right-specific flag bits (NX_DEVICE*KEYMASK), so holding one Shift and pressing the
    /// other still clicks.
    private static func deviceModifierMask(for keyCode: UInt16) -> UInt64? {
        switch keyCode {
        case 59: 0x0000_0001 // left control
        case 56: 0x0000_0002 // left shift
        case 60: 0x0000_0004 // right shift
        case 55: 0x0000_0008 // left command
        case 54: 0x0000_0010 // right command
        case 58: 0x0000_0020 // left option
        case 61: 0x0000_0040 // right option
        case 62: 0x0000_2000 // right control
        case 63: CGEventFlags.maskSecondaryFn.rawValue // fn / globe
        default: nil
        }
    }
}
