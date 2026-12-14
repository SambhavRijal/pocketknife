import AppKit
import PocketknifeKit

/// Entry point of the Quick Panel tool bundle (`NSPrincipalClass` in its Info.plist).
@objc(PKQuickPanelPlugin)
final class QuickPanelPlugin: NSObject, PocketknifePluginEntry {
    @MainActor static func makeModules() -> [any PocketknifeModule] {
        [QuickPanelModule()]
    }
}
