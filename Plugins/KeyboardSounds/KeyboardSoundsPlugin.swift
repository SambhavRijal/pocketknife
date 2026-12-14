import AppKit
import PocketknifeKit

/// Entry point of the Keyboard Sounds tool bundle (`NSPrincipalClass` in its Info.plist).
@objc(PKKeyboardSoundsPlugin)
final class KeyboardSoundsPlugin: NSObject, PocketknifePluginEntry {
    @MainActor static func makeModules() -> [any PocketknifeModule] {
        [KeyboardSoundsModule()]
    }
}
