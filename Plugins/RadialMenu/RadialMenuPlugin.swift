import AppKit
import PocketknifeKit

/// Entry point of the Radial Menu tool bundle (`NSPrincipalClass` in its Info.plist).
@objc(PKRadialMenuPlugin)
final class RadialMenuPlugin: NSObject, PocketknifePluginEntry {
    @MainActor static func makeModules() -> [any PocketknifeModule] {
        [RadialMenuModule()]
    }
}
