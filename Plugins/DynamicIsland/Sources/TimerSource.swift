import AppKit
import Observation
import SwiftUI

struct IslandTimer: Identifiable, Equatable {
    enum Mode: Equatable { case countdown, stopwatch, pomodoroWork, pomodoroBreak }

    let id = UUID()
    var mode: Mode
    var label: String
    var duration: Double
    var startDate: Date?
    var endDate: Date?
    var pausedRemaining: Double?

    var isPaused: Bool { pausedRemaining != nil }

    var symbol: String {
        switch mode {
        case .countdown: "timer"
        case .stopwatch: "stopwatch"
        case .pomodoroWork: "leaf.fill"
        case .pomodoroBreak: "cup.and.saucer.fill"
        }
    }

    var color: Color {
        switch mode {
        case .countdown, .stopwatch: .orange
        case .pomodoroWork: .red
        case .pomodoroBreak: .green
        }
    }
}

/// Countdowns, a stopwatch and Pomodoro. Each running timer sleeps until it ends; the numbers
/// in the island are system-updated text, so nothing ticks in the app while they run.
@Observable
@MainActor
final class TimerSource: IslandSource {
    static let shared = TimerSource()

    let name = "Timers"
    private(set) var status: SourceStatus = .off
    private(set) var timers: [IslandTimer] = []

    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    private init() {}

    func start() {
        guard status != .running else { return }
        status = .running
        // Timers kept over sleep pick up where the clock is now; one that ended meanwhile says so once.
        for timer in timers { schedule(timer) }
        publish()
    }

    /// Keeps the timers unless the feature is really off, so sleep doesn't lose them.
    func stop() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
        if isReallyOff(.timer) { timers = [] }
        status = .off
        IslandCenter.shared.end(kind: .timer)
    }

    // MARK: - Starting

    func startCountdown(minutes: Double, label: String? = nil) {
        ensureOn()
        let seconds = minutes * 60
        add(IslandTimer(mode: .countdown, label: label ?? "\(Self.minutesText(minutes)) timer",
                        duration: seconds, startDate: Date(), endDate: Date().addingTimeInterval(seconds)))
    }

    func startStopwatch() {
        ensureOn()
        add(IslandTimer(mode: .stopwatch, label: "Stopwatch", duration: 0, startDate: Date()))
    }

    func startPomodoro() {
        ensureOn()
        timers.filter { $0.mode == .pomodoroWork || $0.mode == .pomodoroBreak }.forEach { cancel($0.id) }
        let minutes = IslandSettings.shared.config.timer.pomodoroWork
        add(IslandTimer(mode: .pomodoroWork, label: "Focus", duration: minutes * 60, startDate: Date(),
                        endDate: Date().addingTimeInterval(minutes * 60)))
    }

    /// The shortcut: starts the first preset, or stops the newest timer if one is running.
    func toggleQuickTimer() {
        if let last = timers.last {
            cancel(last.id)
        } else {
            startCountdown(minutes: Double(IslandSettings.shared.config.timer.presets.first ?? 5))
        }
    }

    private func ensureOn() {
        if !IslandSettings.shared.isOn(.timer) {
            var config = IslandSettings.shared.config
            config[.timer].isOn = true
            IslandSettings.shared.config = config
        }
        start()
    }

    private func add(_ timer: IslandTimer) {
        timers.append(timer)
        schedule(timer)
        publish()
    }

    // MARK: - Controls

    func pause(_ id: UUID) {
        guard let index = timers.firstIndex(where: { $0.id == id }), let end = timers[index].endDate else { return }
        timers[index].pausedRemaining = max(0, end.timeIntervalSinceNow)
        timers[index].endDate = nil
        tasks[id]?.cancel()
        publish()
    }

    func resume(_ id: UUID) {
        guard let index = timers.firstIndex(where: { $0.id == id }), let remaining = timers[index].pausedRemaining else { return }
        timers[index].endDate = Date().addingTimeInterval(remaining)
        timers[index].pausedRemaining = nil
        schedule(timers[index])
        publish()
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        timers.removeAll { $0.id == id }
        publish()
    }

    private func schedule(_ timer: IslandTimer) {
        tasks[timer.id]?.cancel()
        guard let end = timer.endDate else { return }
        let id = timer.id
        tasks[id] = Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            TimerSource.shared.finish(id)
        }
    }

    private func finish(_ id: UUID) {
        guard let timer = timers.first(where: { $0.id == id }) else { return }
        tasks[id] = nil
        timers.removeAll { $0.id == id }
        let options = IslandSettings.shared.config.timer
        if options.endSound { NSSound(named: "Glass")?.play() }

        let message: String
        switch timer.mode {
        case .pomodoroWork:
            message = "Focus done. Take a break."
            let minutes = options.pomodoroBreak
            timers.append(IslandTimer(mode: .pomodoroBreak, label: "Break", duration: minutes * 60, startDate: Date(),
                                      endDate: Date().addingTimeInterval(minutes * 60)))
            schedule(timers[timers.count - 1])
        case .pomodoroBreak:
            message = "Break's over."
        default:
            message = "\(timer.label) is done."
        }
        IslandCenter.shared.show(IslandActivity(
            id: "timer.done", kind: .timer, leading: .symbol("bell.fill", .orange),
            trailing: .text("Done", .orange), title: "Time's up", subtitle: message,
            isTransient: true, isCritical: true,
            actions: timer.mode == .pomodoroBreak
                ? [IslandAction(id: "again", title: "Focus again", symbol: "leaf.fill", isProminent: true) {
                    TimerSource.shared.startPomodoro() }]
                : []), seconds: 6)
        publish()
    }

    // MARK: - Publishing

    private func publish() {
        // The island shows the timer ending soonest; the open island lists all of them.
        let running = timers.filter { !$0.isPaused && $0.mode != .stopwatch }.sorted { ($0.endDate ?? .distantFuture) < ($1.endDate ?? .distantFuture) }
        if let next = running.first, let end = next.endDate {
            IslandCenter.shared.show(IslandActivity(
                kind: .timer, leading: .symbol(next.symbol, next.color), trailing: .countdown(end, next.color),
                title: next.label, subtitle: timers.count > 1 ? "\(timers.count) timers" : nil,
                actions: [IslandAction(id: "pause", title: "Pause", symbol: "pause.fill") { TimerSource.shared.pause(next.id) }]))
        } else if let stopwatch = timers.first(where: { $0.mode == .stopwatch }), let start = stopwatch.startDate {
            IslandCenter.shared.show(IslandActivity(
                kind: .timer, leading: .symbol("stopwatch", .orange), trailing: .stopwatch(start, .orange),
                title: "Stopwatch"))
        } else if let paused = timers.first(where: \.isPaused) {
            IslandCenter.shared.show(IslandActivity(
                kind: .timer, leading: .symbol(paused.symbol, paused.color),
                trailing: .text(formatClock(paused.pausedRemaining ?? 0), .secondary),
                title: "\(paused.label) (paused)",
                actions: [IslandAction(id: "resume", title: "Resume", symbol: "play.fill") { TimerSource.shared.resume(paused.id) }]))
        } else {
            IslandCenter.shared.end(id: ActivityKind.timer.rawValue)
        }
    }

    private static func minutesText(_ minutes: Double) -> String {
        minutes < 1 ? "\(Int(minutes * 60))-sec" : minutes.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(minutes))-min" : String(format: "%.1f-min", minutes)
    }
}
