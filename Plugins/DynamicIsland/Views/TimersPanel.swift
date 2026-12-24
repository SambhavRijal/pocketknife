import SwiftUI

/// Running timers, and quick ways to start one.
struct TimersPanel: View {
    private var source: TimerSource { .shared }
    private var options: TimerOptions { IslandSettings.shared.config.timer }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.sectionSpacing) {
            if !source.timers.isEmpty {
                // Two timers and the top of the third, whatever the text size.
                FittedScroll(maxHeight: 210 + 90 * (IslandTheme.textScale - 1)) {
                    VStack(spacing: IslandTheme.rowSpacing) {
                        ForEach(source.timers) { TimerCard(timer: $0).transition(IslandTheme.itemTransition) }
                    }
                }
            }

            // The two modes get real tiles, so their names have room and never wrap.
            let tiles = IslandTheme.isNarrow ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
            tiles {
                TimerModeTile(title: "Pomodoro", detail: "\(Int(options.pomodoroWork)) min focus",
                              symbol: "leaf.fill", tint: .red) { source.startPomodoro() }
                TimerModeTile(title: "Stopwatch", detail: "Count up",
                              symbol: "stopwatch.fill", tint: .orange) { source.startStopwatch() }
            }

            // As many lines as they need, so none is cut off at the edge.
            IslandWrap(spacing: 8) {
                ForEach(options.presets, id: \.self) { minutes in
                    IslandChip(title: "\(minutes) min", padding: 9.5) {
                        source.startCountdown(minutes: Double(minutes))
                    }
                }
            }
        }
        .animation(IslandTheme.shift, value: source.timers.map(\.id))
    }
}

/// One running timer: big numbers, its progress, and round controls.
struct TimerCard: View {
    let timer: IslandTimer
    private var source: TimerSource { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: IslandTheme.isNarrow ? 9 : 14) {
                Image(systemName: timer.symbol)
                    .font(IslandTheme.icon(13))
                    .foregroundStyle(timer.color)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(timer.color.opacity(0.18)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(timer.isPaused ? "\(timer.label) · Paused" : timer.label)
                        .font(IslandTheme.font(.detail))
                        .foregroundStyle(IslandTheme.inkSoft)
                        .lineLimit(1)
                    timerText
                        .font(IslandTheme.font(.display).monospacedDigit())
                        .foregroundStyle(timer.isPaused ? IslandTheme.inkSoft : IslandTheme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                if timer.mode != .stopwatch {
                    roundButton(timer.isPaused ? "play.fill" : "pause.fill", tint: timer.color,
                                help: timer.isPaused ? "Resume" : "Pause") {
                        timer.isPaused ? source.resume(timer.id) : source.pause(timer.id)
                    }
                }
                roundButton("xmark", tint: .white, help: "Stop") { source.cancel(timer.id) }
            }
            if timer.mode != .stopwatch, timer.duration > 0 {
                progress
            }
        }
        .padding(14)
        .islandCard()
        .animation(IslandTheme.swap, value: timer.isPaused)
    }

    @ViewBuilder
    private var timerText: some View {
        switch timer.mode {
        case .stopwatch:
            if let start = timer.startDate { Text(start, style: .timer) }
        default:
            if let end = timer.endDate, !timer.isPaused {
                Text(timerInterval: Date()...max(end, Date()), countsDown: true)
            } else {
                Text(formatClock(timer.pausedRemaining ?? timer.duration))
            }
        }
    }

    /// Redraws once a second, and only while the island is open.
    private var progress: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = timer.endDate.map { max(0, $0.timeIntervalSince(context.date)) }
                ?? timer.pausedRemaining ?? timer.duration
            let done = timer.duration > 0 ? min(1, max(0, 1 - remaining / timer.duration)) : 0
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(IslandTheme.track)
                    Capsule().fill(timer.color).frame(width: max(4, proxy.size.width * done))
                }
            }
            .frame(height: 4)
            .animation(IslandTheme.tick, value: done)
        }
    }

    private func roundButton(_ symbol: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(IslandTheme.icon(11))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 30, height: 30)
                .background(Circle().fill(tint.opacity(0.18)))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A big button that starts Pomodoro or the stopwatch.
struct TimerModeTile: View {
    let title: String
    let detail: String
    let symbol: String
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(IslandTheme.icon(12))
                    .foregroundStyle(tint)
                    .frame(width: IslandTheme.rowIcon, height: IslandTheme.rowIcon)
                    .background(Circle().fill(tint.opacity(0.18)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(IslandTheme.font(.label))
                        .lineLimit(1)
                    Text(detail)
                        .font(IslandTheme.font(.caption))
                        .foregroundStyle(IslandTheme.inkSoft)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .islandCard(hovering ? IslandTheme.surfaceHover : IslandTheme.surface)
            .contentShape(RoundedRectangle(cornerRadius: IslandTheme.cardRadius, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
    }
}
