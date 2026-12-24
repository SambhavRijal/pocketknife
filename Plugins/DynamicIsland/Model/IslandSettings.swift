import Foundation
import Observation

/// The island's settings, saved as one JSON value so they can be exported, imported and reset
/// as a whole. Every change applies at once: the controller starts or stops sources and
/// redraws the windows.
@Observable
@MainActor
final class IslandSettings {
    static let shared = IslandSettings()

    private static let key = "island.config"
    /// Set once the v2 defaults (smooth motion, all displays) have been applied to old settings.
    private static let migrationKey = "island.migratedV2"

    /// Set once saved widths have been replaced by the width of the smaller design.
    private static let sizeKey = "island.migratedV3"

    /// Set once the too narrow width of 1.0.7 has been replaced.
    private static let roomKey = "island.migratedV4"

    var config: IslandConfig {
        didSet {
            guard config != oldValue else { return }
            save()
            // Remembering a tab happens on every tab click and changes nothing else, so it
            // mustn't rebuild the windows or restart sources.
            var before = oldValue
            before.lastPanel = config.lastPanel
            guard config != before else { return }
            IslandController.shared.settingsChanged(from: oldValue)
        }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(IslandConfig.self, from: data) {
            var migrated = saved
            if !UserDefaults.standard.bool(forKey: Self.migrationKey) {
                // The old defaults were a bouncy spring and the built-in display only.
                if migrated.motion == .apple { migrated.motion = .smooth }
                if migrated.displays == .builtIn { migrated.displays = .all }
                UserDefaults.standard.set(true, forKey: Self.migrationKey)
            }
            if !UserDefaults.standard.bool(forKey: Self.sizeKey) {
                // Text and buttons got smaller; an old width would leave them lost in empty space.
                migrated.openWidth = IslandConfig().openWidth
                UserDefaults.standard.set(true, forKey: Self.sizeKey)
            }
            if !UserDefaults.standard.bool(forKey: Self.roomKey) {
                // Only the old standard width: one picked in Settings stays.
                if migrated.openWidth == 370 { migrated.openWidth = IslandConfig().openWidth }
                UserDefaults.standard.set(true, forKey: Self.roomKey)
            }
            config = migrated
            if migrated != saved { save() }
        } else {
            UserDefaults.standard.set(true, forKey: Self.migrationKey)
            UserDefaults.standard.set(true, forKey: Self.sizeKey)
            UserDefaults.standard.set(true, forKey: Self.roomKey)
            config = .preset(.minimal)
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    func options(_ kind: ActivityKind) -> KindOptions { config[kind] }
    func isOn(_ kind: ActivityKind) -> Bool { config.enabled && config[kind].isOn }

    func apply(_ preset: IslandPreset) {
        guard preset != .custom else { return }
        config.applyKinds(of: preset)
    }

    enum Section: String, CaseIterable, Identifiable {
        case activities, look, behaviour, layout, features
        var id: String { rawValue }
        var title: String {
            switch self {
            case .activities: "Activities"
            case .look: "Look"
            case .behaviour: "Behaviour"
            case .layout: "Layout"
            case .features: "Feature options"
            }
        }
    }

    /// Puts one part of the settings back to its defaults.
    func reset(_ section: Section) {
        let fresh = IslandConfig.preset(.minimal)
        var c = config
        switch section {
        case .activities:
            c.kinds = fresh.kinds
            c.priority = fresh.priority
        case .look:
            c.builtInStyle = fresh.builtInStyle; c.externalStyle = fresh.externalStyle
            c.expandedWidth = fresh.expandedWidth; c.openWidth = fresh.openWidth
            c.openMinHeight = fresh.openMinHeight; c.pillSize = fresh.pillSize
            c.pillExtraWidth = fresh.pillExtraWidth; c.pillAtRest = fresh.pillAtRest
            c.smallNotchWidth = fresh.smallNotchWidth; c.smallNotchHeight = fresh.smallNotchHeight; c.textScale = fresh.textScale; c.glow = fresh.glow
            c.magnetic = fresh.magnetic; c.outlineProgress = fresh.outlineProgress; c.companion = fresh.companion
            c.motion = fresh.motion; c.shadow = fresh.shadow; c.rest = fresh.rest
            c.privacyDots = fresh.privacyDots
        case .behaviour:
            c.openTrigger = fresh.openTrigger; c.hoverDelay = fresh.hoverDelay; c.closeDelay = fresh.closeDelay
            c.clickOutsideCloses = fresh.clickOutsideCloses; c.swipeToDismiss = fresh.swipeToDismiss
            c.swipeToSwitch = fresh.swipeToSwitch; c.hapticOnOpen = fresh.hapticOnOpen
            c.displays = fresh.displays; c.fullScreen = fresh.fullScreen; c.hideFromCapture = fresh.hideFromCapture
            c.avoidMenuBarIcons = fresh.avoidMenuBarIcons
        case .layout:
            c.panelOrder = fresh.panelOrder; c.hiddenPanels = fresh.hiddenPanels; c.defaultPanel = fresh.defaultPanel
            c.rememberTab = fresh.rememberTab; c.lastPanel = fresh.lastPanel
        case .features:
            c.nowPlaying = fresh.nowPlaying; c.hud = fresh.hud; c.battery = fresh.battery
            c.bluetooth = fresh.bluetooth; c.timer = fresh.timer; c.notifications = fresh.notifications
            c.calendar = fresh.calendar; c.shelf = fresh.shelf; c.downloads = fresh.downloads
            c.runaway = fresh.runaway; c.inbox = fresh.inbox
            c.announceEveryCopy = fresh.announceEveryCopy
        }
        config = c
    }

    func resetAll() {
        config = .preset(.minimal)
    }

    func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(config)
    }

    func importData(_ data: Data) throws {
        config = try JSONDecoder().decode(IslandConfig.self, from: data)
    }
}
