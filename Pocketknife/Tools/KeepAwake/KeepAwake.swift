import AppKit
import IOKit.pwr_mgt
import Observation
import PocketknifeKit

/// Keeps the screen or the Mac awake with an IOKit power assertion.
@Observable
@MainActor
final class KeepAwake {
    static let shared = KeepAwake()

    enum Mode: String, CaseIterable, Identifiable {
        case display
        case system

        var id: String { rawValue }

        var title: String {
            switch self {
            case .display: "Screen stays on"
            case .system: "Mac stays awake"
            }
        }

        var help: String {
            switch self {
            case .display: "The display never dims or sleeps."
            case .system: "The Mac keeps running (downloads, builds) but the screen may sleep."
            }
        }

        fileprivate var assertionType: CFString {
            switch self {
            case .display: kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
            case .system: kIOPMAssertionTypePreventUserIdleSystemSleep as CFString
            }
        }
    }

    enum Duration: Hashable {
        case minutes(Int)
        case indefinitely
        case whileRunning(bundleID: String, name: String)

        static let presets: [Duration] = [.minutes(15), .minutes(30), .minutes(60), .minutes(120), .indefinitely]

        var label: String {
            switch self {
            case .minutes(let m) where m < 60: "\(m) min"
            case .minutes(let m): "\(m / 60) h"
            case .indefinitely: "Indefinitely"
            case .whileRunning(_, let name): "While \(name) runs"
            }
        }
    }

    private(set) var isActive = false
    private(set) var duration: Duration = .indefinitely
    private(set) var endDate: Date?
    /// Ticks every second while a timer runs, so views showing the remaining time refresh.
    private(set) var now = Date()

    var mode: Mode {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: Keys.mode)
            if isActive && oldValue != mode {
                releaseAssertion()
                if !createAssertion() { stop() }
            }
        }
    }

    /// The duration a plain click on the Keep Awake button starts with.
    private(set) var lastPreset: Duration

    @ObservationIgnored private var assertionID: IOPMAssertionID = 0
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var appObserver: NSObjectProtocol?

    private enum Keys {
        static let mode = "keepAwake.mode"
        static let lastMinutes = "keepAwake.lastMinutes" // 0 = indefinitely
    }

    private init() {
        let defaults = UserDefaults.standard
        mode = Mode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .display
        if defaults.object(forKey: Keys.lastMinutes) == nil {
            lastPreset = .minutes(60)
        } else {
            let minutes = defaults.integer(forKey: Keys.lastMinutes)
            lastPreset = minutes > 0 ? .minutes(minutes) : .indefinitely
        }
    }

    // MARK: - Remaining time

    var remaining: TimeInterval? {
        endDate.map { max(0, $0.timeIntervalSince(now)) }
    }

    /// "42:18", "1:05:12", "On" or "While Xcode runs".
    var remainingText: String {
        switch duration {
        case .indefinitely: return "On"
        case .whileRunning(_, let name): return "While \(name) runs"
        case .minutes:
            let total = Int((remaining ?? 0).rounded(.up))
            let h = total / 3600, m = (total % 3600) / 60, s = total % 60
            return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        }
    }

    /// Compact form for the tool button: "42m", "1h 05m", "∞".
    var shortRemainingText: String {
        switch duration {
        case .indefinitely: return "∞"
        case .whileRunning(_, let name): return name
        case .minutes:
            let total = Int((remaining ?? 0).rounded(.up))
            if total < 60 { return "\(total)s" }
            let h = total / 3600, m = (total % 3600 + 59) / 60
            return h > 0 ? String(format: "%dh %02dm", h, m) : "\(m)m"
        }
    }

    // MARK: - Control

    func toggle() {
        isActive ? stop() : start(lastPreset)
    }

    func start(_ newDuration: Duration) {
        stop(silently: true)

        if case .whileRunning(let bundleID, let name) = newDuration,
           !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == bundleID }) {
            Toast.shared.show("\(name) isn't running", message: "Open it first, then choose it again.", symbol: "exclamationmark.triangle.fill")
            return
        }

        guard createAssertion() else {
            Toast.shared.show("Couldn't keep the Mac awake", message: "macOS refused the power assertion.", symbol: "exclamationmark.triangle.fill")
            return
        }

        duration = newDuration
        isActive = true
        now = Date()
        AppState.shared.setActive(.keepAwake, true)

        switch newDuration {
        case .minutes(let minutes):
            endDate = now.addingTimeInterval(TimeInterval(minutes * 60))
            remember(newDuration, minutes: minutes)
            startTicking()
        case .indefinitely:
            endDate = nil
            remember(newDuration, minutes: 0)
        case .whileRunning(let bundleID, let name):
            endDate = nil
            watchForQuit(bundleID: bundleID, name: name)
        }
    }

    func stop() {
        stop(silently: false)
    }

    private func stop(silently: Bool) {
        releaseAssertion()
        tickTask?.cancel()
        tickTask = nil
        if let appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appObserver)
            self.appObserver = nil
        }
        endDate = nil
        if isActive {
            isActive = false
            AppState.shared.setActive(.keepAwake, false)
        }
    }

    /// Apps that can be picked for "while app X is running".
    static func runningApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier && $0.localizedName != nil }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }

    // MARK: - Internals

    private func remember(_ preset: Duration, minutes: Int) {
        lastPreset = preset
        UserDefaults.standard.set(minutes, forKey: Keys.lastMinutes)
    }

    private func createAssertion() -> Bool {
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            mode.assertionType,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Pocketknife Keep Awake" as CFString,
            &id
        )
        guard result == kIOReturnSuccess else { return false }
        assertionID = id
        return true
    }

    private func releaseAssertion() {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
    }

    private func startTicking() {
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(200))
                guard let self, !Task.isCancelled else { return }
                self.now = Date()
                if let end = self.endDate, self.now >= end {
                    self.stop()
                    Toast.shared.show("Keep Awake ended", message: "Your Mac can sleep normally again.", symbol: "mug")
                    return
                }
            }
        }
    }

    private func watchForQuit(bundleID: String, name: String) {
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == bundleID else { return }
            MainActor.assumeIsolated {
                self?.stop()
                Toast.shared.show("Keep Awake ended", message: "\(name) quit.", symbol: "mug")
            }
        }
    }
}
