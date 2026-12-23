import SwiftUI

/// Your coding agents at a glance: a waiting question first, then today's tokens and who's working.
struct AgentsPanel: View {
    private var source: AgentsSource { .shared }

    @State private var answered: AnsweredAsk?
    @State private var askIsLong = false

    var body: some View {
        let asks = AskSource.shared.pending
        let showsAsk = AskStack.isNeeded(answered)

        VStack(alignment: .leading, spacing: IslandTheme.spaceM) {
            if showsAsk {
                // The question takes the summary's place, and a long one the sessions' too.
                AskStack(answered: $answered, isLong: $askIsLong)
            } else if source.inputToday + source.outputToday > 0 {
                AgentsSummary()
                    .transition(.opacity)
            }
            if !source.sessions.isEmpty {
                if !(showsAsk && askIsLong) { AgentSessionList(sessions: source.sessions, asks: asks) }
            } else if !showsAsk {
                IslandEmptyState(title: "No agents today", detail: "Start Claude Code or Codex and it appears here.",
                                 symbol: "sparkle")
            }
        }
        .animation(IslandTheme.shift, value: showsAsk)
    }
}

// MARK: - Today's tokens

private struct AgentsSummary: View {
    private var source: AgentsSource { .shared }

    var body: some View {
        HStack(alignment: .top, spacing: IslandTheme.spaceL) {
            AgentsTotal(read: source.inputToday, wrote: source.outputToday, reused: source.cachedToday,
                        isPartial: source.isPartial, tint: tint)
                .frame(maxWidth: 200, alignment: .leading)
                .layoutPriority(1)
            Spacer(minLength: 0)
            // Only the current hour depends on the clock.
            TimelineView(.everyMinute) { context in
                AgentsHourChart(hourly: source.hourly, hour: Calendar.current.component(.hour, from: context.date),
                                tint: tint)
            }
            .frame(minWidth: 100, maxWidth: 200)
        }
        .frame(maxHeight: 62, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The colour of the agent that used the most today.
    private var tint: Color {
        var claude = 0, codex = 0
        for session in source.sessions {
            let tokens = session.inputTokens + session.outputTokens
            if session.tool == .claude { claude += tokens } else { codex += tokens }
        }
        return codex > claude ? AgentSession.Tool.codex.color : AgentSession.Tool.claude.color
    }
}

/// The day's total, and how much of it was read and written.
private struct AgentsTotal: View {
    let read: Int
    let wrote: Int
    let reused: Int
    /// A very large log was only partly read, so the numbers are a minimum.
    let isPartial: Bool
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.spaceXS) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(AgentsSource.short(read + wrote))
                    .font(IslandTheme.font(.display).monospacedDigit())
                    .foregroundStyle(IslandTheme.ink)
                    .contentTransition(IslandTheme.reduceMotion ? .opacity : .numericText())
                Text(isPartial ? "tokens today, at least" : "tokens today")
                    .font(IslandTheme.font(.detail))
                    .foregroundStyle(IslandTheme.inkSoft)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .animation(IslandTheme.shift, value: read + wrote)
            AgentsSplitBar(read: read, wrote: wrote, tint: tint)
            Text("Read \(AgentsSource.short(read))   Wrote \(AgentsSource.short(wrote))")
                .font(IslandTheme.font(.caption).monospacedDigit())
                .foregroundStyle(IslandTheme.inkSoft)
            if reused > 0 {
                Text("\(AgentsSource.short(reused)) more reused from memory")
                    .font(IslandTheme.font(.caption).monospacedDigit())
                    .foregroundStyle(IslandTheme.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("Earlier conversation the agent read again. It counts far less than new tokens.")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Read, then wrote, as two parts of one bar. The numbers are written right below it.
private struct AgentsSplitBar: View {
    let read: Int
    let wrote: Int
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let room = max(0, proxy.size.width - 2)
            // Neither part gets too short to see.
            let readWidth = min(max(6, room * share), max(6, room - 6))
            HStack(spacing: 2) {
                Capsule().fill(tint.opacity(0.45)).frame(width: readWidth)
                Capsule().fill(tint)
            }
        }
        .frame(maxWidth: 180)
        .frame(height: 5)
        .accessibilityHidden(true)
    }

    private var share: CGFloat {
        CGFloat(read) / CGFloat(max(1, read + wrote))
    }
}

// MARK: - Today by hour

private struct AgentsHourChart: View {
    let hourly: [Int]
    /// The hour it is now.
    let hour: Int
    let tint: Color
    @State private var pointed: Int?

    private static let height: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.spaceXS) {
            bars
            ZStack(alignment: .leading) {
                hours.opacity(pointed == nil ? 1 : 0)
                if let pointed {
                    Text("\(Self.name(pointed)), \(AgentsSource.short(value(pointed)))")
                        .foregroundStyle(IslandTheme.ink)
                }
            }
            .font(IslandTheme.font(.caption).monospacedDigit())
            .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
    }

    private var bars: some View {
        GeometryReader { proxy in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<24, id: \.self) { index in
                    Capsule()
                        .fill(color(index))
                        .frame(maxWidth: .infinity)
                        .frame(height: barHeight(index))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let index = Int(point.x / max(1, proxy.size.width) * 24)
                    pointed = min(23, max(0, index))
                case .ended:
                    pointed = nil
                }
            }
        }
        .frame(height: Self.height)
        .animation(IslandTheme.shift, value: hourly)
    }

    /// Each label starts under its own column.
    private var hours: some View {
        HStack(spacing: 0) {
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                Text("\(hour)")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(IslandTheme.inkFaint)
    }

    private func value(_ index: Int) -> Int {
        hourly.indices.contains(index) ? hourly[index] : 0
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let tallest = max(1, hourly.max() ?? 0)
        guard value(index) > 0 else { return 2 }
        return max(4, Self.height * CGFloat(value(index)) / CGFloat(tallest))
    }

    private func color(_ index: Int) -> Color {
        if value(index) == 0 { return IslandTheme.track }
        return index == hour || index == pointed ? tint : tint.opacity(0.55)
    }

    private static func name(_ hour: Int) -> String { "\(hour):00" }

    private var summary: String {
        guard let most = hourly.max(), most > 0, let busiest = hourly.firstIndex(of: most) else {
            return "Tokens by hour, none yet"
        }
        return "Tokens by hour, busiest at \(Self.name(busiest)) with \(AgentsSource.short(most))"
    }
}

// MARK: - Sessions

private struct AgentSessionList: View {
    let sessions: [AgentSession]
    let asks: [AskRequest]

    /// Four rows, or two under a question. More than that scrolls.
    private var maxHeight: CGFloat {
        let rows: CGFloat = asks.isEmpty ? 4 : 2
        return rows * IslandTheme.rowHeight + (rows - 1) * IslandTheme.rowSpacing
    }

    var body: some View {
        FittedScroll(maxHeight: maxHeight) {
            VStack(spacing: IslandTheme.rowSpacing) {
                ForEach(sorted) { session in
                    AgentSessionRow(session: session, isWaiting: isWaiting(session))
                }
            }
        }
    }

    /// Working first, then the newest.
    private var sorted: [AgentSession] {
        sessions.sorted { a, b in
            if a.isWorking != b.isWorking { return a.isWorking }
            return a.lastActivity > b.lastActivity
        }
    }

    /// A question only names its agent and project folder, so that's what they're matched by.
    private func isWaiting(_ session: AgentSession) -> Bool {
        asks.contains { $0.project == session.project && $0.agent == session.tool.title }
    }
}

private struct AgentSessionRow: View {
    let session: AgentSession
    let isWaiting: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            IslandRowIcon(symbol: session.tool.symbol, tint: session.tool.color)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.project)
                    .font(IslandTheme.font(.body))
                    .foregroundStyle(IslandTheme.ink)
                Text(stateLine)
                    .font(IslandTheme.font(.detail))
                    .foregroundStyle(stateColor)
            }
            .lineLimit(1)
            Spacer(minLength: IslandTheme.spaceS)
            // The button takes the number's place, so the number can sit at the edge.
            ZStack(alignment: .trailing) {
                Text(tokens)
                    .font(IslandTheme.font(.detail).monospacedDigit())
                    .foregroundStyle(IslandTheme.inkSoft)
                    .padding(.trailing, 6)
                    .opacity(hovering && session.cwd != nil ? 0 : 1)
                folderButton
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(minHeight: IslandTheme.rowHeight)
        .islandCard(hovering ? IslandTheme.surfaceHover : IslandTheme.surface)
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(session.project), \(session.tool.title), \(stateLine), \(tokens) tokens")
        .accessibilityActions {
            if session.cwd != nil {
                Button("Open the project folder") { AgentsSource.shared.open(session) }
            }
        }
    }

    private var folderButton: some View {
        let isShown = hovering && session.cwd != nil
        return IslandIconButton(symbol: "folder", size: 12, help: "Open the project folder") {
            AgentsSource.shared.open(session)
        }
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
    }

    private var tokens: String { AgentsSource.short(session.inputTokens + session.outputTokens) }

    private var stateLine: String {
        if isWaiting { return "Waiting for you" }
        guard session.isWorking, session.replies > 0 else { return session.stateText }
        return "\(session.stateText), \(session.replies) \(session.replies == 1 ? "reply" : "replies")"
    }

    private var stateColor: Color {
        if isWaiting { return IslandTheme.attention }
        return session.isWorking ? IslandTheme.live : IslandTheme.inkSoft
    }
}
