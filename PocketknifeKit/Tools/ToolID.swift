import SwiftUI

public enum ToolGroup: String, CaseIterable, Identifiable, Sendable {
    case capture = "Capture"
    case wifi = "Wi-Fi"
    case clean = "Clean"
    case power = "Power"
    case system = "System"

    public var id: String { rawValue }
}

/// Identifies a tile tool. The tool itself (title, icon, what it does) is described by a
/// `ToolDescriptor` that its module registers in `ToolCatalog`; this type just names it.
///
/// Built-in ids are listed below so existing code can keep writing `.grabText`. A module
/// shipped later declares its own with `extension ToolID { static let myTool = ToolID("myTool") }`.
public struct ToolID: RawRepresentable, Hashable, Identifiable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// `nil` when no loaded module provides this tool (e.g. a saved radial slot for a removed tool).
    public init?(rawValue: String) {
        guard ToolCatalog.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    public var id: String { rawValue }

    /// Every loaded tool, in registration order.
    public static var allCases: [ToolID] { ToolCatalog.all }

    public static func tools(in group: ToolGroup) -> [ToolID] {
        allCases.filter { $0.group == group }
    }

    private var descriptor: ToolDescriptor? { ToolCatalog.descriptor(for: self) }

    public var title: String { descriptor?.title ?? rawValue }
    public var summary: String { descriptor?.summary ?? "" }
    public var symbol: String { descriptor?.symbol ?? "wrench.and.screwdriver" }
    public var activeSymbol: String { descriptor?.activeSymbol ?? symbol }
    public var group: ToolGroup { descriptor?.group ?? .system }
    public var tint: Color { descriptor?.tint ?? .gray }
    public var isToggle: Bool { descriptor?.isToggle ?? false }
    public var dismissesMenu: Bool { descriptor?.dismissesMenu ?? true }
    public var requiredPermissions: [Permission] { descriptor?.requiredPermissions ?? [] }
}

// Built-in tools. The descriptors live with each tool, in `Tools/<Tool>/…Module.swift`.
public extension ToolID {
    static let grabText = ToolID("grabText")
    static let pinToScreen = ToolID("pinToScreen")
    static let screenRuler = ToolID("screenRuler")
    static let colorPicker = ToolID("colorPicker")
    static let scanQR = ToolID("scanQR")
    static let cameraMirror = ToolID("cameraMirror")
    static let wifiPassword = ToolID("wifiPassword")
    static let joinWiFi = ToolID("joinWiFi")
    static let cleanKeyboard = ToolID("cleanKeyboard")
    static let cleanScreen = ToolID("cleanScreen")
    static let keepAwake = ToolID("keepAwake")
    static let lidClosedAwake = ToolID("lidClosedAwake")
    static let systemMonitor = ToolID("systemMonitor")
    static let batteryHealth = ToolID("batteryHealth")
}
