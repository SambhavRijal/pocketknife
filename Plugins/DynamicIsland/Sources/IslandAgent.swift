import AppKit
import Foundation

/// Lets Claude do things on the Mac from the island, not just talk: "focus for 40 minutes and
/// play some music", "open Figma and my portfolio site", "turn on dark mode", "run my Morning
/// shortcut". Claude answers normally and adds one `@@do {json}` line per action; only the
/// actions below exist, and each one is something you could undo or do yourself in a click.
@MainActor
enum IslandAgent {
    static let instructions = """
    You can also act on this Mac. When the user asks you to do something these actions cover, \
    add one line per action at the very end of your reply, exactly in this form (one JSON object, \
    no code fence):
    @@do {"action":"timer","minutes":25,"label":"Writing"}
    Actions:
    timer {minutes, label?} · pomodoro {} · stopwatch {}
    open_app {name} · quit_app {name} · open_url {url} · web_search {query}
    music {command: play|pause|next|previous}
    volume {percent: 0-100} · mute {on: true|false}
    dark_mode {on: true|false}
    shortcut {name}  (runs one of the user's Shortcuts)
    copy {text}  (puts text on the clipboard)
    Say briefly what you did in words too. Never invent actions that aren't listed.
    """

    static let marker = "@@do"

    /// One action line, read but not run.
    struct Command {
        let action: String
        let arguments: [String: Any]
    }

    /// Takes the action lines out of a reply. Whether they run is up to the caller.
    static func takeCommands(from reply: inout String) -> [Command] {
        var kept: [String] = []
        var found: [Command] = []
        for line in reply.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(marker) else { kept.append(line); continue }
            let json = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            guard let data = json.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let action = object["action"] as? String else { continue }
            found.append(Command(action: action, arguments: object))
        }
        reply = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return found
    }

    /// Runs commands one after another and returns what was done, for the chat.
    static func run(_ commands: [Command]) async -> [String] {
        var done: [String] = []
        for command in commands {
            if let result = await run(command.action, command.arguments) { done.append(result) }
        }
        return done
    }

    /// Hides action lines while a reply is still streaming in.
    static func visibleText(_ text: String) -> String {
        guard text.contains(marker) else { return text }
        return text.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(marker) && !$0.hasPrefix("@@") }
            .joined(separator: "\n")
    }

    private static func run(_ action: String, _ args: [String: Any]) async -> String? {
        func string(_ key: String) -> String? { (args[key] as? String)?.trimmingCharacters(in: .whitespaces) }
        func number(_ key: String) -> Double? { (args[key] as? Double) ?? (args[key] as? Int).map(Double.init) }
        func bool(_ key: String) -> Bool { (args[key] as? Bool) ?? true }

        switch action {
        case "timer":
            guard let minutes = number("minutes"), minutes > 0, minutes <= 24 * 60 else { return nil }
            TimerSource.shared.startCountdown(minutes: minutes, label: string("label"))
            return "Timer · \(Calculator.format(minutes)) min"
        case "pomodoro":
            TimerSource.shared.startPomodoro()
            return "Pomodoro started"
        case "stopwatch":
            TimerSource.shared.startStopwatch()
            return "Stopwatch started"
        case "open_app":
            guard let name = string("name"), !name.isEmpty else { return nil }
            return await shell("/usr/bin/open", ["-a", name]) ? "Opened \(name)" : "Couldn't find \(name)"
        case "quit_app":
            guard let name = string("name")?.lowercased(), !name.isEmpty else { return nil }
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.localizedName?.lowercased() == name && $0.bundleIdentifier != Bundle.main.bundleIdentifier
            }
            apps.forEach { $0.terminate() }
            return apps.isEmpty ? "\(name) isn't running" : "Quit \(apps[0].localizedName ?? name)"
        case "open_url":
            guard let text = string("url"), let url = URL(string: text),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            NSWorkspace.shared.open(url)
            return "Opened \(url.host ?? text)"
        case "web_search":
            guard let query = string("query"),
                  let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "https://www.google.com/search?q=\(encoded)") else { return nil }
            NSWorkspace.shared.open(url)
            return "Searched “\(query)”"
        case "music":
            let source = NowPlayingSource.shared
            switch string("command") {
            case "next": source.next(); return "Next track"
            case "previous": source.previous(); return "Previous track"
            case "pause":
                if source.track?.isPlaying == true { source.playPause() }
                return "Paused"
            default:
                if source.track?.isPlaying != true {
                    if source.track == nil { _ = await shell("/usr/bin/open", ["-a", "Music"]) }
                    source.playPause()
                }
                return "Playing"
            }
        case "volume":
            guard let percent = number("percent") else { return nil }
            let level = Int(min(100, max(0, percent)))
            return appleScript("set volume output volume \(level)") ? "Volume \(level)%" : nil
        case "mute":
            let on = bool("on")
            return appleScript("set volume output muted \(on)") ? (on ? "Muted" : "Unmuted") : nil
        case "dark_mode":
            let on = bool("on")
            let ok = appleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)")
            return ok ? (on ? "Dark mode on" : "Light mode on") : "Allow Pocketknife to control System Events"
        case "shortcut":
            guard let name = string("name"), !name.isEmpty else { return nil }
            return await shell("/usr/bin/shortcuts", ["run", name]) ? "Ran “\(name)”" : "No shortcut called “\(name)”"
        case "copy":
            guard let text = args["text"] as? String, !text.isEmpty else { return nil }
            ClipboardSource.shared.copy(text)
            return "Copied to the clipboard"
        default:
            return nil
        }
    }

    /// Runs a program without holding up the main thread; a slow Shortcut can take minutes.
    private static func shell(_ path: String, _ arguments: [String]) async -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return await withCheckedContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }

    private static func appleScript(_ source: String) -> Bool {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil
    }
}
