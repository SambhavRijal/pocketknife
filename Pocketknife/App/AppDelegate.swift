import AppKit
import SwiftUI
import PocketknifeKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // What the shell offers modules (and PocketknifeKit) instead of its own types.
        PocketknifeHost.dismissPopover = { MenuBarPopover.dismiss() }
        PocketknifeHost.openSettings = { SettingsWindowController.shared.show(pane: $0) }
        PocketknifeHost.rememberSettingsForRelaunch = { SettingsWindowController.shared.rememberForRelaunch() }
        PocketknifeHost.popoverFrame = { MenuBarPopover.lastFrame }
        PocketknifeHost.requestTab = { AppState.shared.requestedTab = $0 }
        PocketknifeHost.isKeyboardLocked = { CleaningSession.shared.isActive || KeyboardLock.shared.isLocked }
        PocketknifeHost.isScreenRecording = { ScreenRecorder.shared.isRecording }

        // Modules next: the menu bar, hotkeys and Settings all read what they provide.
        ModuleRegistry.shared.registerBuiltIns()
        ToolStore.shared.loadInstalled() // tools installed from the Tool Store

        MenuBarController.shared.start()  // first on screen, so the main icon sits right of the pins
        Appearance.shared.applyTheme()
        Hotkeys.registerAll()
        Permissions.shared.refresh()
        LaunchAtLogin.shared.refresh()

        // Each feature's launch work (shortcuts, restoring state, background services) lives in
        // its module's `start()`. Brightness and audio start on first use instead (their tab, a
        // pin or a radial action), so nothing probes monitors or Core Audio until it's needed.
        ModuleRegistry.shared.startAll()

        SelfUpdater.shared.checkOnLaunchIfDue()
        MenuBarPins.shared.start()
        SettingsWindowController.shared.restoreAfterRelaunchIfNeeded()

        // Quietly check the store so Settings can badge available tool updates.
        Task { await ToolStore.shared.refreshCatalog(force: false) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Permissions.shared.refresh()
    }

    /// Clicking the Dock icon (shown while Settings is open) brings Settings back to the front.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if SettingsWindowController.shared.isVisible || !flag {
            SettingsWindowController.shared.show()
        }
        return true
    }

    /// Lets modules finish work before quitting (a screen recording saving its file).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ModuleRegistry.shared.shouldTerminate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        ModuleRegistry.shared.stopAll()
        // The display and audio tabs belong to the app shell, not a module.
        BrightnessController.shared.restoreAll()
        AppVolumeMixer.shared.shutdown()
    }
}
