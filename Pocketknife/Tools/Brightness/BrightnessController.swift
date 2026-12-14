import AppKit
import Observation
import PocketknifeKit

/// Brightness for every connected display, each through the best route it supports:
/// DisplayServices for Apple panels, DDC/CI for external monitors that answer it, and gamma
/// dimming for everything else.
///
/// Call `start()` before showing the panel (it's idempotent) and `restoreAll()` when the app
/// quits, so software-dimmed displays get their normal gamma back.
@Observable
@MainActor
final class BrightnessController {
    static let shared = BrightnessController()

    /// How a display's brightness is changed.
    enum Method: Equatable {
        /// Still finding out whether the monitor speaks DDC/CI.
        case checking
        /// DisplayServices: the built-in panel or an Apple external display.
        case appleNative
        /// DDC/CI over the display cable.
        case ddc
        /// Gamma-table dimming.
        case software

        var isHardware: Bool { self == .appleNative || self == .ddc }
    }

    struct Display: Identifiable, Equatable {
        let id: CGDirectDisplayID
        var name: String
        let isBuiltIn: Bool
        var method: Method
        /// 0...1 as shown on the slider.
        var level: Double
    }

    private(set) var displays: [Display] = []
    /// Moves every slider together.
    private(set) var syncAll: Bool

    @ObservationIgnored private var ddcDisplays: [CGDirectDisplayID: DDCDisplay] = [:]
    /// Software-dimming levels, kept across re-enumerations so they can be re-applied after
    /// the system resets gamma tables.
    @ObservationIgnored private var softwareLevels: [CGDirectDisplayID: Double] = [:]
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastUserChange = Date.distantPast

    private static let syncAllKey = "Brightness.syncAll"
    private static let softwareOnlyKey = "Brightness.softwareOnly"
    /// Where a DDC monitor's slider switches from software dimming (below) to the backlight (above).
    static let combinedSwitchover = 0.5

    /// External displays (by name) the user switched to software dimming, e.g. monitors that
    /// accept DDC/CI brightness but ignore it because a picture mode locks the backlight.
    @ObservationIgnored private var softwareOnly: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: BrightnessController.softwareOnlyKey) ?? [])

    func usesSoftwareByChoice(_ display: Display) -> Bool {
        softwareOnly.contains(display.name)
    }

    private static let hardwareOnlyKey = "Brightness.hardwareOnly"

    /// External displays (by name) set to backlight-only: the whole slider drives DDC/CI and the
    /// picture is never darkened in software. For monitors whose DDC brightness really works.
    @ObservationIgnored private var hardwareOnly: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: BrightnessController.hardwareOnlyKey) ?? [])

    func usesHardwareOnly(_ display: Display) -> Bool {
        hardwareOnly.contains(display.name)
    }

    /// Switches a DDC monitor between backlight-only and combined (backlight + software) dimming.
    func setHardwareOnly(_ on: Bool, for id: CGDirectDisplayID) {
        guard let index = displays.firstIndex(where: { $0.id == id }), !displays[index].isBuiltIn else { return }
        let name = displays[index].name
        if on {
            hardwareOnly.insert(name)
            softwareOnly.remove(name)
        } else {
            hardwareOnly.remove(name)
        }
        UserDefaults.standard.set(Array(hardwareOnly), forKey: Self.hardwareOnlyKey)
        UserDefaults.standard.set(Array(softwareOnly), forKey: Self.softwareOnlyKey)
        if displays[index].method == .ddc {
            // Re-apply the current slider position under the new mode.
            apply(displays[index].level, to: id)
        } else {
            setUseSoftware(false, for: id)
        }
    }

    /// Switches an external display between DDC/CI and software dimming, and remembers it.
    func setUseSoftware(_ on: Bool, for id: CGDirectDisplayID) {
        guard let index = displays.firstIndex(where: { $0.id == id }), !displays[index].isBuiltIn else { return }
        let name = displays[index].name
        if on {
            softwareOnly.insert(name)
            hardwareOnly.remove(name)
            UserDefaults.standard.set(Array(hardwareOnly), forKey: Self.hardwareOnlyKey)
        } else {
            softwareOnly.remove(name)
        }
        UserDefaults.standard.set(Array(softwareOnly), forKey: Self.softwareOnlyKey)

        if on {
            // Put the monitor's own backlight to full so the software level is the only dimming.
            ddcDisplays[id]?.setLevel(1)
            ddcDisplays[id] = nil
            let level = displays[index].level
            displays[index].method = .software
            softwareLevels[id] = level
            GammaDimmer.apply(level, to: id)
        } else {
            softwareLevels[id] = nil
            GammaDimmer.restore(id)
            displays[index].method = .checking
            reload()
        }
    }

    private struct ProbeResult: Sendable {
        let display: DDCDisplay
        let level: Double
    }

    private init() {
        syncAll = UserDefaults.standard.bool(forKey: Self.syncAllKey)
    }

    // MARK: Lifecycle

    /// Lists the displays and starts watching for display changes. Safe to call every time the
    /// panel appears; later calls just refresh the Apple panels' levels.
    func start() {
        guard screenObserver == nil else {
            refreshAppleLevels()
            return
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in BrightnessController.shared.scheduleReload() }
        }
        reload()
    }

    /// Puts every software-dimmed display back to its normal gamma. Call from
    /// `applicationWillTerminate`.
    func restoreAll() {
        GammaDimmer.restoreAll()
        softwareLevels.removeAll()
        for index in displays.indices where displays[index].method == .software {
            displays[index].level = 1
        }
    }

    // MARK: Changing brightness

    /// Sets one display's level (0...1), or every display's when Sync all is on.
    func setLevel(_ level: Double, for id: CGDirectDisplayID) {
        let clamped = min(max(level, 0), 1)
        lastUserChange = Date()
        if syncAll {
            for display in displays { apply(clamped, to: display.id) }
        } else {
            apply(clamped, to: id)
        }
    }

    /// Sets one display's level (0...1) whatever Sync all says, e.g. from a radial menu action
    /// aimed at one monitor. Returns false while that display is still being checked.
    @discardableResult
    func setLevel(_ level: Double, onlyFor id: CGDirectDisplayID) -> Bool {
        guard let display = displays.first(where: { $0.id == id }), display.method != .checking else { return false }
        lastUserChange = Date()
        apply(min(max(level, 0), 1), to: id)
        return true
    }

    func setSyncAll(_ on: Bool) {
        syncAll = on
        UserDefaults.standard.set(on, forKey: Self.syncAllKey)
        // Line everything up with the first display that's ready.
        if on, let leader = displays.first(where: { $0.method != .checking }) {
            setLevel(leader.level, for: leader.id)
        }
    }

    /// Re-reads the Apple panels, which can also change from the keyboard or Control Center.
    /// Skipped right after the user moved a slider so it doesn't fight the drag.
    func refreshAppleLevels() {
        guard Date().timeIntervalSince(lastUserChange) > 1.5 else { return }
        for index in displays.indices where displays[index].method == .appleNative {
            if let level = DisplayServicesBridge.brightness(of: displays[index].id),
               abs(level - displays[index].level) > 0.005 {
                displays[index].level = level
            }
        }
    }

    private func apply(_ level: Double, to id: CGDirectDisplayID) {
        guard let index = displays.firstIndex(where: { $0.id == id }) else { return }
        switch displays[index].method {
        case .checking:
            return
        case .appleNative:
            DisplayServicesBridge.setBrightness(level, of: id)
        case .ddc:
            // Combined dimming (MonitorControl's approach): the top part of the slider drives the
            // monitor's backlight over DDC/CI, the bottom part darkens the picture in software.
            // Monitors that accept DDC but ignore it still visibly dim through the bottom part.
            let split = Self.combinedSwitchover
            if hardwareOnly.contains(displays[index].name) {
                ddcDisplays[id]?.setLevel(level)
                if softwareLevels.removeValue(forKey: id) != nil { GammaDimmer.restore(id) }
            } else if level >= split {
                ddcDisplays[id]?.setLevel((level - split) / (1 - split))
                if softwareLevels.removeValue(forKey: id) != nil { GammaDimmer.restore(id) }
            } else {
                ddcDisplays[id]?.setLevel(0)
                let software = level / split
                softwareLevels[id] = software
                GammaDimmer.apply(software, to: id)
            }
        case .software:
            softwareLevels[id] = level
            GammaDimmer.apply(level, to: id)
        }
        displays[index].level = level
    }

    // MARK: Enumeration

    /// Display changes arrive in bursts; wait for them to settle before re-listing.
    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    /// Lists the screens, picks a method for each, and probes external monitors for DDC/CI
    /// in the background.
    func reload() {
        generation += 1
        let currentGeneration = generation
        let previous = Dictionary(displays.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var items: [Display] = []
        var toProbe: [CGDirectDisplayID] = []

        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let id = CGDirectDisplayID(number.uint32Value)
            guard !items.contains(where: { $0.id == id }) else { continue }
            let isBuiltIn = CGDisplayIsBuiltin(id) != 0
            let old = previous[id]
            var item = Display(id: id, name: screen.localizedName, isBuiltIn: isBuiltIn,
                               method: old?.method ?? .checking, level: old?.level ?? 1)

            if DisplayServicesBridge.canControl(id), let level = DisplayServicesBridge.brightness(of: id) {
                item.method = .appleNative
                item.level = level
            } else if isBuiltIn || softwareOnly.contains(item.name) {
                item.method = .software
                item.level = softwareLevels[id] ?? 1
            } else {
                // Keep showing the last known method while we re-check the monitor.
                if item.method == .software { item.level = softwareLevels[id] ?? 1 }
                toProbe.append(id)
            }
            items.append(item)
        }

        // Forget displays that went away.
        let present = Set(items.map(\.id))
        for id in softwareLevels.keys where !present.contains(id) {
            softwareLevels[id] = nil
            GammaDimmer.forget(id)
        }
        for id in ddcDisplays.keys where !present.contains(id) {
            ddcDisplays[id] = nil
        }

        displays = items

        // The system may have reset gamma tables while reconfiguring; put our dimming back.
        for item in items where item.method == .software && item.level < 1 {
            GammaDimmer.apply(item.level, to: item.id)
        }
        // Same for the software half of combined dimming on DDC monitors.
        for item in items where item.method == .ddc {
            if let software = softwareLevels[item.id], software < 1 {
                GammaDimmer.apply(software, to: item.id)
            }
        }

        guard !toProbe.isEmpty else { return }
        Task.detached(priority: .userInitiated) { [toProbe] in
            let services = DDCDiscovery.externalServices()
            let matched = DDCDiscovery.match(services, to: toProbe)
            var results: [CGDirectDisplayID: ProbeResult] = [:]
            for (id, display) in matched {
                if let level = display.probe() {
                    results[id] = ProbeResult(display: display, level: level)
                }
            }
            await BrightnessController.shared.finishProbe(results, probed: toProbe, generation: currentGeneration)
        }
    }

    private func finishProbe(_ results: [CGDirectDisplayID: ProbeResult], probed: [CGDirectDisplayID], generation probeGeneration: Int) {
        guard probeGeneration == generation else { return }
        for id in probed {
            guard let index = displays.firstIndex(where: { $0.id == id }) else { continue }
            if let result = results[id] {
                ddcDisplays[id] = result.display
                if softwareLevels.removeValue(forKey: id) != nil {
                    GammaDimmer.restore(id)
                }
                displays[index].method = .ddc
                // Map the backlight reading onto the top half of the combined slider.
                displays[index].level = hardwareOnly.contains(displays[index].name)
                    ? result.level
                    : Self.combinedSwitchover + result.level * (1 - Self.combinedSwitchover)
            } else {
                ddcDisplays[id] = nil
                displays[index].method = .software
                displays[index].level = softwareLevels[id] ?? 1
                if displays[index].level < 1 {
                    GammaDimmer.apply(displays[index].level, to: id)
                }
            }
        }
    }
}
