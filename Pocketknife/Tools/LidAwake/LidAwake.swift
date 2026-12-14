import AppKit
import Observation
import SwiftUI
import PocketknifeKit

/// Keeps the Mac running with the lid closed (`pmset -a disablesleep 1`).
///
/// Safety design: turning it on asks for an admin password once and starts a small
/// root "watchdog" shell loop. The watchdog restores `disablesleep 0` by itself when
///  - Pocketknife removes its flag file (toggle off),
///  - Pocketknife quits or crashes (its process disappears), or
///  - the Mac is on battery below 20%.
/// So turning it off never needs another password, and a crash can't leave sleep disabled.
@Observable
@MainActor
final class LidAwake {
    static let shared = LidAwake()

    private(set) var isActive = false

    @ObservationIgnored private var watchTask: Task<Void, Never>?

    private static let enabledKey = "lidAwake.enabled"
    private let flagURL = FileManager.default.temporaryDirectory.appendingPathComponent("pocketknife-lidawake.flag")
    private var reasonURL: URL { flagURL.appendingPathExtension("reason") }

    private init() {}

    func toggle() {
        isActive ? disable() : enable()
    }

    func enable() {
        guard !isActive else { return }

        let choice = Alerts.show(
            "Keep running with the lid closed?",
            message: """
            Your Mac won't sleep, even with the lid closed and no external display.

            It can get hot: keep it on a hard surface and never put it in a bag or sleeve while this is on.

            It turns off automatically when the battery drops below 20% or when Pocketknife quits. macOS will ask for your password once.
            """,
            buttons: ["Turn On", "Cancel"],
            style: .warning,
            symbol: "laptopcomputer"
        )
        guard choice == 0 else { return }

        try? FileManager.default.removeItem(at: reasonURL)
        guard FileManager.default.createFile(atPath: flagURL.path, contents: Data()) else {
            Toast.shared.show("Couldn't turn on Lid-Closed Awake", message: "Pocketknife couldn't write its temporary flag file.", symbol: "exclamationmark.triangle.fill")
            return
        }

        var error: NSDictionary?
        NSAppleScript(source: Self.watchdogScript(flagPath: flagURL.path, pid: ProcessInfo.processInfo.processIdentifier))?
            .executeAndReturnError(&error)

        if let error {
            try? FileManager.default.removeItem(at: flagURL)
            let code = error[NSAppleScript.errorNumber] as? Int
            if code != -128 { // -128 = the user cancelled the password prompt
                Toast.shared.show(
                    "Couldn't turn on Lid-Closed Awake",
                    message: error[NSAppleScript.errorMessage] as? String ?? "pmset failed.",
                    symbol: "exclamationmark.triangle.fill",
                    duration: 4
                )
            }
            return
        }

        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        isActive = true
        AppState.shared.setActive(.lidClosedAwake, true)
        Toast.shared.show("Lid-Closed Awake on", message: "Your Mac keeps running with the lid closed.", symbol: "laptopcomputer")
        startWatching()
    }

    func disable() {
        guard isActive else { return }
        try? FileManager.default.removeItem(at: flagURL) // the watchdog notices within ~5 s
        markInactive()
        Toast.shared.show("Lid-Closed Awake off", message: "Normal sleep comes back within a few seconds.", symbol: "laptopcomputer")
    }

    /// Called from `applicationWillTerminate`. The watchdog would also notice the
    /// process is gone; removing the flag just makes it quicker.
    func prepareForQuit() {
        if isActive {
            try? FileManager.default.removeItem(at: flagURL)
        }
    }

    /// If a previous run left sleep disabled and no watchdog fixed it (for example the
    /// Mac restarted while it was on), offer to restore normal sleep.
    func checkOnLaunch() {
        guard UserDefaults.standard.bool(forKey: Self.enabledKey) else { return }
        Task {
            // Give a still-running watchdog from the previous run time to restore sleep itself.
            try? await Task.sleep(for: .seconds(8))
            guard !self.isActive else { return }

            if Self.isSleepDisabled() {
                let choice = Alerts.show(
                    "Restore normal sleep?",
                    message: "Lid-Closed Awake was still on when Pocketknife last stopped, so your Mac currently can't sleep. Pocketknife needs your password to turn sleep back on.",
                    buttons: ["Restore Sleep", "Not Now"],
                    style: .warning,
                    symbol: "moon.zzz"
                )
                guard choice == 0 else { return }
                var error: NSDictionary?
                NSAppleScript(source: "do shell script \"/usr/bin/pmset -a disablesleep 0\" with administrator privileges")?
                    .executeAndReturnError(&error)
                guard error == nil else { return }
                Toast.shared.show("Normal sleep restored", symbol: "moon.zzz")
            }
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
        }
    }

    // MARK: - Internals

    private func markInactive() {
        watchTask?.cancel()
        watchTask = nil
        isActive = false
        AppState.shared.setActive(.lidClosedAwake, false)

        // Once the watchdog has restored sleep, forget the "was on" marker.
        Task {
            try? await Task.sleep(for: .seconds(8))
            if !Self.isSleepDisabled() {
                UserDefaults.standard.set(false, forKey: Self.enabledKey)
            }
        }
    }

    private func startWatching() {
        watchTask = Task { [weak self] in
            var checkedStart = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.isActive, !Task.isCancelled else { return }

                if !checkedStart {
                    checkedStart = true
                    if !Self.isSleepDisabled() {
                        try? FileManager.default.removeItem(at: self.flagURL)
                        self.markInactive()
                        Toast.shared.show("Lid-Closed Awake didn't start", message: "pmset didn't apply the setting.", symbol: "exclamationmark.triangle.fill")
                        return
                    }
                }

                // The watchdog removes the flag itself when the battery runs low.
                if !FileManager.default.fileExists(atPath: self.flagURL.path) {
                    let reason = (try? String(contentsOf: self.reasonURL, encoding: .utf8)) ?? ""
                    try? FileManager.default.removeItem(at: self.reasonURL)
                    self.markInactive()
                    if reason.contains("low") {
                        Alerts.show(
                            "Lid-Closed Awake turned off",
                            message: "The battery dropped below 20%, so your Mac can sleep normally again.",
                            style: .warning,
                            symbol: "battery.25"
                        )
                    }
                    return
                }
            }
        }
    }

    static func isSleepDisabled() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        return output
            .split(separator: "\n")
            .first { $0.contains("SleepDisabled") }?
            .split(whereSeparator: \.isWhitespace)
            .last == "1"
    }

    /// AppleScript that, with one admin prompt, disables sleep and starts the root watchdog.
    /// $1 = flag file, $2 = Pocketknife's process ID.
    private static func watchdogScript(flagPath: String, pid: Int32) -> String {
        let watchdog = """
        /usr/bin/pmset -a disablesleep 1
        while [ -e "$1" ] && /bin/kill -0 "$2" 2>/dev/null; do
          B=$(/usr/bin/pmset -g batt)
          if echo "$B" | /usr/bin/grep -q "Battery Power"; then
            P=$(echo "$B" | /usr/bin/grep -Eo "[0-9]+%" | /usr/bin/head -1 | /usr/bin/tr -d "%")
            if [ -n "$P" ] && [ "$P" -lt 20 ]; then
              echo low > "$1.reason"
              /bin/rm -f "$1"
            fi
          fi
          /bin/sleep 5
        done
        /usr/bin/pmset -a disablesleep 0
        """
        let shellCommand = "/usr/bin/nohup /bin/sh -c '\(watchdog)' pocketknife-lidawake '\(flagPath)' \(pid) >/dev/null 2>&1 &"
        let appleScriptString = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "do shell script \"\(appleScriptString)\" with administrator privileges"
    }
}

/// Warning strip under the Power grid while Lid-Closed Awake is on.
struct LidAwakePanel: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Lid-Closed Awake is on", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .symbolRenderingMode(.multicolor)
            Text("Your Mac won't sleep, even with the lid closed. Keep it ventilated and out of bags. Turns off by itself below 20% battery or when Pocketknife quits.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Turn Off") { LidAwake.shared.disable() }
                .buttonStyle(ChipButtonStyle(isSelected: false, isDestructive: true))
        }
        .padding(12)
        .pkSurface(tint: .orange, panel: true)
    }
}
