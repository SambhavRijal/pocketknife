import AppKit

/// Helpers for the `MenuBarExtra` window-style popover.
@MainActor
enum MenuBarPopover {
    /// Where the popover was when it was last dismissed (Camera Mirror drops down from there).
    private(set) static var lastFrame: NSRect?

    /// Closes the popover, e.g. before a tool takes over the screen.
    /// SwiftUI has no API for this, so we close the MenuBarExtra's own window.
    static func dismiss() {
        for window in NSApp.windows where window.isVisible && String(describing: type(of: window)).contains("MenuBarExtra") {
            lastFrame = window.frame
            window.close()
        }
    }
}
