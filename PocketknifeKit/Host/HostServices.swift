import AppKit

/// A display the app's brightness control knows about.
public struct HostDisplay: Identifiable, Equatable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    /// 0…1 as shown on the Display tab's slider.
    public let level: Double

    public init(id: CGDirectDisplayID, name: String, level: Double) {
        self.id = id
        self.name = name
        self.level = level
    }
}

/// An app the per-app volume mixer can control.
public struct HostAudioApp: Identifiable, Equatable, Sendable {
    /// Mixer key: the owning app's bundle ID, or "pid:123".
    public let id: String
    public let bundleID: String?
    public let name: String

    public init(id: String, bundleID: String?, name: String) {
        self.id = id
        self.bundleID = bundleID
        self.name = name
    }
}

/// One app's level in the mixer.
public struct HostAppVolume: Equatable, Sendable {
    /// 0…1.5, where 1 is unchanged.
    public let level: Float
    public let isMuted: Bool

    public init(level: Float, isMuted: Bool) {
        self.level = level
        self.isMuted = isMuted
    }
}

/// Features of the app shell that installable tools can drive (the radial menu's actions, say).
/// The app fills these in at launch.
public extension PocketknifeHost {
    // Tools
    /// Runs a tile tool, with the same enable and permission checks as its tile.
    static var runTool: (ToolID, ToolRunSource) -> Void = { _, _ in }

    // Display brightness (the Display tab)
    /// Connected displays. Starts the brightness controller if it isn't running yet.
    static var displays: () -> [HostDisplay] = { [] }
    /// Sets one display's level. `false` while that display is still being probed.
    static var setDisplayLevel: (Double, CGDirectDisplayID) -> Bool = { _, _ in false }

    // Per-app volume (the Audio tab)
    static var isPerAppVolumeSupported: () -> Bool = { false }
    /// Apps the mixer sees. Starts the mixer if it isn't running yet.
    static var audioApps: () -> [HostAudioApp] = { [] }
    static var appVolume: (String) -> HostAppVolume = { _ in HostAppVolume(level: 1, isMuted: false) }
    static var setAppVolume: (Float, String) -> Void = { _, _ in }
    static var toggleAppMute: (String) -> Void = { _ in }
    static var resetAppVolume: (String) -> Void = { _ in }
}
