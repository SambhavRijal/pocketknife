import AppKit
import Darwin
import PocketknifeKit

// The system calls behind the Toggles tab. Nothing here is tied to the main actor: the
// shell and AppleScript helpers block, so `QuickToggles` runs them on a background task.

/// Reads and writes the preferences behind each `QuickToggle`.
enum SystemSettings {
    enum Outcome: Sendable {
        /// Worked; the optional text is shown in a toast.
        case done(String?)
        case failed(String)
        /// macOS refused an Apple Event to this app (Privacy & Security ▸ Automation).
        case needsAutomation(String)
    }

    struct CommandResult {
        var status: Int32
        var output: String
        var error: String
    }

    struct ScriptError: Error {
        var code: Int?
        var message: String

        /// -1743: the user said no (or never got asked); -1744: asking would need their consent.
        var isNotAuthorized: Bool { code == -1743 || code == -1744 }
    }

    private static let defaultsTool = "/usr/bin/defaults"

    // MARK: - Reading

    /// Current state of every system switch (Scroll Reverser's state lives in `ScrollReverser`).
    static func readAll() -> [QuickToggle: Bool] {
        let style = run(defaultsTool, ["read", "-g", "AppleInterfaceStyle"])
        return [
            .dockAutoHide: readBool("com.apple.dock", "autohide") ?? false,
            .darkMode: style.status == 0 && style.output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dark",
            .hiddenFiles: readBool("com.apple.finder", "AppleShowAllFiles") ?? false,
            .fileExtensions: readBool("-g", "AppleShowAllExtensions") ?? false,
            .hideDesktop: !(readBool("com.apple.finder", "CreateDesktop") ?? true),
        ]
    }

    // MARK: - Writing

    static func apply(_ toggle: QuickToggle, _ on: Bool) -> Outcome {
        switch toggle {
        case .dockAutoHide:
            // System Events changes it live, with the Dock's own animation.
            switch appleScript("tell application \"System Events\" to set autohide of dock preferences to \(on)") {
            case .success:
                return .done(nil)
            case .failure(let error) where error.isNotAuthorized:
                // No Automation permission: write the preference and restart the Dock instead.
                guard writeBool("com.apple.dock", "autohide", on) else {
                    return .failed("Couldn't write the Dock preference.")
                }
                _ = run("/usr/bin/killall", ["Dock"])
                return .done("Restarted the Dock. Allow Pocketknife to control System Events (Privacy & Security ▸ Automation) to switch without a restart.")
            case .failure(let error):
                return .failed(error.message)
            }

        case .darkMode:
            switch appleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)") {
            case .success: return .done(nil)
            case .failure(let error) where error.isNotAuthorized: return .needsAutomation("System Events")
            case .failure(let error): return .failed(error.message)
            }

        case .hiddenFiles:
            return finderPreference("com.apple.finder", "AppleShowAllFiles", on)
        case .fileExtensions:
            return finderPreference("-g", "AppleShowAllExtensions", on)
        case .hideDesktop:
            return finderPreference("com.apple.finder", "CreateDesktop", !on)

        case .scrollReverser, .screenSaver, .lockScreen, .emptyTrash:
            return .failed("Not a switch.")
        }
    }

    /// Asks Finder to empty the Trash (the caller confirms first).
    static func emptyTrash() -> Outcome {
        switch appleScript("tell application \"Finder\" to empty trash") {
        case .success: return .done("The Trash is empty.")
        case .failure(let error) where error.isNotAuthorized: return .needsAutomation("Finder")
        case .failure(let error): return .failed(error.message)
        }
    }

    /// Finder only reads these at launch, so write the preference and relaunch it
    /// (launchd restarts Finder right after `killall`).
    private static func finderPreference(_ domain: String, _ key: String, _ value: Bool) -> Outcome {
        guard writeBool(domain, key, value) else {
            return .failed("Couldn't write the Finder preference.")
        }
        _ = run("/usr/bin/killall", ["Finder"])
        return .done(nil)
    }

    // MARK: - Helpers

    /// `defaults read`, understanding 1/0, YES/NO and true/false. Nil when the key isn't set.
    static func readBool(_ domain: String, _ key: String) -> Bool? {
        let result = run(defaultsTool, ["read", domain, key])
        guard result.status == 0 else { return nil }
        switch result.output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "yes", "true": return true
        case "0", "no", "false": return false
        default: return nil
        }
    }

    static func writeBool(_ domain: String, _ key: String, _ value: Bool) -> Bool {
        run(defaultsTool, ["write", domain, key, "-bool", value ? "true" : "false"]).status == 0
    }

    /// Runs an AppleScript through `osascript`, so a script waiting on a consent prompt
    /// never blocks Pocketknife's own threads. macOS still attributes the Apple Event to
    /// Pocketknife, so the Automation prompt and setting name Pocketknife.
    static func appleScript(_ source: String) -> Result<String, ScriptError> {
        let result = run("/usr/bin/osascript", ["-e", source])
        if result.status == 0 {
            return .success(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        // e.g. "0:63: execution error: Not authorized to send Apple events to System Events. (-1743)"
        var message = result.error.trimmingCharacters(in: .whitespacesAndNewlines)
        var code: Int?
        if let open = message.lastIndex(of: "("), let close = message.lastIndex(of: ")"), open < close {
            code = Int(message[message.index(after: open)..<close])
            if code != nil {
                message = String(message[..<open]).trimmingCharacters(in: .whitespaces)
            }
        }
        if let range = message.range(of: "execution error: ") {
            message = String(message[range.upperBound...])
        }
        return .failure(ScriptError(code: code, message: message.isEmpty ? "The AppleScript failed." : message))
    }

    /// Runs a tool and waits for it. Call off the main thread.
    @discardableResult
    static func run(_ path: String, _ arguments: [String]) -> CommandResult {
        let process = Process()
        process.qualityOfService = .utility // matches the waiting task: no priority inversion
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return CommandResult(status: -1, output: "", error: error.localizedDescription)
        }
        // Drain stderr concurrently: reading the pipes one after the other deadlocks if the
        // tool fills the stderr pipe buffer while we're still blocked on stdout.
        var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            errData = errors.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }
        let outData = output.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        process.waitUntilExit()
        return CommandResult(
            status: process.terminationStatus,
            output: String(decoding: outData, as: UTF8.self),
            error: String(decoding: errData, as: UTF8.self)
        )
    }
}

/// Locking the screen.
enum ScreenLock {
    /// Locks through `SACLockScreenImmediate` in the private login framework, the call behind
    /// the Apple menu's Lock Screen. Returns false if it isn't available or failed.
    static func lockImmediately() -> Bool {
        typealias Lock = @convention(c) () -> Int32
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let pointer = dlsym(handle, "SACLockScreenImmediate") else { return false }
        return unsafeBitCast(pointer, to: Lock.self)() == 0
    }

    /// Fallback: sleep the display, which locks when "Require password after screen saver
    /// begins or display is turned off" is set to Immediately (the default).
    static func sleepDisplay() {
        SystemSettings.run("/usr/bin/pmset", ["displaysleepnow"])
    }
}
