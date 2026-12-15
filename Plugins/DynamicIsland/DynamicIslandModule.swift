import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

extension SettingsPane {
    static let dynamicIsland = SettingsPane(
        id: "dynamicIsland", title: "Dynamic Island",
        subtitle: "The live island around the notch: what it shows and how it behaves.",
        symbol: "capsule.fill", color: .black, section: .tools, order: 35
    ) {
        IslandSettingsView()
    }
}

@MainActor
final class DynamicIslandModule: PocketknifeModule {
    let id = "dynamicIsland"
    let name = "Dynamic Island"
    let summary = "A live island around the notch"
    let symbol = "capsule.fill"
    let color: Color = .indigo

    var utilities: [UtilityItem] {
        [UtilityItem(id: "dynamicIsland", title: name, subtitle: summary, symbol: symbol,
                     color: color, shortcut: KeyboardShortcuts.Name.islandToggle.rawValue, order: 32) {
            IslandUtilityPanel()
        }]
    }

    var settingsPanes: [SettingsPane] { [.dynamicIsland] }

    var quickPanelItems: [QuickPanelItem] {
        [
            QuickPanelItem(id: "island.open", title: "Open Island", symbol: "capsule.fill", color: .indigo) {
                IslandCenter.shared.toggleExpanded()
            },
            QuickPanelItem(id: "island.timer5", title: "5-min Timer", symbol: "timer", color: .orange) {
                TimerSource.shared.startCountdown(minutes: 5)
            },
            QuickPanelItem(id: "island.pomodoro", title: "Pomodoro", symbol: "leaf.fill", color: .green) {
                TimerSource.shared.startPomodoro()
            },
            QuickPanelItem(id: "island.clearShelf", title: "Clear Shelf", symbol: "tray", color: .blue) {
                ShelfStore.shared.clear()
            },
        ]
    }

    func start() {
        IslandController.shared.start()
    }

    func stop() {
        IslandController.shared.stop()
    }
}
