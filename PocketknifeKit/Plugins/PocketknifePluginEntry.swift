import Foundation

/// The principal class of an installable tool bundle (`NSPrincipalClass` in its Info.plist).
///
/// ```swift
/// @objc(PKMyToolPlugin)
/// final class MyToolPlugin: NSObject, PocketknifePluginEntry {
///     @MainActor static func makeModules() -> [any PocketknifeModule] { [MyToolModule()] }
/// }
/// ```
///
/// A tool bundle's Info.plist also carries `PKPluginID` (its store id) and `PKKitAPI`
/// (`PocketknifeKitInfo.apiVersion` it was built against).
public protocol PocketknifePluginEntry: NSObjectProtocol {
    @MainActor static func makeModules() -> [any PocketknifeModule]
}
