import SwiftUI
import PocketknifeKit

@main
struct PocketknifeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The menu bar icon and its panel are owned by `MenuBarController` (started from the
        // app delegate), so the panel stays open while alerts and other windows are in front.
        // SwiftUI still needs a scene; this one never shows a window.
        Settings {
            EmptyView()
        }
        .commands {
            // ⌘, (shown in the app menu while Settings is open) opens the real Settings window.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { SettingsWindowController.shared.show() }
                    .keyboardShortcut(",")
            }
        }
    }
}
