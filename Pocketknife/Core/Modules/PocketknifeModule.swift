import AppKit
import Observation
import SwiftUI
import PocketknifeKit

/// One feature of Pocketknife: a tile tool, a utility, a background service, or a mix.
///
/// Everything the app shows for a feature comes from its module: tiles in the popover's tool
/// tabs, rows in the Utilities tab, pages in Settings and actions in the Quick Panel. The shell
/// (menu bar, popover, Settings window) only reads `ModuleRegistry`, so adding a feature means
/// adding a module, not editing switch statements across the app.
///
/// Built-in modules are listed in `BuiltInModules`. Installable modules will be loaded from
/// bundles and registered the same way.
@MainActor
protocol PocketknifeModule: AnyObject {
    /// Stable id, also the store id later (e.g. "keyboardSounds"). Never change it once shipped.
    var id: String { get }
    var name: String { get }
    var summary: String { get }
    var symbol: String { get }
    var color: Color { get }

    /// Tiles in the popover's tool tabs (also runnable by hotkey, radial menu and Quick Panel).
    var tools: [ToolDescriptor] { get }
    /// Rows in the popover's Utilities tab.
    var utilities: [UtilityItem] { get }
    /// Pages in the Settings sidebar.
    var settingsPanes: [SettingsPane] { get }
    /// Extra actions offered to the Quick Panel (tools are added there automatically).
    var quickPanelItems: [QuickPanelItem] { get }

    /// App launch: register shortcuts, restore state, start background work.
    func start()
    /// App quit: save, and put back anything the module changed on the system.
    func stop()
    /// Asked once before quitting. Return `.terminateLater` to finish work first, then call
    /// `NSApp.reply(toApplicationShouldTerminate:)` yourself.
    func shouldTerminate() -> NSApplication.TerminateReply
}

extension PocketknifeModule {
    var tools: [ToolDescriptor] { [] }
    var utilities: [UtilityItem] { [] }
    var settingsPanes: [SettingsPane] { [] }
    var quickPanelItems: [QuickPanelItem] { [] }
    func start() {}
    func stop() {}
    func shouldTerminate() -> NSApplication.TerminateReply { .terminateNow }
}

// MARK: - Registry

/// Every module that's loaded, in order. The popover, Settings and Quick Panel read from here.
@Observable
@MainActor
final class ModuleRegistry {
    static let shared = ModuleRegistry()

    private(set) var modules: [any PocketknifeModule] = []
    @ObservationIgnored private var started = false

    private init() {}

    /// Adds a module and its tools. Ignored if a module with the same id is already loaded.
    /// Modules registered after launch are started straight away.
    func register(_ module: any PocketknifeModule) {
        guard !modules.contains(where: { $0.id == module.id }) else { return }
        modules.append(module)
        for tool in module.tools {
            ToolCatalog.register(tool)
        }
        if started {
            module.start()
        }
    }

    func registerBuiltIns() {
        for module in BuiltInModules.make() {
            register(module)
        }
    }

    func startAll() {
        guard !started else { return }
        started = true
        for module in modules {
            module.start()
        }
    }

    func stopAll() {
        for module in modules.reversed() {
            module.stop()
        }
    }

    /// The first module that wants to finish work before quitting decides the reply.
    func shouldTerminate() -> NSApplication.TerminateReply {
        for module in modules {
            let reply = module.shouldTerminate()
            if reply != .terminateNow { return reply }
        }
        return .terminateNow
    }

    func module(id: String) -> (any PocketknifeModule)? {
        modules.first { $0.id == id }
    }

    var utilities: [UtilityItem] {
        modules.flatMap { $0.utilities }.sorted { $0.order < $1.order }
    }

    func utility(id: String) -> UtilityItem? {
        utilities.first { $0.id == id }
    }

    var settingsPanes: [SettingsPane] {
        modules.flatMap { $0.settingsPanes }.sorted { $0.order < $1.order }
    }

    var quickPanelItems: [QuickPanelItem] {
        modules.flatMap { $0.quickPanelItems }
    }
}
