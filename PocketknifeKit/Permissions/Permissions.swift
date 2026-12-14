import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import CoreLocation
import Observation
import ScreenCaptureKit

/// Checks and requests the privacy permissions Pocketknife's tools need.
@Observable
@MainActor
public final class Permissions: NSObject {
    public static let shared = Permissions()

    public private(set) var statuses: [Permission: PermissionStatus] = [:]

    private let locationManager = CLLocationManager()
    @ObservationIgnored private var locationContinuation: CheckedContinuation<Void, Never>?
    /// Set once a real ScreenCaptureKit call succeeded. CGPreflightScreenCaptureAccess can keep
    /// saying "no" after access was granted (until a relaunch), so the real test wins.
    @ObservationIgnored private var screenCaptureConfirmed = false
    @ObservationIgnored private var lastScreenCaptureCheck = Date.distantPast

    private override init() {
        super.init()
        locationManager.delegate = self
        refresh()
    }

    public func status(_ permission: Permission) -> PermissionStatus {
        statuses[permission] ?? .notDetermined
    }

    public func isGranted(_ permission: Permission) -> Bool {
        status(permission) == .granted
    }

    // MARK: - Checking

    public func refresh() {
        var new: [Permission: PermissionStatus] = [:]
        for permission in Permission.allCases {
            new[permission] = currentStatus(permission)
        }
        if new != statuses {
            statuses = new
        }
    }

    private func currentStatus(_ permission: Permission) -> PermissionStatus {
        switch permission {
        case .screenRecording:
            // macOS has no "not determined" state here, so we remember whether we've asked.
            if screenCaptureConfirmed || CGPreflightScreenCaptureAccess() { return .granted }
            if hasPrompted(permission) {
                scheduleScreenCaptureCheck()
                return .denied
            }
            return .notDetermined

        case .accessibility:
            if AXIsProcessTrusted() { return .granted }
            return hasPrompted(permission) ? .denied : .notDetermined

        case .camera:
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }

        case .location:
            switch locationManager.authorizationStatus {
            case .notDetermined: return .notDetermined
            case .denied, .restricted: return .denied
            default: return .granted
            }
        }
    }

    /// Asks ScreenCaptureKit directly (throttled). Only used after the user has been asked once,
    /// so it never triggers a surprise system prompt.
    private func scheduleScreenCaptureCheck() {
        guard Date().timeIntervalSince(lastScreenCaptureCheck) > 4 else { return }
        lastScreenCaptureCheck = Date()
        Task {
            if await Self.screenCaptureWorks() {
                screenCaptureConfirmed = true
                refresh()
            }
        }
    }

    private static func screenCaptureWorks() async -> Bool {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return true
        } catch {
            return false
        }
    }

    private func hasPrompted(_ permission: Permission) -> Bool {
        UserDefaults.standard.bool(forKey: "prompted.\(permission.rawValue)")
    }

    private func markPrompted(_ permission: Permission) {
        UserDefaults.standard.set(true, forKey: "prompted.\(permission.rawValue)")
    }

    // MARK: - Requesting

    /// Shows the system prompt where macOS allows one, otherwise opens the right
    /// pane in System Settings so the user can flip the switch.
    public func request(_ permission: Permission) async {
        // macOS quits and reopens the app after these are switched on; bring Settings back afterwards.
        if permission == .screenRecording || permission == .accessibility {
            PocketknifeHost.rememberSettingsForRelaunch()
        }
        switch permission {
        case .screenRecording:
            // The first request adds Pocketknife to the list and shows the system prompt.
            // macOS never prompts again, so later requests open System Settings instead.
            if hasPrompted(permission) {
                openSettings(for: permission)
            } else {
                markPrompted(permission)
                _ = CGRequestScreenCaptureAccess()
            }

        case .accessibility:
            if hasPrompted(permission) {
                openSettings(for: permission)
            } else {
                markPrompted(permission)
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }

        case .camera:
            if status(.camera) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
            } else {
                openSettings(for: permission)
            }

        case .location:
            if status(.location) == .notDetermined {
                await withCheckedContinuation { continuation in
                    locationContinuation = continuation
                    locationManager.requestWhenInUseAuthorization()
                }
            } else {
                openSettings(for: permission)
            }
        }
        refresh()
    }

    public func openSettings(for permission: Permission) {
        NSWorkspace.shared.open(permission.settingsURL)
    }

    /// Call before running a tool. Explains any missing permission in a friendly
    /// alert and offers to grant it. Returns `true` only when everything is granted.
    public func ensure(_ permissions: [Permission], for tool: ToolID) async -> Bool {
        refresh()
        for permission in permissions where !isGranted(permission) {
            // The quick check can be wrong right after granting; try a real capture query first.
            if permission == .screenRecording, hasPrompted(.screenRecording), await Self.screenCaptureWorks() {
                screenCaptureConfirmed = true
                refresh()
                continue
            }
            guard explain(permission, for: tool) else { return false }
            await request(permission)
            if !isGranted(permission) {
                // Screen Recording / Accessibility are granted in System Settings and
                // can't be awaited; the user runs the tool again afterwards.
                return false
            }
        }
        return true
    }

    private func explain(_ permission: Permission, for tool: ToolID) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "\(tool.title) needs \(permission.title) access"
        var info = permission.explanation
        if permission == .screenRecording || permission == .accessibility {
            info += "\n\nTurn on Pocketknife in the list that opens, then quit Pocketknife and open it again. macOS only applies this permission after a restart."
            info += "\n\nAlready switched on? Quit and reopen Pocketknife. If it still asks, select Pocketknife in the list, remove it with −, and turn it on again."
        }
        alert.informativeText = info
        alert.alertStyle = .informational
        alert.icon = NSImage(systemSymbolName: permission.symbol, accessibilityDescription: nil)
        alert.addButton(withTitle: status(permission) == .notDetermined ? "Continue" : "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

extension Permissions: CLLocationManagerDelegate {
    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.refresh()
            if self.locationManager.authorizationStatus != .notDetermined {
                self.locationContinuation?.resume()
                self.locationContinuation = nil
            }
        }
    }
}
