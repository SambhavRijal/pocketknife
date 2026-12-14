import AppKit
import ApplicationServices
import KeyboardShortcuts
import Observation
import PocketknifeKit

/// Moves and resizes other apps' windows (halves, quarters, thirds, displays…) via
/// Accessibility, from global shortcuts, the popover panel and screen-edge snapping.
@Observable
@MainActor
final class WindowLayoutManager {
    static let shared = WindowLayoutManager()

    private enum Keys {
        static let shortcutsEnabled = "windowLayout.shortcutsEnabled"
        static let edgeSnapping = "windowLayout.edgeSnapping"
        static let gap = "windowLayout.gap"
    }

    /// Global ⌃⌥ shortcuts on/off. Off unregisters them so the keys reach other apps again.
    var shortcutsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(shortcutsEnabled, forKey: Keys.shortcutsEnabled)
            updateShortcutRegistration()
        }
    }

    /// Drag a window to a screen edge or corner to snap it.
    var edgeSnappingEnabled: Bool {
        didSet {
            UserDefaults.standard.set(edgeSnappingEnabled, forKey: Keys.edgeSnapping)
            if started { snapper.setEnabled(edgeSnappingEnabled) }
        }
    }

    /// Space (points) left around snapped windows and between neighbours. 0…24.
    var gap: Double {
        didSet {
            UserDefaults.standard.set(gap, forKey: Keys.gap)
        }
    }

    /// The last app other than Pocketknife that was in front: the target for the popover panel.
    private(set) var lastExternalApp: NSRunningApplication?

    /// Frames from before the first snap, per window, for Restore.
    @ObservationIgnored private var savedFrames: [WLWindow: CGRect] = [:]
    /// The frame we last put each window in; if it moved since, the next snap re-saves.
    @ObservationIgnored private var appliedFrames: [WLWindow: CGRect] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var lastAccessAlert = Date.distantPast
    private let snapper: WLEdgeSnapper

    private let resizeStep: CGFloat = 40
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    private init() {
        let defaults = UserDefaults.standard
        shortcutsEnabled = defaults.object(forKey: Keys.shortcutsEnabled) as? Bool ?? true
        edgeSnappingEnabled = defaults.object(forKey: Keys.edgeSnapping) as? Bool ?? false
        gap = defaults.object(forKey: Keys.gap) as? Double ?? 0
        snapper = WLEdgeSnapper()
    }

    var isTrusted: Bool { AXIsProcessTrusted() }

    // MARK: - Lifecycle

    /// Call once at launch: registers the shortcuts, starts tracking the frontmost app and,
    /// if enabled, screen-edge snapping.
    func start() {
        guard !started else { return }
        started = true

        for layout in WindowLayout.allCases {
            KeyboardShortcuts.onKeyDown(for: layout.shortcutName) {
                Task { @MainActor in
                    WindowLayoutManager.shared.handleShortcut(layout)
                }
            }
        }
        updateShortcutRegistration()

        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                WindowLayoutManager.shared.noteActivated(app)
            }
        }
        if let front = NSWorkspace.shared.frontmostApplication {
            noteActivated(front)
        }

        snapper.setEnabled(edgeSnappingEnabled)
    }

    private func noteActivated(_ app: NSRunningApplication) {
        guard app.processIdentifier != ownPID else { return }
        lastExternalApp = app
    }

    private func updateShortcutRegistration() {
        let names = WindowLayout.allCases.map { $0.shortcutName }
        if shortcutsEnabled {
            KeyboardShortcuts.enable(names)
        } else {
            KeyboardShortcuts.disable(names)
        }
    }

    /// Puts every layout shortcut back to its default.
    func resetShortcuts() {
        KeyboardShortcuts.reset(WindowLayout.allCases.map { $0.shortcutName })
        updateShortcutRegistration()
    }

    private func handleShortcut(_ layout: WindowLayout) {
        guard shortcutsEnabled else { return }
        apply(layout)
    }

    // MARK: - Applying

    /// Arranges the frontmost app's focused window (or, if Pocketknife is in front,
    /// the window of the app that was in front before it).
    func apply(_ layout: WindowLayout) {
        apply(layout, toApp: targetApp(preferPrevious: false))
    }

    /// For the popover: closes it, brings back the app that was in front, then arranges its window.
    func applyFromPopover(_ layout: WindowLayout) {
        let app = targetApp(preferPrevious: true)
        MenuBarPopover.dismiss()
        guard ensureAccess() else { return }
        guard let app else {
            showNoWindowToast()
            return
        }
        app.activate()
        Task {
            // Give the app a moment to come forward so its focused window is the right one.
            try? await Task.sleep(for: .milliseconds(150))
            self.apply(layout, toApp: app)
        }
    }

    private func targetApp(preferPrevious: Bool) -> NSRunningApplication? {
        if !preferPrevious,
           let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ownPID {
            return front
        }
        if let last = lastExternalApp, !last.isTerminated {
            return last
        }
        return nil
    }

    private func apply(_ layout: WindowLayout, toApp app: NSRunningApplication?) {
        guard ensureAccess() else { return }
        guard let app, let window = WLWindow.focused(ofApp: app.processIdentifier) else {
            showNoWindowToast()
            return
        }
        apply(layout, to: window)
    }

    /// Arranges a specific window. `screen` forces the target display (edge snapping);
    /// otherwise the display showing most of the window is used.
    func apply(_ layout: WindowLayout, to window: WLWindow, on screen: NSScreen? = nil) {
        guard ensureAccess() else { return }
        guard let current = window.frame else {
            Toast.shared.show("Can't move this window", message: "The app didn't report its window's position.", symbol: "exclamationmark.triangle")
            return
        }
        if window.isFullScreen {
            Toast.shared.show("Window is full screen", message: "Exit full screen first, then try again.", symbol: "arrow.down.right.and.arrow.up.left")
            return
        }

        if layout == .restore {
            guard let previous = savedFrames[window] else {
                Toast.shared.show("Nothing to restore", message: "Restore returns a window to where it was before it was snapped.", symbol: "arrow.uturn.backward")
                return
            }
            window.setFrame(previous)
            savedFrames[window] = nil
            appliedFrames[window] = nil
            return
        }

        guard let screen = screen ?? WLScreens.screen(for: current),
              let target = targetFrame(for: layout, current: current, screen: screen) else { return }

        rememberOriginalFrame(of: window, current: current)
        let result = window.setFrame(target)
        appliedFrames[window] = result ?? target
        pruneMemory()
    }

    /// The Cocoa frame `layout` would give a window currently at `current` on `screen`.
    func targetFrame(for layout: WindowLayout, current: CGRect, screen: NSScreen) -> CGRect? {
        let visible = screen.visibleFrame

        if let unit = layout.unitRect {
            let spacing: CGFloat = layout == .almostMaximize ? 0 : CGFloat(self.gap)
            return WindowLayout.frame(unit: unit, in: visible, gap: spacing)
        }

        switch layout {
        case .center:
            let width = min(current.width, visible.width)
            let height = min(current.height, visible.height)
            return CGRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded(),
                          width: width, height: height)

        case .larger:
            let grown = current.insetBy(dx: -resizeStep, dy: -resizeStep)
            let clipped = grown.intersection(visible)
            return clipped.isNull || clipped.isEmpty ? grown : clipped

        case .smaller:
            let width = max(current.width - 2 * resizeStep, min(current.width, 320))
            let height = max(current.height - 2 * resizeStep, min(current.height, 200))
            return CGRect(x: (current.midX - width / 2).rounded(), y: (current.midY - height / 2).rounded(),
                          width: width, height: height)

        case .nextDisplay, .previousDisplay:
            let screens = WLScreens.ordered
            guard screens.count > 1, let index = screens.firstIndex(of: screen) else {
                Toast.shared.show("Only one display", message: "Connect another display to move windows between them.", symbol: "display")
                return nil
            }
            let offset = layout == .nextDisplay ? 1 : -1
            let destination = screens[(index + offset + screens.count) % screens.count]
            return Self.map(current, from: visible, to: destination.visibleFrame)

        default:
            return nil
        }
    }

    /// Scales a frame proportionally from one display's visible area to another's,
    /// so a left half stays a left half.
    private static func map(_ frame: CGRect, from source: CGRect, to destination: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return frame }
        let scaleX = destination.width / source.width
        let scaleY = destination.height / source.height
        var rect = CGRect(
            x: destination.minX + (frame.minX - source.minX) * scaleX,
            y: destination.minY + (frame.minY - source.minY) * scaleY,
            width: frame.width * scaleX,
            height: frame.height * scaleY
        )
        rect.size.width = min(rect.width, destination.width)
        rect.size.height = min(rect.height, destination.height)
        rect.origin.x = min(max(rect.minX, destination.minX), destination.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, destination.minY), destination.maxY - rect.height)
        return CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(),
                      width: rect.width.rounded(), height: rect.height.rounded())
    }

    // MARK: - Restore memory

    private func rememberOriginalFrame(of window: WLWindow, current: CGRect) {
        let movedSinceLastSnap = appliedFrames[window].map { !Self.roughlyEqual($0, current) } ?? true
        if savedFrames[window] == nil || movedSinceLastSnap {
            savedFrames[window] = current
        }
    }

    private func pruneMemory() {
        guard savedFrames.count > 60 else { return }
        // Forget windows that have closed.
        for window in savedFrames.keys where window.axFrame == nil {
            savedFrames[window] = nil
            appliedFrames[window] = nil
        }
    }

    private static func roughlyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2
            && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    // MARK: - Permission

    /// True when Accessibility is granted; otherwise toasts and (at most every 30 s) offers
    /// to open the permission prompt.
    @discardableResult
    func ensureAccess() -> Bool {
        if AXIsProcessTrusted() { return true }
        Toast.shared.show("Accessibility access needed",
                          message: "Window Layout moves windows with Accessibility. Turn on Pocketknife in System Settings.",
                          symbol: "accessibility")
        guard Date().timeIntervalSince(lastAccessAlert) > 30 else { return false }
        lastAccessAlert = Date()
        requestAccess(explain: true)
        return false
    }

    /// Opens the Accessibility prompt (or System Settings pane), optionally explaining first.
    func requestAccess(explain: Bool = false) {
        if explain {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Window Layout needs Accessibility access"
            alert.informativeText = "Pocketknife uses Accessibility to move and resize other apps' windows. It doesn't read their contents.\n\nTurn on Pocketknife in the list that opens. If it's already on but still not working, quit and reopen Pocketknife."
            alert.alertStyle = .informational
            alert.icon = NSImage(systemSymbolName: "accessibility", accessibilityDescription: nil)
            alert.addButton(withTitle: "Open Accessibility Settings")
            alert.addButton(withTitle: "Not Now")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task {
            await Permissions.shared.request(.accessibility)
        }
    }

    private func showNoWindowToast() {
        Toast.shared.show("No window to arrange", message: "Click a window in another app, then try again.", symbol: "macwindow")
    }
}
