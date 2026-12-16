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
    var tokens: Int
    var replies: Int

    var project: String {
        guard let cwd, !cwd.isEmpty else { return tool.title }
        return (cwd as NSString).lastPathComponent
    }

    func isWorking(at now: Date = Date()) -> Bool { now.timeIntervalSince(lastActivity) < 40 }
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

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let scanner = AgentLogScanner()
    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var wasWorking: Set<String> = []

    private init() {}

    var tokensToday: Int { sessions.reduce(0) { $0 + $1.tokens } }
    var repliesToday: Int { sessions.reduce(0) { $0 + $1.replies } }
    var working: [AgentSession] { sessions.filter { $0.isWorking() } }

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
        wasWorking = []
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

    private func apply(_ found: [AgentSession]) {
        scanning = false
        sessions = found.sorted { $0.lastActivity > $1.lastActivity }
        let now = Date()
        let busy = sessions.filter { $0.isWorking(at: now) }
        let busyIDs = Set(busy.map(\.id))

        // Finished: was working a moment ago, quiet now.
        for id in wasWorking.subtracting(busyIDs) {
            guard let session = sessions.first(where: { $0.id == id }) else { continue }
            IslandCenter.shared.show(IslandActivity(
                id: "agents.done:\(id)", kind: .agents, leading: .symbol("checkmark.circle.fill", .green),
                trailing: .symbol(session.tool.symbol, session.tool.color),
                title: "\(session.tool.title) finished in \(session.project)",
                subtitle: "\(Self.short(session.tokens)) tokens today", isTransient: true,
                actions: [IslandAction(id: "open", title: "Open Folder", symbol: "folder") { AgentsSource.shared.open(session) }]),
                seconds: 6)
        }
        wasWorking = busyIDs

        if let first = busy.first {
            let title = busy.count == 1 ? "\(first.tool.title) is working in \(first.project)" : "\(busy.count) agents working"
            IslandCenter.shared.show(IslandActivity(
                id: "agents", kind: .agents, leading: .symbol(first.tool.symbol, first.tool.color),
                trailing: busy.count > 1 ? .text("\(busy.count)", first.tool.color) : .waveform(first.tool.color, true),
                title: title, subtitle: "\(Self.short(tokensToday)) tokens today"))
        } else {
            IslandCenter.shared.end(id: "agents")
        }
    }

    static func short(_ count: Int) -> String {
        switch count {
        case 1_000_000...: String(format: "%.1fM", Double(count) / 1_000_000)
        case 1_000...: String(format: "%.0fk", Double(count) / 1_000)
        default: "\(count)"
        }
    }
}

/// Reads the agents' JSONL logs incrementally. Used from one background task at a time.
final class AgentLogScanner: @unchecked Sendable {
    private struct FileState {
        var offset: UInt64 = 0
        var session: AgentSession
    }

    private var files: [String: FileState] = [:]
    private var day = Calendar.current.startOfDay(for: Date())
    private let fm = FileManager.default
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let isoPlain = ISO8601DateFormatter()

    func scan() -> [AgentSession] {
        let today = Calendar.current.startOfDay(for: Date())
        if today != day { files = [:]; day = today }
        let home = fm.homeDirectoryForCurrentUser

        // Claude Code: ~/.claude/projects/<project>/<session>.jsonl
        let claudeRoot = home.appendingPathComponent(".claude/projects")
        for project in (try? fm.contentsOfDirectory(atPath: claudeRoot.path)) ?? [] {
            let folder = claudeRoot.appendingPathComponent(project)
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".jsonl") {
                read(folder.appendingPathComponent(name).path, tool: .claude)
            }
        }

        // Codex: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let codexDay = home.appendingPathComponent(String(format: ".codex/sessions/%04d/%02d/%02d",
                                                          parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
        for name in (try? fm.contentsOfDirectory(atPath: codexDay.path)) ?? [] where name.hasSuffix(".jsonl") {
            read(codexDay.appendingPathComponent(name).path, tool: .codex)
        }

        return files.values.map(\.session).filter { $0.replies > 0 || $0.isWorking() }
    }

    private func read(_ path: String, tool: AgentSession.Tool) {
        guard let attributes = try? fm.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date, modified >= day,
              let size = (attributes[.size] as? NSNumber)?.uint64Value else { return }
        var state = files[path] ?? FileState(session: AgentSession(id: path, tool: tool, cwd: nil, lastActivity: modified,
                                                                   tokens: 0, replies: 0))
        state.session.lastActivity = modified
        guard size > state.offset, let handle = FileHandle(forReadingAtPath: path) else {
            files[path] = state
            return
        }
        defer { try? handle.close() }
        // Very large logs: only the last few MB matter for today.
        if state.offset == 0, size > 8_000_000 { state.offset = size - 8_000_000 }
        try? handle.seek(toOffset: state.offset)
        guard let data = try? handle.readToEnd(), let lastNewline = data.lastIndex(of: 10) else {
            files[path] = state
            return
        }
        let complete = data[data.startIndex...lastNewline]
        state.offset += UInt64(complete.count)
        for line in complete.split(separator: 10) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if let stamp = object["timestamp"] as? String,
               let date = iso.date(from: stamp) ?? isoPlain.date(from: stamp), date < day { continue }
            switch tool {
            case .claude: readClaude(object, into: &state.session)
            case .codex: readCodex(object, into: &state.session)
            }
        }
        files[path] = state
    }

    private func readClaude(_ object: [String: Any], into session: inout AgentSession) {
        if let cwd = object["cwd"] as? String { session.cwd = cwd }
        guard object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any] else { return }
        let keys = ["input_tokens", "output_tokens", "cache_creation_input_tokens"]
        session.tokens += keys.reduce(0) { $0 + ((usage[$1] as? Int) ?? 0) }
        session.replies += 1
    }

    private func readCodex(_ object: [String: Any], into session: inout AgentSession) {
        guard let payload = object["payload"] as? [String: Any] else { return }
        if let cwd = payload["cwd"] as? String { session.cwd = cwd }
        switch payload["type"] as? String {
        case "token_count":
            if let info = payload["info"] as? [String: Any],
               let total = info["total_token_usage"] as? [String: Any],
               let tokens = total["total_tokens"] as? Int {
                session.tokens = max(session.tokens, tokens)
            }
        case "agent_message":
            session.replies += 1
        default:
            break
        }
    }
}
