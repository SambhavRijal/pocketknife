import Foundation
import Observation

/// User preferences for tools (enable/disable), persisted in UserDefaults.
@Observable
@MainActor
public final class ToolSettings {
    public static let shared = ToolSettings()

    private static let disabledKey = "disabledTools"
    private static let cleaningKey = "cleaningSeconds"

    /// How long Clean Keyboard / Clean Screen keep the keyboard locked.
    public var cleaningSeconds: Int {
        didSet {
            UserDefaults.standard.set(cleaningSeconds, forKey: Self.cleaningKey)
        }
    }

    private var disabled: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(disabled), forKey: Self.disabledKey)
        }
    }

    private init() {
        disabled = Set(UserDefaults.standard.stringArray(forKey: Self.disabledKey) ?? [])
        let savedSeconds = UserDefaults.standard.integer(forKey: Self.cleaningKey)
        cleaningSeconds = savedSeconds > 0 ? savedSeconds : 60
    }

    public func isEnabled(_ tool: ToolID) -> Bool {
        !disabled.contains(tool.rawValue)
    }

    public func setEnabled(_ tool: ToolID, _ enabled: Bool) {
        if enabled {
            disabled.remove(tool.rawValue)
        } else {
            disabled.insert(tool.rawValue)
        }
    }

    public func enabledTools(in group: ToolGroup) -> [ToolID] {
        ToolID.tools(in: group).filter { isEnabled($0) }
    }
}
