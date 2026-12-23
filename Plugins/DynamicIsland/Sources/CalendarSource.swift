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
    var isAllDay = false
    var location: String?

    var timeText: String {
        if isAllDay { return "All day" }
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return "\(f.string(from: start)) – \(f.string(from: end))"
    }
}

/// One day of the agenda: all-day events first, then by start time.
struct AgendaDay: Identifiable, Equatable {
    /// Midnight at the start of the day.
    let date: Date
    let events: [UpcomingEvent]
    var id: Date { date }
}

/// A heads-up before the next meeting, with a Join button when the event has a video link, and the
/// agenda for today and the days ahead. Wakes only for calendar changes, a new day, a changed clock
/// or time zone, and around the next meeting.
@Observable
@MainActor
final class CalendarSource: IslandSource {
    static let shared = CalendarSource()

    let name = "Calendar"
    private(set) var status: SourceStatus = .off
    /// Timed events left today, soonest first. The alert comes from these.
    private(set) var upcoming: [UpcomingEvent] = []
    /// Today and `daysAhead` more days; days without events are left out. Everything on today's date is
    /// here, also what's already over, so a view can decide as time passes.
    private(set) var agenda: [AgendaDay] = []

    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var alertTask: Task<Void, Never>?
    /// The settings the last reload used.
    @ObservationIgnored private var loaded: CalendarOptions?
    /// Joined or dismissed: nothing more is said about these.
    @ObservationIgnored private var silenced: Set<String> = []
    @ObservationIgnored private var shownID: String?

    private init() {}

    func start() {
        if status == .running {
            // Called again after any settings change: apply a new heads-up time or calendar choice.
            if loaded != IslandSettings.shared.config.calendar { reload() }
            return
        }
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
        noticeDismissal()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        alertTask?.cancel()
        alertTask = nil
        upcoming = []
        agenda = []
        loaded = nil
        shownID = nil
        // A joined or dismissed meeting stays quiet after sleep too.
        if isReallyOff(.calendar) { silenced = [] }
        status = .off
        IslandCenter.shared.end(kind: .calendar)
    }

    private func begin() {
        guard observers.isEmpty else { return }
        status = .running
        // The system says when the date, the clock or the time zone changes, so nothing waits for midnight.
        let names: [(Notification.Name, Any?)] = [
            (.EKEventStoreChanged, store), (.NSCalendarDayChanged, nil),
            (.NSSystemTimeZoneDidChange, nil), (.NSSystemClockDidChange, nil),
        ]
        for (name, object) in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { _ in
                MainActor.assumeIsolated { CalendarSource.shared.reload() }
            })
        }
        reload()
    }

    func reload() {
        guard status == .running else { return }
        let options = IslandSettings.shared.config.calendar
        loaded = options
        let now = Date()
        let calendar = Calendar.current
        let calendars = store.calendars(for: .event).filter { !options.excludedCalendars.contains($0.calendarIdentifier) }
        let today = calendar.startOfDay(for: now)
        let dayCount = 1 + max(0, min(30, Int(options.daysAhead)))
        // Midnights by the calendar, not every 24 hours: a day can have 23 or 25.
        let days = (0...dayCount).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
            .map { calendar.startOfDay(for: $0) }

        // A meeting just after midnight needs its heads-up today.
        let lead = max(0, options.leadMinutes) * 60
        var events: [UpcomingEvent] = []
        if !calendars.isEmpty, let end = days.last?.addingTimeInterval(lead) {
            let predicate = store.predicateForEvents(withStart: today, end: end, calendars: calendars)
            events = store.events(matching: predicate).filter { $0.status != .canceled }.map { Self.entry($0) }
        }
        var newAgenda: [AgendaDay] = []
        for (day, next) in zip(days, days.dropFirst()) {
            let found = events
                .filter { $0.start < next && ($0.end > day || $0.start >= day) }
                .sorted { a, b in
                    if a.isAllDay != b.isAllDay { return a.isAllDay }
                    return a.start != b.start ? a.start < b.start : a.title < b.title
                }
            if !found.isEmpty { newAgenda.append(AgendaDay(date: day, events: found)) }
        }
        if agenda != newAgenda { agenda = newAgenda }

        let tomorrow = days.count > 1 ? days[1] : now.addingTimeInterval(86_400)
        let left = events
            .filter { !$0.isAllDay && $0.end > now && $0.start < tomorrow.addingTimeInterval(lead) && (!options.onlyWithLinks || $0.joinURL != nil) }
            .sorted { $0.start < $1.start }
        if upcoming != left { upcoming = left }
        scheduleNext()
    }

    private static func entry(_ event: EKEvent) -> UpcomingEvent {
        let start: Date = event.startDate
        let place = event.location?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Repeats of one event share an identifier, so the start is part of the id.
        let id = "\(event.eventIdentifier ?? event.calendarItemIdentifier)#\(Int(start.timeIntervalSince1970))"
        return UpcomingEvent(id: id, title: event.title ?? "Event", start: start, end: event.endDate,
                             color: Color(cgColor: event.calendar.cgColor), joinURL: joinURL(event),
                             isAllDay: event.isAllDay, location: place.isEmpty ? nil : place)
    }

    private func scheduleNext() {
        alertTask?.cancel()
        noticeDismissal()
        let now = Date()
        let lead = IslandSettings.shared.config.calendar.leadMinutes * 60
        // The meeting that's soonest and hasn't been running for more than 5 minutes.
        guard let next = upcoming.first(where: { $0.start.addingTimeInterval(300) > now && !silenced.contains($0.id) }) else {
            endAlert()
            return
        }
        let alertAt = next.start.addingTimeInterval(-lead)
        let endAt = next.start.addingTimeInterval(300)
        alertTask = Task { @MainActor in
            let source = CalendarSource.shared
            if alertAt > Date() {
                source.endAlert()
                try? await Task.sleep(for: .seconds(alertAt.timeIntervalSinceNow))
                guard !Task.isCancelled else { return }
            }
            source.show(next)
            if next.start > Date() {
                try? await Task.sleep(for: .seconds(max(0, next.start.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                source.noticeDismissal()
                guard !source.silenced.contains(next.id) else {
                    source.scheduleNext()
                    return
                }
                source.show(next) // now "Now"
            }
            try? await Task.sleep(for: .seconds(max(0, endAt.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            source.silenced.insert(next.id)
            source.endAlert()
            source.reload()
        }
    }

    /// An alert that was shown and is gone now was dismissed: don't bring it back.
    private func noticeDismissal() {
        guard let shownID, IslandCenter.shared.activities[ActivityKind.calendar.rawValue] == nil else { return }
        silenced.insert(shownID)
        self.shownID = nil
    }

    private func endAlert() {
        shownID = nil
        IslandCenter.shared.end(kind: .calendar)
    }

    private func show(_ event: UpcomingEvent) {
        let started = event.start <= Date()
        var actions: [IslandAction] = []
        if let link = event.joinURL {
            actions.append(IslandAction(id: "join", title: "Join", symbol: "video.fill", isProminent: true) {
                NSWorkspace.shared.open(link)
                CalendarSource.shared.silence(event)
            })
        }
        IslandCenter.shared.show(IslandActivity(
            kind: .calendar, leading: .symbol(event.joinURL != nil ? "video.fill" : "calendar", .red),
            trailing: started ? .text("Now", .green) : .countdown(event.start, .white),
            title: event.title, subtitle: event.timeText,
            isTransient: false, isCritical: started, actions: actions))
        shownID = event.id
    }

    /// Joined: no more about this one. Another meeting at the same time still gets its turn.
    func silence(_ event: UpcomingEvent) {
        silenced.insert(event.id)
        endAlert()
        scheduleNext()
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
