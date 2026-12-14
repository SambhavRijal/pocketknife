import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MenuBarController.shared.start()  // first, so the main icon sits right of the pins
        Appearance.shared.applyTheme()
        Hotkeys.registerAll()
        Permissions.shared.refresh()
        LaunchAtLogin.shared.refresh()
        LidAwake.shared.checkOnLaunch()

        // Features that run in the background or own global shortcuts. Brightness and audio
        // start on first use instead (their tab, a pin or a radial action), so nothing probes
        // monitors over DDC or listens to Core Audio until it's needed.
        RadialMenuController.shared.start()
        if RadialMenuController.shared.slots.contains(where: { $0.kind == .brightness }) {
            BrightnessController.shared.start() // so a brightness action works straight away
        }
        WindowLayoutManager.shared.start()
        ClipboardHistory.shared.start()
        QuickPanel.shared.registerShortcut()
        Scratchpad.shared.registerShortcut()
        CleanURLService.shared.registerShortcut()
        CleanURLService.shared.start()
        StickyNotes.shared.restore()
        CleanupReminder.shared.checkOnLaunch()
        ScreenRecorder.shared.setUp()
        AppUpdates.shared.checkOnLaunchIfDue()
        SelfUpdater.shared.checkOnLaunchIfDue()
        MenuBarPins.shared.start()
        ScrollReverser.shared.start()
        KeyboardSoundEngine.shared.registerShortcut()
        KeyboardSoundEngine.shared.start()
        SettingsWindowController.shared.restoreAfterRelaunchIfNeeded()

        // Extra Quick Panel actions from the newer features.
        QuickPanelRegistry.extraItems += [
            QuickPanelItem(id: "clipboard", title: "Clipboard", symbol: "doc.on.clipboard.fill", color: .teal) {
                ClipboardWindowController.shared.show()
            },
            QuickPanelItem(id: "stickyNote", title: "New Note", symbol: "note.text.badge.plus", color: .yellow) {
                _ = StickyNotes.shared.newNote()
            },
            QuickPanelItem(id: "scrollReverser", title: "Scroll Reverser", symbol: "arrow.up.arrow.down", color: .mint) {
                let reverser = ScrollReverser.shared
                reverser.isEnabled.toggle()
                Toast.shared.show(reverser.isEnabled ? "Scroll Reverser on" : "Scroll Reverser off",
                                  message: reverser.needsAccessibility ? "Allow Accessibility in Settings ▸ Scroll Reverser." : nil,
                                  symbol: "arrow.up.arrow.down")
            },
            QuickPanelItem(id: "keyboardSounds", title: "Keyboard Sounds", symbol: "keyboard.fill", color: .orange) {
                KeyboardSoundEngine.shared.toggle()
            },
        ]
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

    /// Lets a running screen recording finish saving before the app quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ScreenRecorder.shared.handleTermination()
    }

    func applicationWillTerminate(_ notification: Notification) {
        KeepAwake.shared.stop()
        BrightnessController.shared.restoreAll()
        AppVolumeMixer.shared.shutdown()
        ClipboardHistory.shared.save()
        Scratchpad.shared.save()
        StickyNotes.shared.save()
        LidAwake.shared.prepareForQuit()
        CameraMirror.shared.close()
        if CleaningSession.shared.isActive {
            CleaningSession.shared.finish()
        }
        KeyboardSoundEngine.shared.stop()
    }
}
