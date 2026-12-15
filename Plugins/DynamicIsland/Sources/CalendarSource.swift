import AppKit
import EventKit
import Observation
import SwiftUI

struct UpcomingEvent: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let color: Color
    let joinURL: URL?

    var timeText: String {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return "\(f.string(from: start)) – \(f.string(from: end))"
    }
}

/// A heads-up before the next meeting, with a Join button when the event has a video link.
/// Wakes only for calendar changes and once per upcoming meeting.
@Observable
@MainActor
final class CalendarSource: IslandSource {
    static let shared = CalendarSource()

    let name = "Calendar"
    private(set) var status: SourceStatus = .off
    private(set) var upcoming: [UpcomingEvent] = []

    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var alertTask: Task<Void, Never>?

    private init() {}

    func start() {
        guard status != .running, observer == nil else { return }
        // Asking for calendar access without this Info.plist key would end the app.
        guard Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil else {
            status = .unavailable("Needs a newer Pocketknife (calendar access)")
            return
        }
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            begin()
        case .notDetermined:
            status = .needsPermission("Calendars")
            Task { @MainActor in
                let granted = (try? await store.requestFullAccessToEvents()) ?? false
                guard IslandSettings.shared.isOn(.calendar) else { return }
                if granted { begin() } else { status = .needsPermission("Calendars") }
            }
        default:
            status = .needsPermission("Calendars")
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        alertTask?.cancel()
        upcoming = []
        status = .off
        IslandCenter.shared.end(kind: .calendar)
    }

    private func begin() {
        guard observer == nil else { return }
        status = .running
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            MainActor.assumeIsolated { CalendarSource.shared.reload() }
        }
        reload()
    }

    func reload() {
        guard status == .running else { return }
        let options = IslandSettings.shared.config.calendar
        let now = Date()
        let calendars = store.calendars(for: .event).filter { !options.excludedCalendars.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { upcoming = []; return }
        let endOfDay = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: now) ?? now.addingTimeInterval(86_400)
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-3600), end: endOfDay, calendars: calendars)
        upcoming = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now && $0.status != .canceled }
            .map { event in
                UpcomingEvent(id: event.eventIdentifier ?? UUID().uuidString,
                              title: event.title ?? "Event",
                              start: event.startDate, end: event.endDate,
                              color: Color(cgColor: event.calendar.cgColor),
                              joinURL: Self.joinURL(event))
            }
            .filter { !options.onlyWithLinks || $0.joinURL != nil }
            .sorted { $0.start < $1.start }
        scheduleNext()
    }

    private func scheduleNext() {
        alertTask?.cancel()
        let now = Date()
        let lead = IslandSettings.shared.config.calendar.leadMinutes * 60
        // The meeting that's soonest and hasn't been running for more than 5 minutes.
        guard let next = upcoming.first(where: { $0.start.addingTimeInterval(300) > now }) else {
            IslandCenter.shared.end(kind: .calendar)
            return
        }
        let alertAt = next.start.addingTimeInterval(-lead)
        let endAt = next.start.addingTimeInterval(300)
        alertTask = Task { @MainActor in
            if alertAt > Date() {
                IslandCenter.shared.end(kind: .calendar)
                try? await Task.sleep(for: .seconds(alertAt.timeIntervalSinceNow))
                guard !Task.isCancelled else { return }
            }
            CalendarSource.shared.show(next)
            try? await Task.sleep(for: .seconds(max(0, next.start.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            CalendarSource.shared.show(next) // now "Now"
            try? await Task.sleep(for: .seconds(max(0, endAt.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            IslandCenter.shared.end(kind: .calendar)
            CalendarSource.shared.reload()
        }
    }

    private func show(_ event: UpcomingEvent) {
        let started = event.start <= Date()
        var actions: [IslandAction] = []
        if let link = event.joinURL {
            actions.append(IslandAction(id: "join", title: "Join", symbol: "video.fill", isProminent: true) {
                NSWorkspace.shared.open(link)
                IslandCenter.shared.end(kind: .calendar)
            })
        }
        IslandCenter.shared.show(IslandActivity(
            kind: .calendar, leading: .symbol(event.joinURL != nil ? "video.fill" : "calendar", .red),
            trailing: started ? .text("Now", .green) : .countdown(event.start, .white),
            title: event.title, subtitle: event.timeText,
            isTransient: false, isCritical: started, actions: actions))
    }

    /// The user's event calendars, for the settings list. Empty until access is granted.
    struct CalendarInfo: Identifiable {
        let id: String
        let title: String
        let color: Color
    }

    func calendars() -> [CalendarInfo] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        return store.calendars(for: .event)
            .sorted { $0.title < $1.title }
            .map { CalendarInfo(id: $0.calendarIdentifier, title: $0.title, color: Color(cgColor: $0.cgColor)) }
    }

    private static let linkPattern = try? NSRegularExpression(
        pattern: #"https?://[^\s<>"]*(zoom\.us|meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|webex\.com|whereby\.com|meet\.jit\.si|facetime\.apple\.com)[^\s<>"]*"#,
        options: [.caseInsensitive])

    static func joinURL(_ event: EKEvent) -> URL? {
        let texts = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }
        for text in texts {
            let range = NSRange(text.startIndex..., in: text)
            if let match = linkPattern?.firstMatch(in: text, range: range), let r = Range(match.range, in: text) {
                return URL(string: String(text[r]))
            }
        }
        return nil
    }
}
