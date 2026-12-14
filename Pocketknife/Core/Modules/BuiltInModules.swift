import Foundation
import PocketknifeKit

/// The modules compiled into the app, in the order they register and start.
///
/// Order matters in two places: tile tools appear in this order within their tab, and Quick
/// Panel actions are offered in this order. Utility rows and Settings pages sort by their own
/// `order` instead.
@MainActor
enum BuiltInModules {
    static func make() -> [any PocketknifeModule] {
        [
            // Tile tools (popover tool tabs).
            GrabTextModule(),
            PinToScreenModule(),
            ScreenRulerModule(),
            ColorPickerModule(),
            QRScannerModule(),
            CameraMirrorModule(),
            WiFiModule(),
            CleaningModule(),
            KeepAwakeModule(),
            LidAwakeModule(),
            SystemMonitorModule(),
            BatteryHealthModule(),

            // Background features and utilities.
            RadialMenuModule(),
            WindowLayoutModule(),
            QuickPanelModule(),
            ScratchpadModule(),
            CleanURLModule(),
            ClipboardModule(),
            StickyNotesModule(),
            ScrollReverserModule(),
            KeyboardSoundsModule(),
            ScreenshotsModule(),
            ScreenRecordingModule(),
            AppUpdatesModule(),
            HomebrewModule(),
            CleanerModule(),
            UninstallerModule(),
            MediaToolsModule(),
        ]
    }
}

extension ModuleRegistry {
    func registerBuiltIns() {
        for module in BuiltInModules.make() {
            register(module)
        }
    }
}
