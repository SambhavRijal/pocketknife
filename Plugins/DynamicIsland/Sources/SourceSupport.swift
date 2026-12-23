import Foundation

extension IslandSource {
    /// True when `kind` really is off (its switch, the island's switch, or Pocketknife quitting), and
    /// false when `stop()` only comes before a `start()`, as it does after the Mac wakes. What the user
    /// made, like timers and shelf files, is thrown away only in the first case.
    func isReallyOff(_ kind: ActivityKind) -> Bool {
        let config = IslandSettings.shared.config
        return !IslandController.shared.isRunning || !config.enabled || !config[kind].isOn
    }
}
