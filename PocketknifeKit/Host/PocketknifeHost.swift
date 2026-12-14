import AppKit

/// What the app shell offers to modules, so a tool never reaches into the shell's own types.
/// The app fills these in at launch, before any module starts.
@MainActor
public enum PocketknifeHost {
    /// Closes the menu bar popover.
    public static var dismissPopover: () -> Void = {}
    /// Opens the Settings window, on a page if one is given.
    public static var openSettings: (SettingsPane?) -> Void = { _ in }
    /// Brings Settings back after macOS relaunches the app for a permission.
    public static var rememberSettingsForRelaunch: () -> Void = {}
    /// Where the popover was last shown, for windows that open beside it.
    public static var popoverFrame: () -> NSRect? = { nil }
    /// Switches the popover to a tab by its raw value (e.g. "cpu").
    public static var requestTab: (String) -> Void = { _ in }
    /// Clean Keyboard / Clean Screen has the keyboard locked right now.
    public static var isKeyboardLocked: () -> Bool = { false }
    /// A screen recording is running right now.
    public static var isScreenRecording: () -> Bool = { false }
}
