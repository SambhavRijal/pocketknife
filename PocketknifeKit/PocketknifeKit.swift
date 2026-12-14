// Everything tools need comes through PocketknifeKit, including KeyboardShortcuts: it's linked
// into this framework only, so the app and every tool bundle share one shortcut registry.
@_exported import KeyboardShortcuts

public enum PocketknifeKitInfo {
    /// Bumped whenever a change would break already-built tool bundles. A tool bundle declares
    /// the version it was built against (`PKKitAPI` in its Info.plist); the app only loads
    /// bundles whose version matches its own.
    public static let apiVersion = 1
}
