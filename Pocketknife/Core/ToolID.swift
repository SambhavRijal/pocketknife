import SwiftUI

enum ToolGroup: String, CaseIterable, Identifiable {
    case capture = "Capture"
    case wifi = "Wi-Fi"
    case clean = "Clean"
    case power = "Power"
    case system = "System"

    var id: String { rawValue }
}

/// Identifies a tile tool. The tool itself (title, icon, what it does) is described by a
/// `ToolDescriptor` that its module registers in `ToolCatalog`; this type just names it.
///
/// Built-in ids are listed below so existing code can keep writing `.grabText`. A module
/// shipped later declares its own with `extension ToolID { static let myTool = ToolID("myTool") }`.
struct ToolID: RawRepresentable, Hashable, Identifiable {
    let rawValue: String

    init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// `nil` when no loaded module provides this tool (e.g. a saved radial slot for a removed tool).
    init?(rawValue: String) {
        guard ToolCatalog.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    var id: String { rawValue }

    /// Every loaded tool, in registration order.
    static var allCases: [ToolID] { ToolCatalog.all }

    static func tools(in group: ToolGroup) -> [ToolID] {
        allCases.filter { $0.group == group }
    }

    private var descriptor: ToolDescriptor? { ToolCatalog.descriptor(for: self) }

    var title: String { descriptor?.title ?? rawValue }
    var summary: String { descriptor?.summary ?? "" }
    var symbol: String { descriptor?.symbol ?? "wrench.and.screwdriver" }
    var activeSymbol: String { descriptor?.activeSymbol ?? symbol }
    var group: ToolGroup { descriptor?.group ?? .system }
    var tint: Color { descriptor?.tint ?? .gray }
    var isToggle: Bool { descriptor?.isToggle ?? false }
    var dismissesMenu: Bool { descriptor?.dismissesMenu ?? true }
    var requiredPermissions: [Permission] { descriptor?.requiredPermissions ?? [] }
}

// Built-in tools. The descriptors live with each tool, in `Tools/<Tool>/…Module.swift`.
extension ToolID {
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
