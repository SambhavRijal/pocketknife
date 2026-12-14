import AppKit
import Observation
import SwiftUI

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

// MARK: - Tools

/// Everything the shell needs to show and run one tile tool.
struct ToolDescriptor {
    let id: ToolID
    let title: String
    let summary: String
    let symbol: String
    /// Icon while a toggle tool is on.
    let activeSymbol: String
    let group: ToolGroup
    /// The tile icon is tinted with it, and filled with it while switched on.
    let tint: Color
    /// Toggle tools show on/off state and change the menu bar icon while on.
    let isToggle: Bool
    /// Close the popover before running (anything that takes over the screen or opens a window).
    let dismissesMenu: Bool
    let requiredPermissions: [Permission]
    /// Runs the tool once it's enabled and its permissions are granted.
    let run: @MainActor (ToolRunner.Source) -> Void

    init(
        id: ToolID,
        title: String,
        summary: String,
        symbol: String,
        activeSymbol: String? = nil,
        group: ToolGroup,
        tint: Color,
        isToggle: Bool = false,
        dismissesMenu: Bool = true,
        requiredPermissions: [Permission] = [],
        run: @escaping @MainActor (ToolRunner.Source) -> Void
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.symbol = symbol
        self.activeSymbol = activeSymbol ?? symbol
        self.group = group
        self.tint = tint
        self.isToggle = isToggle
        self.dismissesMenu = dismissesMenu
        self.requiredPermissions = requiredPermissions
        self.run = run
    }
}

/// Registered tool descriptors, readable from anywhere (ids, titles and icons are plain data).
/// Filled on the main thread at launch, before anything reads it.
enum ToolCatalog {
    nonisolated(unsafe) private static var descriptors: [String: ToolDescriptor] = [:]
    nonisolated(unsafe) private static var order: [ToolID] = []

    static func register(_ descriptor: ToolDescriptor) {
        guard descriptors[descriptor.id.rawValue] == nil else { return }
        descriptors[descriptor.id.rawValue] = descriptor
        order.append(descriptor.id)
    }

    static func descriptor(for id: ToolID) -> ToolDescriptor? {
        descriptors[id.rawValue]
    }

    static func contains(_ rawValue: String) -> Bool {
        descriptors[rawValue] != nil
    }

    /// In registration order.
    static var all: [ToolID] { order }
}
