import AppKit
import SwiftUI
import PocketknifeKit

/// Which Settings page is showing. Shared so the window can be opened on a given page.
@Observable
@MainActor
final class SettingsRouter {
    static let shared = SettingsRouter()
    var selection: SettingsPane = .overview
    private init() {}
}

/// Owns the Settings window. A hand-managed NSWindow is more reliable than
/// SwiftUI's `Settings` scene in a Dock-less (LSUIElement) menu bar app,
/// where the scene's window often opens behind other apps.
///
/// While the window is open Pocketknife shows a Dock icon and appears in ⌘-Tab, so the
/// window can be reached again after System Settings (or any other app) covers it.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    /// Set while the user is granting a permission that makes macOS quit and reopen the app,
    /// so Settings comes back on the Permissions page after the relaunch.
    private static let reopenKey = "settings.reopenAfterRelaunch"

    private override init() {}

    var isVisible: Bool { window?.isVisible == true }

    func show(pane: SettingsPane? = nil) {
        if let pane { SettingsRouter.shared.selection = pane }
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
            window.delegate = self
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.removeObject(forKey: Self.reopenKey)
        // Back to a menu bar–only app once Settings is gone.
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - Surviving a permission relaunch

    /// Call before sending the user to System Settings for a permission that may relaunch the app.
    func rememberForRelaunch() {
        guard isVisible else { return }
        UserDefaults.standard.set(Date(), forKey: Self.reopenKey)
    }

    /// Call at launch: reopens Settings on the Permissions page if the app was relaunched
    /// while the user was granting a permission (within the last 15 minutes).
    func restoreAfterRelaunchIfNeeded() {
        let defaults = UserDefaults.standard
        guard let date = defaults.object(forKey: Self.reopenKey) as? Date else { return }
        defaults.removeObject(forKey: Self.reopenKey)
        guard Date().timeIntervalSince(date) < 15 * 60 else { return }
        show(pane: .permissions)
    }
}
