import Foundation

public enum Permission: String, CaseIterable, Identifiable, Sendable {
    case screenRecording
    case accessibility
    case camera
    case location

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .screenRecording: "Screen Recording"
        case .accessibility: "Accessibility"
        case .camera: "Camera"
        case .location: "Location Services"
        }
    }

    public var symbol: String {
        switch self {
        case .screenRecording: "rectangle.dashed.badge.record"
        case .accessibility: "accessibility"
        case .camera: "camera"
        case .location: "location"
        }
    }

    /// Friendly, specific reason shown before asking.
    public var explanation: String {
        switch self {
        case .screenRecording:
            "Lets Grab Text and Pin to Screen capture the area you select, so they work on images, videos, PDFs and other apps. Pocketknife only captures the region you drag, and never saves it on its own."
        case .accessibility:
            "Lets Clean Keyboard and Clean Screen block key presses while you wipe, and lets Scroll Reverser and Keyboard Sounds listen for scroll and key events."
        case .camera:
            "Lets the QR scanner and Camera Mirror use your camera. The camera turns off as soon as their window closes."
        case .location:
            "macOS only reveals the name of your current Wi-Fi network to apps with Location access. Pocketknife never reads or stores where you are."
        }
    }

    public var usedBy: [ToolID] {
        ToolID.allCases.filter { $0.requiredPermissions.contains(self) }
    }

    /// Deep link to the matching pane in System Settings ▸ Privacy & Security.
    public var settingsURL: URL {
        let anchor = switch self {
        case .screenRecording: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        case .camera: "Privacy_Camera"
        case .location: "Privacy_LocationServices"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

public enum PermissionStatus: Sendable {
    case granted
    case notDetermined
    case denied

    public var label: String {
        switch self {
        case .granted: "Granted"
        case .notDetermined: "Not requested"
        case .denied: "Not granted"
        }
    }
}
