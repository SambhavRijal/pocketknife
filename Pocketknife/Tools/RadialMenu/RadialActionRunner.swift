import AppKit
import PocketknifeKit

/// Performs a radial menu slot's action.
@MainActor
enum RadialActionRunner {
    static func run(_ slot: RadialSlot) {
        switch slot.kind {
        case .tool:
            guard let tool = slot.toolID else {
                Toast.shared.show("Tool not found", message: "Edit this slot in Settings ▸ Radial Menu.", symbol: "exclamationmark.triangle.fill")
                return
            }
            ToolRunner.shared.run(tool, from: .hotkey)

        case .media:
            postMediaKey(slot.media)

        case .screenshot:
            takeScreenshot(slot.screenshot)

        case .openApp:
            guard !slot.target.isEmpty else { return missingTarget(slot) }
            let url = URL(fileURLWithPath: slot.target)
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard error != nil else { return }
                Task { @MainActor in
                    Toast.shared.show("Couldn't open \(slot.title)", message: slot.target, symbol: "exclamationmark.triangle.fill")
                }
            }

        case .openFile:
            guard !slot.target.isEmpty else { return missingTarget(slot) }
            let url = URL(fileURLWithPath: (slot.target as NSString).expandingTildeInPath)
            if !NSWorkspace.shared.open(url) {
                Toast.shared.show("Couldn't open \(url.lastPathComponent)", message: url.path, symbol: "exclamationmark.triangle.fill")
            }

        case .openURL:
            guard let url = normalizedURL(slot.target) else { return missingTarget(slot) }
            _ = NSWorkspace.shared.open(url)

        case .shell:
            guard !slot.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return missingTarget(slot) }
            runShell(slot.target, title: slot.title)

        case .brightness:
            changeBrightness(slot)

        case .appVolume:
            changeAppVolume(slot)
        }
    }

    // MARK: - Display brightness

    /// Each display's level from before a "turn off" slot blacked it out, by display name.
    private static var levelsBeforeOff: [String: Double] = [:]

    private static func changeBrightness(_ slot: RadialSlot) {
        let controller = BrightnessController.shared
        controller.start()
        let display: BrightnessController.Display?
        if slot.target.isEmpty {
            let id = displayUnderPointer()
            display = controller.displays.first { $0.id == id } ?? controller.displays.first
        } else {
            display = controller.displays.first { $0.name == slot.target }
        }
        guard let display else {
            Toast.shared.show(slot.target.isEmpty ? "No display found" : "\(slot.target) isn't connected",
                              symbol: "display.trianglebadge.exclamationmark")
            return
        }

        let step = 0.1
        let current = display.level
        let level: Double
        switch slot.brightness {
        case .toggleOff:
            if current < 0.01 {
                level = levelsBeforeOff.removeValue(forKey: display.name) ?? 1
            } else {
                levelsBeforeOff[display.name] = current
                level = 0
            }
        case .up: level = min(1, current + step)
        case .down: level = max(0, current - step)
        case .full: level = 1
        }

        guard controller.setLevel(level, onlyFor: display.id) else {
            Toast.shared.show("\(display.name) isn't ready yet", message: "Still checking how to dim it. Try again in a moment.",
                              symbol: "hourglass")
            return
        }
        Toast.shared.show(display.name,
                          message: level < 0.01 ? "Off · choose again to turn it back on" : "\(Int((level * 100).rounded()))%",
                          symbol: level < 0.01 ? "sun.min" : "sun.max.fill")
    }

    /// The display the mouse pointer is on (where the radial menu opened).
    private static func displayUnderPointer() -> CGDirectDisplayID? {
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    // MARK: - App volume

    private static func changeAppVolume(_ slot: RadialSlot) {
        guard AppVolumeMixer.isPerAppVolumeSupported else {
            Toast.shared.show("Per-app volume needs macOS 14.2", symbol: "exclamationmark.triangle.fill")
            return
        }
        let mixer = AppVolumeMixer.shared
        mixer.start()
        let bundleID = slot.target.isEmpty ? NSWorkspace.shared.frontmostApplication?.bundleIdentifier : slot.target
        guard let bundleID, !bundleID.isEmpty else { return missingTarget(slot) }
        // The mixer groups audio by the owning app's bundle ID; fall back to it as the key.
        let id = mixer.apps.first { $0.bundleID == bundleID || $0.id == bundleID }?.id ?? bundleID
        let name = RadialSlot.appName(for: bundleID)

        let step: Float = 0.1
        let current = mixer.volumeSetting(for: id)
        switch slot.appVolume {
        case .toggleMute: mixer.toggleMute(id)
        case .up: mixer.setLevel(current.level + step, for: id)
        case .down: mixer.setLevel(current.level - step, for: id)
        case .reset: mixer.reset(id)
        }

        let updated = mixer.volumeSetting(for: id)
        Toast.shared.show(name,
                          message: updated.isMuted ? "Muted" : "\(Int((updated.level * 100).rounded()))%",
                          symbol: updated.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
    }

    // MARK: - Media keys

    /// Posts a key-down and key-up "system defined" event, the same thing the
    /// keyboard's media keys send. Needs Accessibility to post events.
    static func postMediaKey(_ key: RadialMediaKey) {
        for down in [true, false] {
            let state = down ? 0xA : 0xB
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8, // NX_SUBTYPE_AUX_CONTROL_BUTTONS
                data1: (key.keyType << 16) | (state << 8),
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Screenshot

    static func takeScreenshot(_ mode: RadialScreenshotMode) {
        switch mode {
        case .selectionToClipboard:
            launch("/usr/sbin/screencapture", ["-i", "-c"])
        case .selectionToDesktop:
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")
            let file = desktop.appendingPathComponent("Screenshot \(formatter.string(from: Date())).png")
            launch("/usr/sbin/screencapture", ["-i", file.path])
        case .screenshotApp:
            let url = URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        }
    }

    // MARK: - Shell

    /// Runs the command with the user's login shell environment (zsh -l), detached.
    /// A non-zero exit shows a toast with the last line of its error output.
    static func runShell(_ command: String, title: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let errorPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorPipe
        // Drain stderr while the command runs (keeping only the tail): if we waited for exit,
        // a command writing more than a pipe buffer of errors would block forever.
        let errors = ShellErrorTail()
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            errors.append(handle.availableData)
        }
        process.terminationHandler = { finished in
            errorPipe.fileHandleForReading.readabilityHandler = nil
            errors.append((try? errorPipe.fileHandleForReading.readToEnd()) ?? Data())
            let status = finished.terminationStatus
            guard status != 0 else { return }
            let data = errors.data
            let lastLine = String(decoding: data, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .last
                .map(String.init)
            Task { @MainActor in
                Toast.shared.show("\(title) failed (exit \(status))", message: lastLine, symbol: "terminal.fill", duration: 4)
            }
        }
        do {
            try process.run()
        } catch {
            Toast.shared.show("Couldn't run command", message: error.localizedDescription, symbol: "exclamationmark.triangle.fill")
        }
    }

    // MARK: - Helpers

    private static func launch(_ path: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        do {
            try process.run()
        } catch {
            Toast.shared.show("Couldn't start \(URL(fileURLWithPath: path).lastPathComponent)", message: error.localizedDescription, symbol: "exclamationmark.triangle.fill")
        }
    }

    /// Adds `https://` when the user typed a bare domain.
    static func normalizedURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") || trimmed.hasPrefix("mailto:") {
            return URL(string: trimmed)
        }
        return URL(string: "https://" + trimmed)
    }

    private static func missingTarget(_ slot: RadialSlot) {
        Toast.shared.show("\(slot.title) isn't set up", message: "Choose what it opens in Settings ▸ Radial Menu.", symbol: "exclamationmark.triangle.fill")
    }
}


/// Thread-safe tail (last 8 KB) of a command's error output.
private final class ShellErrorTail: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        buffer.append(chunk)
        if buffer.count > 8192 { buffer = buffer.suffix(8192) }
        lock.unlock()
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}
