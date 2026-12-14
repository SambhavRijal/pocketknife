import Observation
import PocketknifeKit

/// App-wide UI state shared by the menu bar icon, the popover and the tools.
@Observable
@MainActor
final class AppState {
    static let shared = AppState()

    /// Toggle tools (Keep Awake, Lid-Closed Awake) that are currently on.
    private(set) var activeToggles: Set<ToolID> = []


    /// Set to a `MenuTab` raw value to switch the popover to that tab (e.g. the System Monitor
    /// tile opens the CPU tab). The popover clears it once handled.
    var requestedTab: String?

    /// Template image in Assets.xcassets: the Swiss Army knife, with a dot while a toggle is on.
    var menuBarImage: String {
        activeToggles.isEmpty ? "MenuBarIcon" : "MenuBarIconActive"
    }

    func isActive(_ tool: ToolID) -> Bool {
        activeToggles.contains(tool)
    }

    func setActive(_ tool: ToolID, _ active: Bool) {
        if active {
            activeToggles.insert(tool)
        } else {
            activeToggles.remove(tool)
        }
    }

    private init() {}
}
