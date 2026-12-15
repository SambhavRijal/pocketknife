import AppKit
import PocketknifeKit

/// Entry point of the Dynamic Island tool bundle (`NSPrincipalClass` in its Info.plist).
@objc(PKDynamicIslandPlugin)
final class DynamicIslandPlugin: NSObject, PocketknifePluginEntry {
    @MainActor static func makeModules() -> [any PocketknifeModule] {
        [DynamicIslandModule()]
    }
}
