import SwiftUI

/// Where a tool was started from.
public enum ToolRunSource: Sendable {
    /// Its tile in the popover.
    case menu
    /// A global shortcut, the radial menu or the Quick Panel.
    case hotkey
}

/// Everything the shell needs to show and run one tile tool.
public struct ToolDescriptor {
    public let id: ToolID
    public let title: String
    public let summary: String
    public let symbol: String
    /// Icon while a toggle tool is on.
    public let activeSymbol: String
    public let group: ToolGroup
    /// The tile icon is tinted with it, and filled with it while switched on.
    public let tint: Color
    /// Toggle tools show on/off state and change the menu bar icon while on.
    public let isToggle: Bool
    /// Close the popover before running (anything that takes over the screen or opens a window).
    public let dismissesMenu: Bool
    public let requiredPermissions: [Permission]
    /// Runs the tool once it's enabled and its permissions are granted.
    public let run: @MainActor (ToolRunSource) -> Void

    public init(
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
        run: @escaping @MainActor (ToolRunSource) -> Void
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
public enum ToolCatalog {
    nonisolated(unsafe) private static var descriptors: [String: ToolDescriptor] = [:]
    nonisolated(unsafe) private static var order: [ToolID] = []

    public static func register(_ descriptor: ToolDescriptor) {
        guard descriptors[descriptor.id.rawValue] == nil else { return }
        descriptors[descriptor.id.rawValue] = descriptor
        order.append(descriptor.id)
    }

    public static func unregister(_ id: ToolID) {
        descriptors[id.rawValue] = nil
        order.removeAll { $0 == id }
    }

    public static func descriptor(for id: ToolID) -> ToolDescriptor? {
        descriptors[id.rawValue]
    }

    public static func contains(_ rawValue: String) -> Bool {
        descriptors[rawValue] != nil
    }

    /// In registration order.
    public static var all: [ToolID] { order }
}
