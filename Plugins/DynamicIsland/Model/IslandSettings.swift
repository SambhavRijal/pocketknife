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

    var config: IslandConfig {
        didSet {
            guard config != oldValue else { return }
            save()
            IslandController.shared.settingsChanged(from: oldValue)
        }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(IslandConfig.self, from: data) {
            config = saved
        } else {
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
            c.expandedWidth = fresh.expandedWidth; c.textScale = fresh.textScale; c.glow = fresh.glow
            c.motion = fresh.motion; c.shadow = fresh.shadow; c.rest = fresh.rest
        case .behaviour:
            c.openTrigger = fresh.openTrigger; c.hoverDelay = fresh.hoverDelay; c.closeDelay = fresh.closeDelay
            c.clickOutsideCloses = fresh.clickOutsideCloses; c.swipeToDismiss = fresh.swipeToDismiss
            c.swipeToSwitch = fresh.swipeToSwitch; c.hapticOnOpen = fresh.hapticOnOpen
            c.displays = fresh.displays; c.fullScreen = fresh.fullScreen; c.hideFromCapture = fresh.hideFromCapture
        case .layout:
            c.panelOrder = fresh.panelOrder; c.hiddenPanels = fresh.hiddenPanels; c.defaultPanel = fresh.defaultPanel
        case .features:
            c.nowPlaying = fresh.nowPlaying; c.hud = fresh.hud; c.battery = fresh.battery
            c.bluetooth = fresh.bluetooth; c.timer = fresh.timer; c.notifications = fresh.notifications
            c.calendar = fresh.calendar; c.shelf = fresh.shelf; c.downloads = fresh.downloads
            c.runaway = fresh.runaway; c.inbox = fresh.inbox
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
