import AppKit
import Observation
import SwiftUI

/// One switch or one-shot action in the Toggles tab.
enum QuickToggle: String, CaseIterable, Identifiable {
    case scrollReverser, dockAutoHide, darkMode
    case hiddenFiles, fileExtensions, hideDesktop
    case screenSaver, lockScreen, emptyTrash

    var id: String { rawValue }

    /// Runs once when clicked instead of having an on/off state.
    var isAction: Bool {
        switch self {
        case .screenSaver, .lockScreen, .emptyTrash: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .scrollReverser: "Scroll Reverser"
        case .dockAutoHide: "Hide Dock"
        case .darkMode: "Dark Mode"
        case .hiddenFiles: "Hidden Files"
        case .fileExtensions: "Extensions"
        case .hideDesktop: "Hide Desktop"
        case .screenSaver: "Screen Saver"
        case .lockScreen: "Lock Screen"
        case .emptyTrash: "Empty Trash"
        }
    }

    func subtitle(isOn: Bool) -> String {
        switch self {
        case .scrollReverser: isOn ? "On" : "Off"
        case .dockAutoHide: isOn ? "Auto-hides" : "Always shown"
        case .darkMode: isOn ? "Dark" : "Light"
        case .hiddenFiles: isOn ? "Shown" : "Hidden"
        case .fileExtensions: isOn ? "Always shown" : "Finder default"
        case .hideDesktop: isOn ? "Icons hidden" : "Icons shown"
        case .screenSaver: "Start now"
        case .lockScreen: "Lock now"
        case .emptyTrash: "Asks first"
        }
    }

    var help: String {
        switch self {
        case .scrollReverser: "Scroll direction per mouse and trackpad. Click for devices and options; right-click to turn it on or off."
        case .dockAutoHide: "Hide the Dock until you move the pointer to the edge of the screen."
        case .darkMode: "Switch macOS between Light and Dark appearance."
        case .hiddenFiles: "Show hidden files and folders in Finder (also ⌘⇧. in a Finder window). Restarts Finder."
        case .fileExtensions: "Show every file's extension in Finder. Restarts Finder."
        case .hideDesktop: "Hide the icons on the desktop, e.g. for screen sharing or recording. Restarts Finder."
        case .screenSaver: "Start the screen saver now."
        case .lockScreen: "Lock the screen now."
        case .emptyTrash: "Permanently delete everything in the Trash, after confirming."
        }
    }

    var symbol: String {
        switch self {
        case .scrollReverser: "arrow.up.arrow.down"
        case .dockAutoHide: "dock.arrow.down.rectangle"
        case .darkMode: "moon"
        case .hiddenFiles: "eye"
        case .fileExtensions: "doc.text"
        case .hideDesktop: "menubar.dock.rectangle"
        case .screenSaver: "sparkles.tv"
        case .lockScreen: "lock"
        case .emptyTrash: "trash"
        }
    }

    var activeSymbol: String {
        switch self {
        case .darkMode: "moon.fill"
        case .hiddenFiles: "eye.fill"
        case .fileExtensions: "doc.text.fill"
        case .lockScreen: "lock.fill"
        case .emptyTrash: "trash.fill"
        default: symbol
        }
    }

    var tint: Color {
        switch self {
        case .scrollReverser: .mint
        case .dockAutoHide: .indigo
        case .darkMode: .purple
        case .hiddenFiles: .orange
        case .fileExtensions: .mint
        case .hideDesktop: .teal
        case .screenSaver: .cyan
        case .lockScreen: .pink
        case .emptyTrash: .red
        }
    }
}

/// Reads and changes the system settings behind the Toggles tab. Every shell command and
/// AppleScript runs off the main thread; states are re-read each time the tab appears.
@Observable @MainActor
final class QuickToggles {
    static let shared = QuickToggles()

    /// Current on/off state of each switch, as last read from the system.
    private(set) var states: [QuickToggle: Bool] = [:]
    /// Switches with a change in flight (shown with a spinner).
    private(set) var busy: Set<QuickToggle> = []

    private init() {}

    func isOn(_ toggle: QuickToggle) -> Bool { states[toggle] ?? false }

    /// Re-reads every switch's real state. Call when the tab appears.
    func refresh() {
        Task {
            var snapshot = await Task.detached(priority: .utility) {
                SystemSettings.readAll()
            }.value
            snapshot[.scrollReverser] = ScrollReverser.shared.isEnabled
            for (toggle, value) in snapshot where !busy.contains(toggle) {
                states[toggle] = value
            }
        }
    }

    /// Flips a switch, or runs a one-shot action.
    func perform(_ toggle: QuickToggle) {
        guard !busy.contains(toggle) else { return }
        switch toggle {
        case .screenSaver: startScreenSaver()
        case .lockScreen: lockScreen()
        case .emptyTrash: emptyTrash()
        case .scrollReverser: toggleScrollReverser()
        default: setSwitch(toggle, to: !isOn(toggle))
        }
    }

    // MARK: - Switches

    private func toggleScrollReverser() {
        let reverser = ScrollReverser.shared
        reverser.isEnabled.toggle()
        states[.scrollReverser] = reverser.isEnabled
        Toast.shared.show(reverser.isEnabled ? "Scroll Reverser on" : "Scroll Reverser off",
                          message: reverser.needsAccessibility ? "Allow Accessibility in Settings ▸ Scroll Reverser." : nil,
                          symbol: QuickToggle.scrollReverser.symbol)
    }

    /// Shows the new state straight away, then puts it back if the change fails.
    private func setSwitch(_ toggle: QuickToggle, to value: Bool) {
        let previous = isOn(toggle)
        states[toggle] = value
        busy.insert(toggle)
        Task {
            let outcome = await Task.detached(priority: .utility) {
                SystemSettings.apply(toggle, value)
            }.value
            busy.remove(toggle)
            handle(outcome, for: toggle, previous: previous)
        }
    }

    private func handle(_ outcome: SystemSettings.Outcome, for toggle: QuickToggle, previous: Bool) {
        switch outcome {
        case .done(let note):
            if let note {
                Toast.shared.show(toggle.title, message: note, symbol: toggle.activeSymbol)
            }
        case .failed(let message):
            states[toggle] = previous
            Toast.shared.show("Couldn't change \(toggle.title)", message: message, symbol: "exclamationmark.triangle.fill")
        case .needsAutomation(let app):
            states[toggle] = previous
            explainAutomation(app)
        }
    }

    // MARK: - Actions

    private func startScreenSaver() {
        MenuBarPopover.dismiss()
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            Task { @MainActor in
                Toast.shared.show("Couldn't start the screen saver", message: error.localizedDescription, symbol: "exclamationmark.triangle.fill")
            }
        }
    }

    private func lockScreen() {
        MenuBarPopover.dismiss()
        Task {
            // Give the popover a moment to close so it isn't in the lock-screen snapshot.
            try? await Task.sleep(for: .milliseconds(150))
            if !ScreenLock.lockImmediately() {
                await Task.detached(priority: .utility) { ScreenLock.sleepDisplay() }.value
            }
        }
    }

    private func emptyTrash() {
        MenuBarPopover.dismiss()
        let choice = Alerts.show(
            "Empty the Trash?",
            message: "Everything in the Trash will be deleted permanently. This can't be undone.",
            buttons: ["Empty Trash", "Cancel"],
            style: .warning,
            symbol: "trash"
        )
        guard choice == 0 else { return }
        busy.insert(.emptyTrash)
        Task {
            let outcome = await Task.detached(priority: .utility) {
                SystemSettings.emptyTrash()
            }.value
            busy.remove(.emptyTrash)
            handle(outcome, for: .emptyTrash, previous: false)
        }
    }

    /// macOS refused the Apple Event: explain where to allow it.
    private func explainAutomation(_ app: String) {
        MenuBarPopover.dismiss()
        let choice = Alerts.show(
            "Allow Pocketknife to control \(app)",
            message: "This toggle asks \(app) to make the change. Turn on \(app) under Pocketknife in System Settings ▸ Privacy & Security ▸ Automation, then try again.",
            buttons: ["Open Settings", "Cancel"],
            style: .warning,
            symbol: "lock.shield"
        )
        if choice == 0, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}
