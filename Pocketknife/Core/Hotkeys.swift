import KeyboardShortcuts
import PocketknifeKit

extension KeyboardShortcuts.Name {
    /// One recordable global shortcut per tool. No defaults, so nothing clashes
    /// with your existing shortcuts until you set one in Settings ▸ Tools.
    static func tool(_ id: ToolID) -> Self {
        Self("tool.\(id.rawValue)")
    }
}

@MainActor
enum Hotkeys {
    static func registerAll() {
        for tool in ToolID.allCases {
            KeyboardShortcuts.onKeyUp(for: .tool(tool)) {
                Task { @MainActor in
                    ToolRunner.shared.run(tool, from: .hotkey)
                }
            }
        }
    }
}
