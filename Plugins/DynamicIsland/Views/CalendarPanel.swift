import AppKit
import EventKit
import SwiftUI

/// The date and how long you're free on the left, the days ahead on the right. Clicking the date
/// shows the month instead.
struct CalendarPanel: View {
    private var source: CalendarSource { .shared }
    @State private var showsMonth = false

    /// The tab also stays when access is missing, so it can say so and offer the button.
    static var canShow: Bool { CalendarSource.shared.status != .off }

    var body: some View {
        switch source.status {
        case .running:
            // Once a minute, and only while the tab is open: "Now", Join and the free line follow the clock.
            TimelineView(.everyMinute) { context in
                columns(now: context.date)
            }
        case .needsPermission:
            CalendarAccessView()
        case .unavailable(let why):
            IslandEmptyState(title: "Calendar isn't available", detail: why, symbol: "calendar")
        case .off:
            IslandEmptyState(title: "Calendar is off", detail: "Switch it on in Settings.", symbol: "calendar")
        }
    }

    private func columns(now: Date) -> some View {
        let columns = IslandTheme.isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: IslandTheme.spaceM))
            : AnyLayout(HStackLayout(alignment: .top, spacing: IslandTheme.spaceL))
        return columns {
            CalendarDateColumn(now: now, events: todayEvents(now), showsMonth: $showsMonth)
                .frame(width: IslandTheme.isNarrow ? nil : 100, alignment: .leading)
            Group {
                if showsMonth {
                    MonthGrid(today: now)
                        .transition(IslandTheme.swapTransition)
                } else {
                    CalendarAgenda(days: source.agenda, now: now)
                        .transition(IslandTheme.swapTransition)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func todayEvents(_ now: Date) -> [UpcomingEvent] {
        source.agenda.first { Calendar.current.isDate($0.date, inSameDayAs: now) }?.events ?? []
    }
}

private func shortTime(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
}

@MainActor
private func openCalendarApp() {
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
    NSWorkspace.shared.open(app)
    IslandCenter.shared.collapse()
}

// MARK: - No access yet

private struct CalendarAccessView: View {
    var body: some View {
        IslandEmptyState(title: "Calendar access is off",
                         detail: "Allow it to see your day and join meetings from here.",
                         symbol: "calendar",
                         action: IslandEmptyState.Action(title: "Allow Calendar") { allow() })
            // Access may have been given in System Settings since the last look.
            .onAppear {
                if EKEventStore.authorizationStatus(for: .event) == .fullAccess { CalendarSource.shared.start() }
            }
    }

    /// macOS asks only once. After that, System Settings is the only place to change the answer.
    private func allow() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined, .fullAccess:
            CalendarSource.shared.start()
        default:
            let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
            if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
            IslandCenter.shared.collapse()
        }
    }
}

// MARK: - The date

private struct CalendarDateColumn: View {
    let now: Date
    let events: [UpcomingEvent]
    @Binding var showsMonth: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.spaceS) {
            Button {
                withAnimation(IslandTheme.swap) { showsMonth.toggle() }
            } label: {
                date
            }
            .buttonStyle(IslandPressStyle())
            .onHover { hovering = $0 }
            .animation(IslandTheme.hover, value: hovering)
            .help(showsMonth ? "Show the days ahead" : "Show the month")
            .accessibilityLabel(now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
            .accessibilityHint(showsMonth ? "Shows the days ahead" : "Shows the month")

            let line = freeLine
            Text(line.text)
                .font(IslandTheme.font(.detail))
                .foregroundStyle(line.isFree ? IslandTheme.live : IslandTheme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var date: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(now.formatted(.dateTime.weekday(.wide)))
                .font(IslandTheme.font(.body))
            Text(now.formatted(.dateTime.day()))
                .font(IslandTheme.font(.display).monospacedDigit())
            Text(now.formatted(.dateTime.month(.wide)))
                .font(IslandTheme.font(.detail))
                .foregroundStyle(hovering ? IslandTheme.ink : IslandTheme.inkSoft)
        }
        .foregroundStyle(IslandTheme.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var freeLine: (text: String, isFree: Bool) {
        let left = events.filter { !$0.isAllDay && $0.end > now && $0.end > $0.start }.sorted { $0.start < $1.start }
        // Meetings that overlap or follow straight on count as one busy stretch.
        var busyUntil: Date?
        for event in left where event.start <= (busyUntil ?? now) {
            busyUntil = max(busyUntil ?? event.end, event.end)
        }
        if let busyUntil {
            guard Calendar.current.isDate(busyUntil, inSameDayAs: now) else { return ("Busy for the rest of today", false) }
            return ("Busy until \(shortTime(busyUntil))", false)
        }
        if let next = left.first { return ("Free until \(shortTime(next.start))", true) }
        return ("Free for the rest of today", true)
    }
}

// MARK: - The days ahead

private struct CalendarAgenda: View {
    let days: [AgendaDay]
    let now: Date

    var body: some View {
        let shown = visibleDays
        if shown.isEmpty {
            nothingPlanned
        } else {
            FittedScroll(maxHeight: 250) {
                VStack(alignment: .leading, spacing: IslandTheme.spaceM) {
                    if !shown.contains(where: { isToday($0.date) }) {
                        nothingToday
                    }
                    ForEach(shown) { day in
                        CalendarDaySection(day: day, title: title(day.date), now: now)
                    }
                }
            }
        }
    }

    private var nothingPlanned: some View {
        VStack(alignment: .leading, spacing: IslandTheme.spaceS) {
            IslandEmptyState(title: "Nothing planned", detail: clearText, symbol: "calendar")
            // Below the text, not beside it: this column is narrow.
            IslandChip(title: "Open Calendar") { openCalendarApp() }
        }
    }

    private var clearText: String {
        IslandSettings.shared.config.calendar.daysAhead < 2 ? "Today and tomorrow are clear." : "The next few days are clear."
    }

    private var nothingToday: some View {
        VStack(alignment: .leading, spacing: IslandTheme.rowSpacing) {
            CalendarDayHeading(title: "Today")
            Text("Nothing else today")
                .font(IslandTheme.font(.detail))
                .foregroundStyle(IslandTheme.inkSoft)
        }
    }

    /// Without what's already over today, and without days that leaves empty.
    private var visibleDays: [AgendaDay] {
        let today = Calendar.current.startOfDay(for: now)
        return days.compactMap { day in
            guard day.date >= today else { return nil }
            let left = day.events.filter { $0.isAllDay || $0.end > now }
            return left.isEmpty ? nil : AgendaDay(date: day.date, events: left)
        }
    }

    private func isToday(_ date: Date) -> Bool {
        Calendar.current.isDate(date, inSameDayAs: now)
    }

    private func title(_ date: Date) -> String {
        if isToday(date) { return "Today" }
        if let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now),
           Calendar.current.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

private struct CalendarDayHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(IslandTheme.font(.caption))
            .foregroundStyle(IslandTheme.inkFaint)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct CalendarDaySection: View {
    let day: AgendaDay
    let title: String
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.rowSpacing) {
            CalendarDayHeading(title: title)
            // The source puts all-day events first.
            ForEach(day.events) { event in
                if event.isAllDay {
                    CalendarAllDayRow(event: event)
                } else {
                    CalendarEventRow(event: event, day: day.date, now: now)
                }
            }
        }
    }
}

private struct CalendarAllDayRow: View {
    let event: UpcomingEvent

    var body: some View {
        Button { openCalendarApp() } label: {
            Text(event.title)
                .font(IslandTheme.font(.detail))
                .foregroundStyle(IslandTheme.ink)
                .lineLimit(1)
                .padding(.horizontal, IslandTheme.spaceM)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .background(Capsule().fill(event.color.opacity(0.22)))
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .help("Open Calendar")
        .accessibilityLabel("\(event.title), all day")
        .accessibilityHint("Opens Calendar")
    }
}

private struct CalendarEventRow: View {
    let event: UpcomingEvent
    /// Midnight at the start of the day this row is under.
    let day: Date
    let now: Date
    @State private var hovering = false

    /// An event that runs past midnight is also listed tomorrow, but it's only "now" under today.
    private var isNow: Bool { day <= now && event.start <= now && event.end > now }

    var body: some View {
        HStack(spacing: IslandTheme.spaceS) {
            Button { openCalendarApp() } label: { details }
                .buttonStyle(IslandPressStyle())
                .help("Open Calendar")
                .accessibilityLabel("\(event.title), \(timeText)")
                .accessibilityHint("Opens Calendar")
            if let link = event.joinURL {
                CalendarJoinButton(event: event, link: link, isNear: isNear)
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: IslandTheme.rowHeight)
        .islandCard(fill)
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
    }

    private var details: some View {
        HStack(spacing: 10) {
            Capsule().fill(IslandTheme.legible(event.color))
                .frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(IslandTheme.font(.body))
                    .foregroundStyle(IslandTheme.ink)
                Text(timeText)
                    .font(IslandTheme.font(.detail))
                    .foregroundStyle(IslandTheme.inkSoft)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }

    private var fill: Color {
        if isNow { return event.color.opacity(hovering ? 0.24 : 0.16) }
        return hovering ? IslandTheme.surfaceHover : IslandTheme.surface
    }

    /// From 10 minutes before the start until the end.
    private var isNear: Bool {
        guard day <= now || event.start >= day else { return false }
        return event.start.addingTimeInterval(-600) <= now && event.end > now
    }

    private var timeText: String {
        guard let place = event.location else { return hours }
        // Often the location is only the meeting's link, which Join already covers.
        return place.contains("://") ? hours : "\(hours), \(place)"
    }

    /// The part of the event that falls on this row's day.
    private var hours: String {
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        let endsLater = event.end > next
        if isNow { return endsLater ? "Now, into tomorrow" : "Now, until \(shortTime(event.end))" }
        if event.start < day { return endsLater ? "All day" : "Until \(shortTime(event.end))" }
        if endsLater { return "From \(shortTime(event.start))" }
        return "\(shortTime(event.start)) to \(shortTime(event.end))"
    }
}

/// The main button near the start, a quiet one before that.
private struct CalendarJoinButton: View {
    let event: UpcomingEvent
    let link: URL
    let isNear: Bool

    var body: some View {
        if isNear {
            IslandChip(title: "Join", symbol: "video.fill", prominent: true) { join() }
                .accessibilityLabel("Join \(event.title)")
        } else {
            IslandIconButton(symbol: "video.fill", size: 12, help: "Open the link for \(event.title)",
                             fill: IslandTheme.surfaceHover) { join() }
        }
    }

    private func join() {
        NSWorkspace.shared.open(link)
        // Joined, so no heads-up. Opening the link hours early still leaves it on.
        if isNear { CalendarSource.shared.silence(event) }
        IslandCenter.shared.collapse()
    }
}

// MARK: - The month

/// A month at a glance, with today marked.
struct MonthGrid: View {
    var today = Date()
    @State private var offset = 0

    private var calendar: Calendar { .current }

    /// The first day of the month on show.
    private var start: Date {
        let thisMonth = calendar.dateInterval(of: .month, for: today)?.start ?? today
        return calendar.date(byAdding: .month, value: offset, to: thisMonth) ?? thisMonth
    }

    var body: some View {
        VStack(spacing: IslandTheme.spaceXS) {
            header
            days
                .id(offset)
                .transition(IslandTheme.swapTransition)
        }
        .frame(maxWidth: 206)
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text(start.formatted(.dateTime.month(.wide).year()))
                .font(IslandTheme.font(.label))
                .foregroundStyle(IslandTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.leading, IslandTheme.spaceXS)
            Spacer(minLength: IslandTheme.spaceXS)
            IslandIconButton(symbol: "chevron.left", size: 11, help: "Previous month") { move(-1) }
            IslandIconButton(symbol: "chevron.right", size: 11, help: "Next month") { move(1) }
        }
    }

    private func move(_ months: Int) {
        withAnimation(IslandTheme.swap) { offset += months }
    }

    private var days: some View {
        let first = start
        let count = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let todayNumber = offset == 0 ? calendar.component(.day, from: today) : 0
        let columns = Array(repeating: GridItem(.flexible(minimum: 24), spacing: 2), count: 7)

        return LazyVGrid(columns: columns, spacing: 2) {
            ForEach(Array(weekdays.enumerated()), id: \.offset) { item in
                Text(item.element)
                    .font(IslandTheme.font(.caption))
                    .foregroundStyle(IslandTheme.inkFaint)
                    .accessibilityHidden(true)
            }
            // Negative numbers are the empty places before the 1st.
            ForEach((1 - lead)..<(count + 1), id: \.self) { number in
                MonthDayCell(number: number, isToday: number == todayNumber)
            }
        }
    }

    private var weekdays: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...]) + Array(symbols[..<first])
    }
}

private struct MonthDayCell: View {
    let number: Int
    let isToday: Bool

    var body: some View {
        if number < 1 {
            Color.clear
                .frame(width: 24, height: 21)
                .accessibilityHidden(true)
        } else {
            Text("\(number)")
                .font(IslandTheme.font(isToday ? .label : .detail).monospacedDigit())
                .foregroundStyle(isToday ? Color.black : IslandTheme.ink)
                .minimumScaleFactor(0.8)
                .frame(width: 24, height: 21)
                .background(Capsule().fill(isToday ? IslandTheme.ink : Color.clear))
                .accessibilityLabel(isToday ? "\(number), today" : "\(number)")
        }
    }
}
