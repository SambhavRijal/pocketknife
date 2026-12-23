import AppKit
import Observation
import SwiftUI

/// One thing the user can answer with.
struct AskChoice: Identifiable, Equatable {
    let id: String
    let title: String
    /// Lets the agent go ahead. False for Deny, and for every answer to a plain question.
    let isAllow: Bool
}

/// Something a coding agent is waiting for.
struct AskRequest: Identifiable, Equatable {
    let id: String
    let agent: String
    let project: String?
    let title: String
    /// The whole command, file change or list of answers. Never shortened.
    let detail: String?
    let isCommand: Bool
    let choices: [AskChoice]
    let created: Date
    /// Something to know before answering: hidden characters, no sandbox, or more text than fits.
    var warning: String?
    /// `detail` won't fit a small card, so the card must offer the rest.
    var isLong = false
}

/// Answers Claude Code's permission prompts and questions from the island.
///
/// Claude Code runs `island-ask` (in the tool's Resources) as a hook. The script puts the request in a
/// folder only this user can read, waits a limited time for an answer file, and prints the decision.
/// **Nothing is ever allowed without a click here.** Switched off, quit, timed out, unreadable or
/// unexpected all end the same way: no decision, and the agent asks in its own window.
///
/// Off until the user switches it on and adds the hook lines (`hookLines`) to Claude Code's settings
/// by hand; this tool never edits them.
@Observable
@MainActor
final class AskSource: IslandSource {
    static let shared = AskSource()

    let name = "Questions from Claude"
    private(set) var status: SourceStatus = .off
    /// Waiting requests, oldest first.
    private(set) var pending: [AskRequest] = []

    /// What a waiting request needs besides what's shown.
    private struct Waiting {
        /// Ready-made answer files, by choice id.
        let replies: [String: String]
        /// Tells us when the script ends, for whatever reason.
        let exit: DispatchSourceProcess
    }

    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var waiting: [String: Waiting] = [:]
    /// Answered or refused, until their files are gone.
    @ObservationIgnored private var handled: Set<String> = []

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pocketknife/Island/Ask", isDirectory: true)
    }

    private static var lock: URL { folder.appendingPathComponent("island.lock") }

    private init() {}

    // MARK: - Lifecycle

    func start() {
        guard watcher == nil else {
            if !pending.isEmpty { publish() } // switching messages off may have taken the sign away
            return
        }
        guard Self.prepareFolder() else {
            status = .unavailable("Couldn't make a private folder for questions")
            return
        }
        // Whatever is left from before has nobody waiting for it: a script gives up when the lock goes.
        for name in Self.fileNames() { Self.remove(name) }
        let descriptor = open(Self.folder.path, O_EVTONLY)
        guard descriptor >= 0 else {
            status = .unavailable("Couldn't open the questions folder")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { AskSource.shared.look() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
        // The script checks both lines against the running programs before it asks anything.
        let program = Bundle.main.executableURL?.lastPathComponent ?? ProcessInfo.processInfo.processName
        guard Self.write("\(getpid())\n\(program)\n", to: Self.lock) else {
            stop()
            status = .unavailable("Couldn't get ready for questions")
            return
        }
        status = .running
    }

    /// Removes the lock, so waiting scripts give up at once and the agent asks in its own window.
    func stop() {
        guard status != .off || watcher != nil else { return }
        try? FileManager.default.removeItem(at: Self.lock)
        watcher?.cancel()
        watcher = nil
        for item in waiting.values { item.exit.cancel() }
        waiting = [:]
        handled = []
        pending = []
        status = .off
        IslandCenter.shared.end(id: "ask")
    }

    // MARK: - Answering

    /// When a request last left the list, and the next one moved up.
    @ObservationIgnored private(set) var lastRemoval = Date.distantPast

    /// Sends the user's answer. A choice that doesn't belong to this exact waiting request does nothing.
    func answer(_ request: AskRequest, with choice: AskChoice) {
        guard pending.contains(request), request.choices.contains(choice),
              let reply = waiting[request.id]?.replies[choice.id] else { return }
        // The card may have appeared under a pointer that was already clicking.
        // Or taken the place of one that was just answered, under the second half of a double-click.
        guard Date().timeIntervalSince(max(request.created, lastRemoval)) > 0.5 else { return }
        finish(request.id, reply: reply)
    }

    /// Leaves it to the agent's own window.
    func leaveToAgent(_ request: AskRequest) {
        guard pending.contains(request) else { return }
        finish(request.id, reply: AskParser.noDecision)
    }

    private func finish(_ id: String, reply: String) {
        handled.insert(id)
        if !Self.write(reply, to: Self.folder.appendingPathComponent("\(id).answer")) {
            Self.remove("\(id).request") // the script takes that as "no decision"
        }
        drop(id)
    }

    /// Stops showing a request.
    private func drop(_ id: String) {
        waiting.removeValue(forKey: id)?.exit.cancel()
        if pending.contains(where: { $0.id == id }) {
            pending.removeAll { $0.id == id }
            lastRemoval = Date()
            publish()
        }
    }

    // MARK: - Requests

    /// Something changed in the folder: take in new requests, let go of the ones whose file is gone.
    private func look() {
        guard status == .running else { return }
        let ids = Set(Self.fileNames().filter { $0.hasSuffix(".request") }.map { String($0.dropLast(8)) })
        for id in Array(waiting.keys) where !ids.contains(id) { drop(id) }
        handled.formIntersection(ids)
        for id in ids.sorted() where waiting[id] == nil && !handled.contains(id) { take(id) }
    }

    private func take(_ id: String) {
        // The id becomes a file name, so it must be exactly what the script makes: 32 hex digits.
        guard id.utf8.count == 32, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return }
        guard canBeSeen, pending.count < 8, let data = Self.read("\(id).request"),
              let parsed = AskParser.parse(data, id: id), kill(parsed.pid, 0) == 0 else {
            finish(id, reply: AskParser.noDecision)
            return
        }
        let exit = DispatchSource.makeProcessSource(identifier: parsed.pid, eventMask: .exit, queue: .main)
        exit.setEventHandler {
            MainActor.assumeIsolated { AskSource.shared.scriptEnded(id) }
        }
        exit.resume()
        waiting[id] = Waiting(replies: parsed.replies, exit: exit)
        pending.append(parsed.request)
        publish()
        if IslandSettings.shared.config.inbox.autoExpand { IslandCenter.shared.expand(panel: .activities) }
    }

    /// The script is gone (answered elsewhere, timed out, killed): clean up after it.
    private func scriptEnded(_ id: String) {
        for ending in ["request", "answer", "draft"] { Self.remove("\(id).\(ending)") }
        drop(id)
    }

    /// Don't keep an agent waiting for a card nobody can see.
    private var canBeSeen: Bool {
        let settings = IslandSettings.shared
        return !(settings.isOn(.inbox) && settings.options(.inbox).display == .silent)
            && IslandController.shared.defaultDisplayID != nil
    }

    private func publish() {
        guard let first = pending.first else {
            IslandCenter.shared.end(id: "ask")
            return
        }
        // No Allow button here: this row can cut a command short. The card shows all of it.
        // Shown even when messages are off: questions have their own switch.
        IslandCenter.shared.show(IslandActivity(
            id: "ask", kind: .inbox, leading: .symbol("sparkle", AgentSession.Tool.claude.color),
            trailing: .symbol("hand.raised.fill", .orange), title: first.title,
            subtitle: pending.count > 1 ? "\(pending.count) waiting" : first.project,
            isTransient: false, isCritical: true), evenIfOff: true)
    }

    // MARK: - Files

    private static func prepareFolder() -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Looks at the item itself, so a link to another folder is refused.
        guard let found = try? fm.attributesOfItem(atPath: folder.path),
              found[.type] as? FileAttributeType == .typeDirectory,
              (found[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { return false }
        return (try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)) != nil
    }

    private static func fileNames() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { name in [".request", ".answer", ".draft", ".lock"].contains { name.hasSuffix($0) } }
    }

    private static func remove(_ name: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }

    /// A plain file of this user, of a sensible size.
    private static func read(_ name: String) -> Data? {
        let url = folder.appendingPathComponent(name)
        guard let found = try? FileManager.default.attributesOfItem(atPath: url.path),
              found[.type] as? FileAttributeType == .typeRegular,
              (found[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let size = (found[.size] as? NSNumber)?.intValue, size <= 262_144 else { return nil }
        return try? Data(contentsOf: url)
    }

    /// Writes beside the target first and then renames, so nobody reads half a file.
    private static func write(_ text: String, to url: URL) -> Bool {
        let draft = folder.appendingPathComponent("\(UUID().uuidString).draft")
        guard FileManager.default.createFile(atPath: draft.path, contents: Data(text.utf8),
                                             attributes: [.posixPermissions: 0o600]) else { return false }
        guard rename(draft.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: draft)
            return false
        }
        return true
    }

    // MARK: - Setup

    /// The script in the tool's Resources.
    static var script: URL? {
        Bundle(for: AskSource.self).url(forResource: "island-ask", withExtension: nil, subdirectory: "Island")
    }

    /// The hook lines for ~/.claude/settings.json, for the user to copy; nil if the script is missing.
    static var hookLines: String? {
        guard let script else { return nil }
        let quoted = "'" + script.path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        // Claude Code's own limit is a little longer than the script's 60 seconds.
        func hook(_ matcher: String, _ kind: String) -> [String: Any] {
            let run: [String: Any] = ["type": "command", "command": "/bin/sh \(quoted) \(kind)", "timeout": 90]
            return ["matcher": matcher, "hooks": [run]]
        }
        let hooks: [String: Any] = [
            "PermissionRequest": [hook("*", "permission")],
            "PreToolUse": [hook("AskUserQuestion", "question")],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: ["hooks": hooks],
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// What to do with the lines, and how to undo it.
    static let setupText = """
        Add these lines to ~/.claude/settings.json (if it already has "hooks", merge them in), then start a new \
        Claude Code session. Claude's permission prompts and questions wait here for up to a minute; \
        without an answer, Claude asks in its own window. To undo it, delete the lines again. Switching this \
        off here also stops it at once.
        """
}

// MARK: - Reading a request

/// Turns a request file into something to show, and prepares the exact answer for each choice.
/// Anything it doesn't fully understand is nil: the agent then asks by itself.
enum AskParser {
    struct Parsed {
        let request: AskRequest
        let pid: pid_t
        let replies: [String: String]
    }

    static let noDecision = "none"

    /// The first line is `1 <permission|question> <pid>`; the rest is the hook's JSON as Claude Code sent it.
    static func parse(_ data: Data, id: String) -> Parsed? {
        guard let newline = data.firstIndex(of: 10),
              let head = String(data: Data(data[data.startIndex..<newline]), encoding: .utf8) else { return nil }
        let parts = head.split(separator: " ").map(String.init)
        guard parts.count == 3, parts[0] == "1", let pid = pid_t(parts[2]), pid > 1,
              let hook = try? JSONSerialization.jsonObject(with: Data(data[data.index(after: newline)...])) as? [String: Any],
              let tool = hook["tool_name"] as? String, !tool.isEmpty,
              let input = hook["tool_input"] as? [String: Any],
              let event = hook["hook_event_name"] as? String else { return nil }
        var project: String?
        if let folder = hook["cwd"] as? String, !folder.isEmpty {
            project = String(reveal((folder as NSString).lastPathComponent).text.prefix(60))
        }
        if parts[1] == "permission", event == "PermissionRequest" {
            return permission(tool, input, id: id, pid: pid, project: project)
        }
        if parts[1] == "question", event == "PreToolUse", tool == "AskUserQuestion" {
            return question(input, id: id, pid: pid, project: project)
        }
        return nil
    }

    private static func permission(_ tool: String, _ input: [String: Any], id: String, pid: pid_t, project: String?) -> Parsed? {
        // These two want more than a yes, so they stay in the agent's window.
        guard !["AskUserQuestion", "ExitPlanMode"].contains(tool) else { return nil }
        var warnings: [String] = []
        let title: String
        let raw: String
        var isCommand = false
        let known: Set<String> = ["command", "description", "timeout", "run_in_background", "dangerouslyDisableSandbox"]
        if tool == "Bash", let command = input["command"] as? String, Set(input.keys).isSubset(of: known) {
            title = "Claude wants to run a command"
            raw = command
            isCommand = true
            if input["dangerouslyDisableSandbox"] as? Bool == true { warnings.append("Runs outside Claude Code's sandbox.") }
        } else {
            title = "Claude wants to \(purpose(of: tool))"
            raw = describe(input)
        }
        let shown = reveal(raw)
        // Nobody reads this much on a card.
        guard shown.text.count <= 20_000 else { return nil }
        if shown.hidden { warnings.append("Contains hidden characters, shown as [U+…].") }
        if raw.range(of: #"[ \t]{60,}\S|\n([ \t]*\n){5,}"#, options: .regularExpression) != nil {
            warnings.append("Has big gaps. Read it to the end.")
        }
        let isLong = shown.text.count > 400 || shown.text.components(separatedBy: "\n").count > 5
        if isLong { warnings.append("Long: scroll to read all of it.") }
        let request = AskRequest(
            id: id, agent: "Claude Code", project: project, title: title, detail: shown.text.isEmpty ? nil : shown.text,
            isCommand: isCommand,
            choices: [AskChoice(id: "deny", title: "Deny", isAllow: false), AskChoice(id: "allow", title: "Allow once", isAllow: true),
                      AskChoice(id: "leave", title: "Answer in Claude's window", isAllow: false)],
            created: Date(), warning: warnings.isEmpty ? nil : warnings.joined(separator: " "), isLong: isLong)
        return Parsed(request: request, pid: pid, replies: ["deny": "deny", "allow": "allow", "leave": noDecision])
    }

    /// One question with one answer. Several questions, or several answers, need the agent's own form.
    private static func question(_ input: [String: Any], id: String, pid: pid_t, project: String?) -> Parsed? {
        guard let questions = input["questions"] as? [[String: Any]], questions.count == 1, let only = questions.first,
              only["multiSelect"] as? Bool != true,
              let text = only["question"] as? String, !text.isEmpty, text.count <= 1_000,
              let options = only["options"] as? [[String: Any]], (2...6).contains(options.count) else { return nil }
        let labels = options.compactMap { $0["label"] as? String }.filter { !$0.isEmpty && $0.count <= 200 }
        guard labels.count == options.count, Set(labels).count == labels.count else { return nil }

        var choices: [AskChoice] = []
        var replies: [String: String] = [:]
        for (index, label) in labels.enumerated() {
            // The documented way to answer: allow the tool with its own input plus the answers.
            var answered = input
            answered["answers"] = [text: label]
            let output: [String: Any] = ["hookEventName": "PreToolUse", "permissionDecision": "allow", "updatedInput": answered]
            guard let data = try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": output]) else { return nil }
            choices.append(AskChoice(id: "option.\(index)", title: reveal(label, joiners: true).text, isAllow: false))
            replies["option.\(index)"] = String(decoding: data, as: UTF8.self) + "\nend"
        }
        // Another answer, or a longer one, is typed there.
        choices.append(AskChoice(id: "leave", title: "Answer in Claude's window", isAllow: false))
        replies["leave"] = noDecision

        var lines: [String] = []
        for option in options {
            if let label = option["label"] as? String, let about = option["description"] as? String, !about.isEmpty {
                lines.append("\(label): \(about)")
            }
        }
        let detail = reveal(lines.joined(separator: "\n"), joiners: true).text
        guard detail.count <= 4_000 else { return nil }
        let request = AskRequest(id: id, agent: "Claude Code", project: project, title: reveal(text, joiners: true).text,
                                 detail: detail.isEmpty ? nil : detail, isCommand: false, choices: choices, created: Date(),
                                 isLong: detail.count > 400)
        return Parsed(request: request, pid: pid, replies: replies)
    }

    private static func purpose(of tool: String) -> String {
        switch tool {
        case "Bash": return "run a command"
        case "Write": return "write a file"
        case "Edit", "MultiEdit", "NotebookEdit": return "change a file"
        case "Read": return "read a file"
        case "WebFetch": return "open a web page"
        case "WebSearch": return "search the web"
        default:
            let parts = tool.components(separatedBy: "__")
            let isServer = parts.count >= 3 && parts[0] == "mcp"
            let text = isServer ? "use \(parts.dropFirst(2).joined(separator: "__")) from \(parts[1])" : "use \(tool)"
            return String(reveal(text).text.prefix(120))
        }
    }

    /// Every field of the input, with the ones that say where first.
    private static func describe(_ input: [String: Any]) -> String {
        let first = ["command", "file_path", "notebook_path", "path", "url"]
        let keys = first.filter { input[$0] != nil } + input.keys.filter { !first.contains($0) }.sorted()
        var lines: [String] = []
        for key in keys {
            let value: Any = input[key] ?? ""
            if let text = value as? String {
                lines.append(text.contains("\n") ? "\(key):\n\(text)" : "\(key): \(text)")
            } else if let data = try? JSONSerialization.data(withJSONObject: value,
                                                             options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) {
                lines.append("\(key): \(String(decoding: data, as: UTF8.self))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Makes characters visible that could make text look like something else: control characters,
    /// right-to-left overrides, zero-width marks, odd spaces. They become [U+202E] and so on.
    /// `joiners` leaves the zero-width joiners alone: ordinary writing in Nepali and other scripts needs
    /// them. Never for commands.
    static func reveal(_ text: String, joiners: Bool = false) -> (text: String, hidden: Bool) {
        var result = String.UnicodeScalarView()
        var hidden = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\t" || scalar == " " || scalar.value == 0xFE0F // FE0F: emoji style
                || (joiners && (scalar.value == 0x200C || scalar.value == 0x200D)) {
                result.append(scalar)
                continue
            }
            var isOdd = scalar.properties.isDefaultIgnorableCodePoint
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator, .surrogate, .privateUse, .unassigned:
                isOdd = true
            default:
                break
            }
            if isOdd {
                hidden = true
                result.append(contentsOf: String(format: "[U+%04X]", scalar.value).unicodeScalars)
            } else {
                result.append(scalar)
            }
        }
        return (String(result), hidden)
    }
}
