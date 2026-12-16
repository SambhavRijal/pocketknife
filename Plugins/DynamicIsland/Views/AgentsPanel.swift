import SwiftUI

/// Your coding agents at a glance: who's working, where, and today's tokens.
struct AgentsPanel: View {
    private var source: AgentsSource { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                stat(AgentsSource.short(source.tokensToday), "tokens today")
                stat("\(source.repliesToday)", "replies")
                stat("\(source.working.count)", "working now", tint: source.working.isEmpty ? .white : .green)
                Spacer(minLength: 0)
                IslandIconButton(symbol: "arrow.clockwise", size: 11, help: "Refresh") { source.refresh() }
            }

            if source.sessions.isEmpty {
                Text("No Claude Code or Codex sessions today yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(source.sessions.prefix(8)) { session in
                            row(session)
                        }
                    }
                }
                .frame(maxHeight: 190)
            }
        }
    }

    private func stat(_ value: String, _ label: String, tint: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
        }
    }

    private func row(_ session: AgentSession) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let working = session.isWorking(at: context.date)
            HStack(spacing: 10) {
                Image(systemName: session.tool.symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(session.tool.color)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(session.tool.color.opacity(0.16)))
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(working ? Color.green : Color.white.opacity(0.3))
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
                            .symbolEffect(.pulse, isActive: working)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.project)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Text(working ? "\(session.tool.title) · working…"
                         : "\(session.tool.title) · \(session.lastActivity.formatted(.relative(presentation: .named)))")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(AgentsSource.short(session.tokens))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
                if session.cwd != nil {
                    IslandIconButton(symbol: "folder", size: 11, help: "Open the project folder") { AgentsSource.shared.open(session) }
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(working ? 0.09 : 0.05)))
        }
    }
}
