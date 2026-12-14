import AppKit
import CoreAudio
import Darwin
import Observation
import PocketknifeKit

// Per-app volume. Core Audio lists every process that has opened audio as a "process object";
// we group those by the app responsible for them (Chrome Helper → Chrome, WebKit's GPU process
// → Safari) and, while an app's level isn't 100 % or it's muted, route it through an
// `AppVolumeTap`. At 100 % and unmuted there is no tap at all: the app plays untouched.

/// An app that is (or recently was) making sound.
struct AudioApp: Identifiable {
    /// Bundle ID of the owning app, or "pid:123" when it has none.
    let id: String
    let name: String
    let bundleID: String?
    let pid: pid_t
    let icon: NSImage?
    /// Core Audio process objects grouped under this app (main app plus helpers).
    var processObjects: [AudioObjectID]
    /// One of its processes is sending audio to an output right now.
    var isPlaying: Bool
    /// A web browser: all its tabs play through one process, so they share one level.
    var isBrowser: Bool
}

/// The level chosen for one app.
struct AppVolumeSetting: Equatable {
    /// 0…1.5, where 1 is unchanged.
    var level: Float = 1
    var isMuted = false

    /// Unchanged audio: no tap is needed.
    var isNeutral: Bool { !isMuted && abs(level - 1) < 0.005 }
    var effectiveGain: Float { isMuted ? 0 : level }
}

@Observable
@MainActor
final class AppVolumeMixer {
    static let shared = AppVolumeMixer()

    /// Process taps, and so real per-app volume, need macOS 14.2.
    static var isPerAppVolumeSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    /// Range of the per-app slider.
    static let maximumLevel: Float = 1.5

    /// Apps to show: playing now, or with a level that isn't 100 %.
    private(set) var apps: [AudioApp] = []
    private(set) var settings: [String: AppVolumeSetting] = [:]
    /// Apps whose tap has run for a few seconds without any sound coming through — usually
    /// because "System Audio Recording" permission was denied.
    private(set) var silentApps: Set<String> = []
    private(set) var lastError: String?

    @ObservationIgnored private var allApps: [String: AudioApp] = [:]
    @ObservationIgnored private var taps: [String: AppVolumeTap] = [:]
    /// Tap setups that failed, by app, so a failing app isn't retried on every refresh.
    @ObservationIgnored private var failedSignatures: [String: String] = [:]
    @ObservationIgnored private var systemListeners: [AudioPropertyListener] = []
    @ObservationIgnored private var processListeners: [AudioObjectID: AudioPropertyListener] = [:]
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var isStarted = false

    private init() {}

    /// True while any app's level differs from 100 % (e.g. for a dot on the tab icon).
    var hasAdjustments: Bool { settings.values.contains { !$0.isNeutral } }

    // MARK: Lifecycle

    /// Starts watching which apps play audio. Safe to call repeatedly.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        let selectors = [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultOutputDevice]
        for selector in selectors {
            if let listener = AudioPropertyListener(object: AudioHAL.system, address: AudioHAL.address(selector), handler: { [weak self] in
                self?.scheduleRefresh()
            }) {
                systemListeners.append(listener)
            }
        }
        refresh()
    }

    /// The silence check only matters while some app is routed through a tap, so it only runs then.
    private func updateWatchdog() {
        if taps.isEmpty {
            watchdog?.cancel()
            watchdog = nil
            if !silentApps.isEmpty { silentApps = [] }
        } else if watchdog == nil {
            watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500))
                    self?.checkTaps()
                }
            }
        }
    }

    /// Destroys every tap and aggregate device (apps go back to playing directly) and stops
    /// listening. Call on quit.
    func shutdown() {
        watchdog?.cancel()
        watchdog = nil
        for tap in taps.values { tap.invalidate() }
        taps.removeAll()
        systemListeners.forEach { $0.remove() }
        systemListeners = []
        processListeners.values.forEach { $0.remove() }
        processListeners = [:]
        silentApps = []
        isStarted = false
    }

    // MARK: Levels

    func volumeSetting(for id: String) -> AppVolumeSetting {
        settings[id] ?? AppVolumeSetting()
    }

    /// Sets an app's level (0…1.5). Values within 3 % of 100 % snap to 100 %, which removes the tap.
    func setLevel(_ level: Float, for id: String) {
        var current = volumeSetting(for: id)
        let clamped = min(max(level, 0), Self.maximumLevel)
        current.level = abs(clamped - 1) < 0.03 ? 1 : clamped
        store(current, for: id)
    }

    func toggleMute(_ id: String) {
        var current = volumeSetting(for: id)
        current.isMuted.toggle()
        store(current, for: id)
    }

    /// Back to 100 %, unmuted, untapped.
    func reset(_ id: String) {
        store(AppVolumeSetting(), for: id)
    }

    func resetAll() {
        settings.removeAll()
        failedSignatures.removeAll()
        lastError = nil
        reconcileTaps()
        updateVisibleApps()
    }

    private func store(_ setting: AppVolumeSetting, for id: String) {
        if setting.isNeutral {
            settings[id] = nil
            failedSignatures[id] = nil
        } else {
            settings[id] = setting
        }
        if let tap = taps[id], !setting.isNeutral {
            tap.setGain(setting.effectiveGain)
        } else {
            reconcileTaps()
        }
        updateVisibleApps()
    }

    // MARK: Process list

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    /// Re-reads Core Audio's process objects, regroups them by app and updates the taps.
    func refresh() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let objects = AudioHAL.objectIDs(AudioHAL.system, AudioHAL.address(kAudioHardwarePropertyProcessObjectList))
        var groups: [String: AudioApp] = [:]

        for object in objects {
            guard let pid = AudioHAL.get(object, AudioHAL.address(kAudioProcessPropertyPID), initial: pid_t(0)),
                  pid > 0, pid != ownPID else { continue }
            let bundleID = AudioHAL.string(object, AudioHAL.address(kAudioProcessPropertyBundleID))
            let isPlaying = (AudioHAL.get(object, AudioHAL.address(kAudioProcessPropertyIsRunningOutput), initial: UInt32(0)) ?? 0) != 0
            let owner = AudioAppOwner.resolve(pid: pid, bundleID: bundleID)
            if owner.pid == ownPID { continue }

            if var group = groups[owner.key] {
                group.processObjects.append(object)
                group.isPlaying = group.isPlaying || isPlaying
                groups[owner.key] = group
            } else {
                groups[owner.key] = AudioApp(
                    id: owner.key,
                    name: owner.name,
                    bundleID: owner.bundleID,
                    pid: owner.pid,
                    icon: owner.icon,
                    processObjects: [object],
                    isPlaying: isPlaying,
                    isBrowser: AudioAppOwner.isBrowser(owner.bundleID)
                )
            }
        }

        allApps = groups
        updateProcessListeners(objects)
        updateVisibleApps()
        reconcileTaps()
    }

    private func updateVisibleApps() {
        let visible = allApps.values
            .filter { $0.isPlaying || !volumeSetting(for: $0.id).isNeutral }
            .sorted { ($0.isPlaying ? 0 : 1, $0.name.localizedLowercase) < ($1.isPlaying ? 0 : 1, $1.name.localizedLowercase) }
        let changed = visible.map(\.id) != apps.map(\.id)
            || zip(visible, apps).contains { pair in
                pair.0.isPlaying != pair.1.isPlaying || pair.0.processObjects != pair.1.processObjects
            }
        if changed { apps = visible }
    }

    /// Listens to "is running output" on every process object so playback starting or
    /// stopping shows up without polling.
    private func updateProcessListeners(_ objects: [AudioObjectID]) {
        let current = Set(objects)
        for (object, listener) in processListeners where !current.contains(object) {
            listener.remove()
            processListeners[object] = nil
        }
        for object in objects where processListeners[object] == nil {
            processListeners[object] = AudioPropertyListener(
                object: object,
                address: AudioHAL.address(kAudioProcessPropertyIsRunningOutput),
                handler: { [weak self] in self?.scheduleRefresh() }
            )
        }
    }

    // MARK: Taps

    /// Makes the set of taps match the settings: one per app that isn't at 100 %, routed to the
    /// current default output. Rebuilds a tap when the app's processes or the output change.
    private func reconcileTaps() {
        guard #available(macOS 14.2, *) else { return }
        let outputID = AudioHAL.defaultDevice(.output)
        let outputUID = AudioHAL.deviceUID(outputID)

        for (id, tap) in taps {
            let processes = allApps[id]?.processObjects.sorted()
            if volumeSetting(for: id).isNeutral || processes == nil || processes != tap.processObjects || tap.outputUID != outputUID {
                tap.invalidate()
                taps[id] = nil
            }
        }

        guard let outputUID else { return }
        for (id, setting) in settings where !setting.isNeutral {
            guard let app = allApps[id] else { continue }
            if let tap = taps[id] {
                tap.setGain(setting.effectiveGain)
                continue
            }
            let processes = app.processObjects.sorted()
            let signature = "\(processes)|\(outputUID)"
            guard failedSignatures[id] != signature else { continue }
            do {
                taps[id] = try AppVolumeTap(processObjects: processes, outputDeviceID: outputID, outputUID: outputUID,
                                            name: app.name, gain: setting.effectiveGain)
                failedSignatures[id] = nil
                lastError = nil
            } catch {
                failedSignatures[id] = signature
                lastError = "\(app.name): \(error.localizedDescription)"
            }
        }

        let stillSilent = silentApps.filter { taps[$0] != nil }
        if stillSilent != silentApps { silentApps = stillSilent }
        updateWatchdog()
    }

    /// Flags taps that have delivered only silence for a while although the app is playing.
    private func checkTaps() {
        let now = Date()
        let silent = Set(taps.compactMap { id, tap -> String? in
            guard !tap.hasSignal,
                  now.timeIntervalSince(tap.startedAt) > 4,
                  allApps[id]?.isPlaying == true else { return nil }
            return id
        })
        if silent != silentApps { silentApps = silent }
    }
}

/// Works out which app a Core Audio process belongs to.
enum AudioAppOwner {
    struct Owner {
        let key: String
        let name: String
        let bundleID: String?
        let pid: pid_t
        let icon: NSImage?

        init(_ app: NSRunningApplication) {
            key = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            name = app.localizedName ?? app.bundleIdentifier ?? "App"
            bundleID = app.bundleIdentifier
            pid = app.processIdentifier
            icon = app.icon
        }

        init(key: String, name: String, bundleID: String?, pid: pid_t, icon: NSImage?) {
            self.key = key
            self.name = name
            self.bundleID = bundleID
            self.pid = pid
            self.icon = icon
        }
    }

    private static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "org.chromium.Chromium",
        "app.zen-browser.zen", "com.kagi.kagimacOS",
    ]

    static func isBrowser(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return browserBundleIDs.contains(bundleID)
    }

    /// The app to show for a process: the process macOS holds responsible for it (how Activity
    /// Monitor attributes helpers), else the process itself if it's an app, else the running
    /// app whose bundle ID prefixes the helper's ("com.google.Chrome.helper" → Chrome).
    @MainActor
    static func resolve(pid: pid_t, bundleID: String?) -> Owner {
        if let responsible = responsiblePID(pid), responsible > 0, responsible != pid,
           let app = NSRunningApplication(processIdentifier: responsible), app.activationPolicy != .prohibited {
            return Owner(app)
        }
        if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy != .prohibited {
            return Owner(app)
        }
        if let bundleID {
            let parent = NSWorkspace.shared.runningApplications
                .filter { app in
                    guard app.activationPolicy == .regular, let id = app.bundleIdentifier else { return false }
                    return bundleID.hasPrefix(id + ".")
                }
                .max { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }
            if let parent { return Owner(parent) }
        }
        if let app = NSRunningApplication(processIdentifier: pid) {
            return Owner(app)
        }
        return Owner(key: bundleID ?? "pid:\(pid)", name: processName(pid) ?? bundleID ?? "Process \(pid)",
                     bundleID: bundleID, pid: pid, icon: nil)
    }

    private static func processName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    private typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t

    /// libsystem's `responsibility_get_pid_responsible_for_pid`, looked up at run time because it
    /// has no public header. Nil if it ever disappears; the fallbacks above still work.
    private static let responsibleFunction: ResponsibleFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: ResponsibleFunction.self)
    }()

    private static func responsiblePID(_ pid: pid_t) -> pid_t? {
        responsibleFunction.map { $0(pid) }
    }
}
