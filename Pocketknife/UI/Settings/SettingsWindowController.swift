import AppKit
import SwiftUI

/// Owns the Settings window. A hand-managed NSWindow is more reliable than
/// SwiftUI's `Settings` scene in a Dock-less (LSUIElement) menu bar app,
/// where the scene's window often opens behind other apps.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    private init() {}

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView().pkAccent())
            // Pocketknife draws its own sidebar and page headers, so no SwiftUI toolbar or title.
            hosting.sceneBridgingOptions = []

            let window = NSWindow(contentViewController: hosting)
            window.title = "Pocketknife Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            // Content runs under a clear title bar; the traffic lights float over the sidebar.
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 900, height: 640))
            window.contentMinSize = NSSize(width: 820, height: 560)
            window.setFrameAutosaveName("PocketknifeSettings2")
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
