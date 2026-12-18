import AppKit
import PocketknifeKit

/// Entry point of the Screen Translate tool bundle (`NSPrincipalClass` in its Info.plist).
@objc(PKScreenTranslatePlugin)
final class ScreenTranslatePlugin: NSObject, PocketknifePluginEntry {
    @MainActor static func makeModules() -> [any PocketknifeModule] {
        [ScreenTranslateModule()]
    }
}
