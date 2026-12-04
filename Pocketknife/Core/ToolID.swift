import Foundation

enum ToolGroup: String, CaseIterable, Identifiable {
    case capture = "Capture"
    case wifi = "Wi-Fi"
    case clean = "Clean"
    case power = "Power"
    case system = "System"

    var id: String { rawValue }
}

/// Every tool in Pocketknife. Adding a tool means adding a case here,
/// a folder under `Tools/`, and a branch in `ToolRunner.perform`.
enum ToolID: String, CaseIterable, Identifiable {
    case grabText
    case pinToScreen
    case screenRuler
    case colorPicker
    case scanQR
    case cameraMirror
    case wifiPassword
    case joinWiFi
    case cleanKeyboard
    case cleanScreen
    case keepAwake
    case lidClosedAwake
    case systemMonitor
    case batteryHealth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grabText: "Grab Text"
        case .pinToScreen: "Pin to Screen"
        case .screenRuler: "Screen Ruler"
        case .cameraMirror: "Camera Mirror"
        case .systemMonitor: "System Monitor"
        case .colorPicker: "Color Picker"
        case .scanQR: "Scan QR"
        case .wifiPassword: "Wi-Fi Password"
        case .joinWiFi: "Join via QR"
        case .cleanKeyboard: "Clean Keyboard"
        case .cleanScreen: "Clean Screen"
        case .keepAwake: "Keep Awake"
        case .lidClosedAwake: "Lid-Closed Awake"
        case .batteryHealth: "Battery Health"
        }
    }

    var summary: String {
        switch self {
        case .grabText: "Select any area of the screen and copy its text"
        case .pinToScreen: "Capture an area and float it above all windows"
        case .screenRuler: "Measure anything on screen in points and pixels"
        case .cameraMirror: "Quick mirrored camera preview before a call"
        case .systemMonitor: "CPU, memory, storage, temperature and top processes"
        case .colorPicker: "Pick any pixel on screen and copy its color"
        case .scanQR: "Read a QR code with the camera"
        case .wifiPassword: "Show the saved password and a join QR code"
        case .joinWiFi: "Scan a Wi-Fi QR code with the camera and join"
        case .cleanKeyboard: "Lock the keyboard while you wipe it"
        case .cleanScreen: "Black/white full screen to spot dust and smudges"
        case .keepAwake: "Stop the screen or Mac from sleeping"
        case .lidClosedAwake: "Keep running with the lid closed"
        case .batteryHealth: "Cycle count, capacity and condition"
        }
    }

    var symbol: String {
        switch self {
        case .grabText: "text.viewfinder"
        case .pinToScreen: "pin"
        case .screenRuler: "ruler"
        case .cameraMirror: "person.crop.square"
        case .systemMonitor: "cpu"
        case .colorPicker: "eyedropper"
        case .scanQR: "qrcode.viewfinder"
        case .wifiPassword: "wifi"
        case .joinWiFi: "qrcode"
        case .cleanKeyboard: "keyboard"
        case .cleanScreen: "display"
        case .keepAwake: "mug"
        case .lidClosedAwake: "laptopcomputer"
        case .batteryHealth: "battery.100"
        }
    }

    /// Icon shown while a toggle tool is on.
    var activeSymbol: String {
        switch self {
        case .keepAwake: "mug.fill"
        case .lidClosedAwake: "laptopcomputer.and.arrow.down"
        default: symbol
        }
    }

    var group: ToolGroup {
        switch self {
        case .grabText, .pinToScreen, .screenRuler, .colorPicker, .scanQR, .cameraMirror: .capture
        case .wifiPassword, .joinWiFi: .wifi
        case .cleanKeyboard, .cleanScreen: .clean
        case .keepAwake, .lidClosedAwake: .power
        case .systemMonitor, .batteryHealth: .system
        }
    }

    /// Toggle tools show on/off state and change the menu bar icon while on.
    var isToggle: Bool {
        self == .keepAwake || self == .lidClosedAwake
    }

    /// Whether running the tool should close the popover first
    /// (anything that takes over the screen or opens its own window).
    var dismissesMenu: Bool {
        switch self {
        case .keepAwake, .lidClosedAwake, .batteryHealth, .systemMonitor: false
        default: true
        }
    }

    var requiredPermissions: [Permission] {
        switch self {
        case .grabText, .pinToScreen: [.screenRecording]
        case .scanQR, .cameraMirror: [.camera]
        case .joinWiFi: [.camera, .location]
        case .wifiPassword: [.location]
        case .cleanKeyboard, .cleanScreen: [.accessibility]
        case .colorPicker, .screenRuler, .keepAwake, .lidClosedAwake, .batteryHealth, .systemMonitor: []
        }
    }

    static func tools(in group: ToolGroup) -> [ToolID] {
        allCases.filter { $0.group == group }
    }
}
