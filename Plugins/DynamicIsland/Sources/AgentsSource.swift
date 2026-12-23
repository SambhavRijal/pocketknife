import AppKit
import Observation
import SwiftUI

/// A coding-agent session seen in its local log today.
struct AgentSession: Identifiable, Equatable {
    enum Tool: String { case claude, codex
        var title: String { self == .claude ? "Claude Code" : "Codex" }
        var symbol: String { self == .claude ? "sparkle" : "chevron.left.forwardslash.chevron.right" }
        var color: Color { self == .claude ? Color(red: 0.85, green: 0.47, blue: 0.34) : Color(red: 0.45, green: 0.62, blue: 1) }
    }

    let id: String
    var tool: Tool
    var cwd: String?
    var lastActivity: Date
    /// New text the agent read today, without what it reused from its cache.
    var inputTokens = 0
    var outputTokens = 0
    var cachedTokens = 0
    var replies = 0
    /// The log says the agent still has something to do: only a real end of its turn closes this.
    var isTurnOpen = false
    /// When the last turn ended, if the log says so.
    var finished: Date?

    var tokens: Int { inputTokens + outputTokens }

    var project: String {
        guard let cwd, !cwd.isEmpty else { return tool.title }
        return (cwd as NSString).lastPathComponent
    }

    /// Busy, and the log moved lately. A long build is quiet, not finished.
    var isWorking: Bool { isWorking(at: Date()) }

    func isWorking(at now: Date) -> Bool { isTurnOpen && now.timeIntervalSince(lastActivity) < 120 }

    var stateText: String { stateText(at: Date()) }

    func stateText(at now: Date) -> String {
        if isWorking(at: now) { return "Working" }
        if isTurnOpen { return "Quiet for \(Self.span(now.timeIntervalSince(lastActivity)))" }
        guard let finished else { return "Open" }
        let age = now.timeIntervalSince(finished)
        return age < 60 ? "Finished just now" : "Finished \(Self.span(age)) ago"
    }

    private static func span(_ seconds: Double) -> String {
        let minutes = max(1, Int(seconds / 60))
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h"
    }
}

/// What the logs say about today.
struct AgentReport: Equatable {
    var sessions: [AgentSession] = []
    /// Tokens read and written in each hour of today, without reused ones.
    var hourly = [Int](repeating: 0, count: 24)
    /// Part of today was in a log too large to read whole, so the numbers are a minimum.
    var isPartial = false
}

/// Follows Claude Code and Codex from their own session logs on this Mac (~/.claude/projects,
/// ~/.codex/sessions): which sessions are working right now, which just finished, and how many
/// tokens went through today. Only new bytes are read, every few seconds, while this is on.
@Observable
@MainActor
final class AgentsSource: IslandSource {
    static let shared = AgentsSource()

    let name = "AI Agents"
    private(set) var status: SourceStatus = .off
    private(set) var sessions: [AgentSession] = []
    private(set) var hourly: [Int] = []
    private(set) var isPartial = false

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let scanner = AgentLogScanner()
    @ObservationIgnored private var scanning = false
    /// Sessions with an open turn at the last look; nil before the first one.
    @ObservationIgnored private var wasOpen: Set<String>?

    private init() {}

    var inputToday: Int { sessions.reduce(0) { $0 + $1.inputTokens } }
    var outputToday: Int { sessions.reduce(0) { $0 + $1.outputTokens } }
    var cachedToday: Int { sessions.reduce(0) { $0 + $1.cachedTokens } }
    var tokensToday: Int { inputToday + outputToday }
    var working: [AgentSession] { sessions.filter(\.isWorking) }

    func start() {
        guard timer == nil else { return }
        status = .running
        refresh()
        let timer = Timer(timeInterval: 6, repeats: true) { _ in
            MainActor.assumeIsolated { AgentsSource.shared.refresh() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        sessions = []
        hourly = []
        isPartial = false
        wasOpen = nil
        status = .off
        IslandCenter.shared.end(kind: .agents)
    }

    func refresh() {
        guard !scanning else { return }
        scanning = true
        let scanner = scanner
        Task {
            let found = await Task.detached(priority: .utility) { scanner.scan() }.value
            AgentsSource.shared.apply(found)
        }
    }

    func open(_ session: AgentSession) {
        guard let cwd = session.cwd else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: cwd, isDirectory: true))
    }

    private func apply(_ report: AgentReport) {
        scanning = false
        guard status == .running else { return } // switched off while reading
        sessions = report.sessions.sorted { $0.lastActivity > $1.lastActivity }
        hourly = report.hourly
        isPartial = report.isPartial
        let now = Date()

        // Finished: its turn was open at the last look, and the log now says it ended.
        for session in sessions where !session.isTurnOpen && session.finished != nil && wasOpen?.contains(session.id) == true {
            IslandCenter.shared.show(IslandActivity(
                id: "agents.done:\(session.id)", kind: .agents, leading: .symbol("checkmark.circle.fill", .green),
                trailing: .symbol(session.tool.symbol, session.tool.color),
                title: "\(session.tool.title) finished in \(session.project)",
                subtitle: "\(Self.short(session.tokens)) tokens today", isTransient: true,
                actions: [IslandAction(id: "open", title: "Open Folder", symbol: "folder") { AgentsSource.shared.open(session) }]),
                seconds: 6)
        }
        wasOpen = Set(sessions.filter(\.isTurnOpen).map(\.id))

        // Once it shows it stays through a quiet spell, such as a long build, so the icon doesn't
        // come and go. The Agents tab says how long each one has been quiet.
        let busy = sessions.filter { $0.isTurnOpen && now.timeIntervalSince($0.lastActivity) < 600 }
        if let first = busy.first {
            let title = busy.count == 1 ? "\(first.tool.title) is working in \(first.project)" : "\(busy.count) agents working"
            IslandCenter.shared.show(IslandActivity(
                id: "agents", kind: .agents, leading: .symbol(first.tool.symbol, first.tool.color),
                // Not the moving bars: those mean music.
                trailing: .symbol("ellipsis", first.tool.color),
                title: title, subtitle: "\(Self.short(tokensToday)) tokens today"))
        } else {
            IslandCenter.shared.end(id: "agents")
        }
    }

    static func short(_ count: Int) -> String {
        switch count {
        case 999_500...: String(format: "%.1fM", Double(count) / 1_000_000)
        case 1_000...: String(format: "%.0fk", Double(count) / 1_000)
        default: "\(count)"
        }
    }
}

/// Reads the agents' JSONL logs incrementally. Used from one background task at a time.
final class AgentLogScanner: @unchecked Sendable {
    private struct Usage {
        var input = 0, output = 0, cached = 0
    }

    private struct FileState {
        var offset: UInt64 = 0
        /// Codex writes running totals; this is the last one seen. Nil until one is known.
        var total: Usage?
    }

    private var files: [String: FileState] = [:]
    private var sessions: [String: AgentSession] = [:]
    /// What each Claude reply has been counted for. One reply fills several log lines, and a resumed
    /// or forked session copies old ones into a new file.
    private var counted: [String: Usage] = [:]
    private var hourly = [Int](repeating: 0, count: 24)
    private var isPartial = false
    private var day: Date
    private let home: URL
    private let largest: UInt64
    private let fm = FileManager.default
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let isoPlain = ISO8601DateFormatter()

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, largest: UInt64 = 32_000_000) {
        self.home = home
        self.largest = largest
        day = Calendar.current.startOfDay(for: Date())
    }

    func scan() -> AgentReport {
        let today = Calendar.current.startOfDay(for: Date())
        if today != day {
            files = [:]; sessions = [:]; counted = [:]
            hourly = [Int](repeating: 0, count: 24)
            isPartial = false
            day = today
        }

        // Claude Code: ~/.claude/projects/<project>/<session>.jsonl, and the helpers a session starts
        // in <session>/subagents/*.jsonl, which count for that session.
        let claudeRoot = home.appendingPathComponent(".claude/projects")
        for project in names(in: claudeRoot) {
            let folder = claudeRoot.appendingPathComponent(project)
            let entries = names(in: folder)
            for name in entries where name.hasSuffix(".jsonl") {
                let path = folder.appendingPathComponent(name).path
                read(path, session: path, tool: .claude)
            }
            for name in entries where !name.contains(".") {
                let helpers = folder.appendingPathComponent("\(name)/subagents")
                for helper in names(in: helpers) where helper.hasSuffix(".jsonl") {
                    read(helpers.appendingPathComponent(helper).path,
                         session: folder.appendingPathComponent("\(name).jsonl").path, tool: .claude, isHelper: true)
                }
            }
        }

        // Codex: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl, by the day a session began. One from the
        // days before may still be going.
        for back in 0...3 {
            guard let date = Calendar.current.date(byAdding: .day, value: -back, to: day) else { continue }
            let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
            let folder = home.appendingPathComponent(String(format: ".codex/sessions/%04d/%02d/%02d",
                                                            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
            for name in names(in: folder) where name.hasSuffix(".jsonl") {
                let path = folder.appendingPathComponent(name).path
                read(path, session: path, tool: .codex)
            }
        }

        return AgentReport(sessions: sessions.values.filter { $0.tokens > 0 || $0.isWorking },
                           hourly: hourly, isPartial: isPartial)
    }

    private func names(in folder: URL) -> [String] {
        (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private func read(_ path: String, session id: String, tool: AgentSession.Tool, isHelper: Bool = false) {
        guard let attributes = try? fm.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date, modified >= day,
              let size = (attributes[.size] as? NSNumber)?.uint64Value else { return }
        var session = sessions[id] ?? AgentSession(id: id, tool: tool, cwd: nil, lastActivity: modified)
        session.lastActivity = max(session.lastActivity, modified)
        defer { sessions[id] = session }
        var state = files[path] ?? FileState(total: tool == .codex ? Usage() : nil)
        defer { files[path] = state }
        guard size > state.offset, let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        // Very large logs: only the newest part.
        let skipped = state.offset == 0 && size > largest
        if skipped {
            state.offset = size - largest
            state.total = nil // the running total so far is unknown
        }
        try? handle.seek(toOffset: state.offset)
        guard let data = try? handle.readToEnd(), let lastNewline = data.lastIndex(of: 10) else { return }
        let complete = data[data.startIndex...lastNewline]
        state.offset += UInt64(complete.count)
        var isFirst = true
        for line in complete.split(separator: 10) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            let date = (object["timestamp"] as? String).flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }
            if skipped, isFirst, let date {
                isFirst = false
                if date >= day { isPartial = true } // some of today was in the part left out
            }
            switch tool {
            case .claude: readClaude(object, date: date, isHelper: isHelper, into: &session)
            case .codex: readCodex(object, date: date, state: &state, into: &session)
            }
        }
    }

    private func isToday(_ date: Date?) -> Bool { date.map { $0 >= day } ?? true }

    private func add(_ usage: Usage, at date: Date?, to session: inout AgentSession) {
        session.inputTokens += usage.input
        session.outputTokens += usage.output
        session.cachedTokens += usage.cached
        let hour = Calendar.current.component(.hour, from: date ?? Date())
        if hourly.indices.contains(hour) { hourly[hour] += usage.input + usage.output }
    }

    private func close(_ session: inout AgentSession, at date: Date?) {
        session.isTurnOpen = false
        session.finished = date ?? session.lastActivity
    }

    /// Stopped by hand: no longer working, and nothing to announce.
    private func stop(_ session: inout AgentSession) {
        session.isTurnOpen = false
        session.finished = nil
    }

    // MARK: - Claude Code

    private func readClaude(_ object: [String: Any], date: Date?, isHelper: Bool, into session: inout AgentSession) {
        if !isHelper, let cwd = object["cwd"] as? String { session.cwd = cwd }
        guard let message = object["message"] as? [String: Any] else { return }
        let isSide = isHelper || object["isSidechain"] as? Bool == true

        if object["type"] as? String == "user" {
            // A helper's turns say nothing about the session's own.
            guard !isSide, object["isMeta"] as? Bool != true,
                  object["isCompactSummary"] as? Bool != true else { return }
            let parts = message["content"] as? [[String: Any]] ?? []
            let text = (message["content"] as? String ?? parts.compactMap { $0["text"] as? String }.joined(separator: "\n"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("[Request interrupted") {
                stop(&session)
            } else if !["<command-", "<local-command", "<bash-"].contains(where: text.hasPrefix) {
                // Claude Code's own slash-command lines don't start a turn.
                session.isTurnOpen = true
            }
            return
        }

        guard object["type"] as? String == "assistant" else { return }
        if !isSide {
            switch message["stop_reason"] as? String {
            case nil, "tool_use", "pause_turn": session.isTurnOpen = true
            default: close(&session, at: date)
            }
        }
        guard isToday(date), let usage = message["usage"] as? [String: Any] else { return }
        func number(_ key: String) -> Int { max(0, (usage[key] as? Int) ?? 0) }
        let now = Usage(input: number("input_tokens") + number("cache_creation_input_tokens"),
                        output: number("output_tokens"), cached: number("cache_read_input_tokens"))
        guard let id = message["id"] as? String ?? object["uuid"] as? String else { return }
        let before = counted[id]
        if before == nil, !isSide { session.replies += 1 }
        let old = before ?? Usage()
        add(Usage(input: max(0, now.input - old.input), output: max(0, now.output - old.output),
                  cached: max(0, now.cached - old.cached)), at: date, to: &session)
        counted[id] = Usage(input: max(now.input, old.input), output: max(now.output, old.output),
                            cached: max(now.cached, old.cached))
    }

    // MARK: - Codex

    private func readCodex(_ object: [String: Any], date: Date?, state: inout FileState, into session: inout AgentSession) {
        guard let payload = object["payload"] as? [String: Any] else { return }
        if let cwd = payload["cwd"] as? String { session.cwd = cwd }
        switch payload["type"] as? String {
        case "token_count":
            guard let info = payload["info"] as? [String: Any], let total = info["total_token_usage"] as? [String: Any] else { return }
            func number(_ key: String) -> Int { max(0, (total[key] as? Int) ?? 0) }
            // Its input includes what was reused.
            let cached = min(number("cached_input_tokens"), number("input_tokens"))
            let now = Usage(input: number("input_tokens") - cached, output: number("output_tokens"), cached: cached)
            defer { state.total = now }
            guard let old = state.total, isToday(date) else { return }
            // A smaller total means the count started again.
            let restarted = now.output < old.output || now.input + now.cached < old.input + old.cached
            let base = restarted ? Usage() : old
            add(Usage(input: max(0, now.input - base.input), output: max(0, now.output - base.output),
                      cached: max(0, now.cached - base.cached)), at: date, to: &session)
        case "agent_message":
            if isToday(date) { session.replies += 1 }
        case "task_started", "user_message":
            session.isTurnOpen = true
        case "task_complete":
            close(&session, at: date)
        case "turn_aborted":
            stop(&session)
        default:
            break
        }
    }
}
