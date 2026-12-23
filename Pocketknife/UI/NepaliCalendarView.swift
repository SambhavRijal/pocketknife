import AppKit
import SwiftUI
import PocketknifeKit

/// A month of the Bikram Sambat calendar, like a wall patro: Nepali day numbers with the
/// A.D. day underneath, Saturdays in red, today highlighted. Click a day to see both dates.
struct NepaliCalendarView: View {
    private let appearance = Appearance.shared
    @State private var year: Int
    @State private var month: Int
    @State private var selectedDay: Int?
    @Environment(\.colorScheme) private var scheme

    private let today: NepaliDate?

    init() {
        let today = NepaliDate()
        self.today = today
        _year = State(initialValue: today?.year ?? 2083)
        _month = State(initialValue: today?.month ?? 1)
        _selectedDay = State(initialValue: today?.day)
    }

    private var nepali: Bool { appearance.nepaliDateScript == .nepali }

    private static let weekdaysNepali = ["आइत", "सोम", "मंगल", "बुध", "बिही", "शुक्र", "शनि"]
    private static let weekdaysEnglish = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    var body: some View {
        VStack(spacing: 10) {
            header
            grid
            if let note = NepaliHolidays.sourceNote(year: year, nepali: nepali) {
                Text(note)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
            nextHolidayLine
        }
        .padding(14)
        .frame(width: 290)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(monthTitle)
                    .font(.system(size: 15, weight: .semibold))
                Text(gregorianSpan)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !isShowingToday {
                Button("Today") { goToToday() }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.borderless)
            }
            navButton("chevron.left", help: "Previous month") { step(-1) }
                .disabled(year == NepaliDate.firstYear && month == 1)
            navButton("chevron.right", help: "Next month") { step(1) }
                .disabled(year == NepaliDate.lastYear && month == 12)
        }
    }

    private func navButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 24)
                .panelCard(cornerRadius: 7)
                .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .help(help)
    }

    // MARK: Grid

    private var grid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)
        let length = NepaliDate.daysInMonth(year: year, month: month) ?? 30
        let leading = firstWeekday - 1
        let weekdays = nepali ? Self.weekdaysNepali : Self.weekdaysEnglish

        return LazyVGrid(columns: columns, spacing: 3) {
            ForEach(0..<7, id: \.self) { index in
                Text(weekdays[index])
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(index == 6 ? Color.red.opacity(0.85) : Color.secondary)
                    .frame(maxWidth: .infinity)
            }
            ForEach(0..<leading, id: \.self) { index in
                Color.clear.frame(height: 36)
            }
            ForEach(1...length, id: \.self) { day in
                dayCell(day, weekdayIndex: (leading + day - 1) % 7)
            }
        }
    }

    private func dayCell(_ day: Int, weekdayIndex: Int) -> some View {
        let isToday = today?.year == year && today?.month == month && today?.day == day
        let isSelected = selectedDay == day
        let isSaturday = weekdayIndex == 6
        let events = NepaliHolidays.events(year: year, month: month, day: day)
        let isHoliday = isSaturday || events.contains { $0.kind == .holiday }
        let dot = events.first { $0.kind == .holiday } ?? events.first
        let adDay = NepaliDate.gregorianDate(year: year, month: month, day: day)
            .map { Calendar.current.component(.day, from: $0) }

        return Button {
            selectedDay = day
        } label: {
            VStack(spacing: 0) {
                Text(nepali ? NepaliDate.devanagari(day) : "\(day)")
                    .font(.system(size: 13.5, weight: isToday ? .bold : .medium))
                    .foregroundStyle(isToday ? Color.white : (isHoliday ? Color.red : Color.primary))
                HStack(spacing: 2) {
                    if let adDay {
                        Text("\(adDay)")
                            .font(.system(size: 8.5))
                            .foregroundStyle(isToday ? Color.white.opacity(0.8) : Color.secondary)
                    }
                    if let dot {
                        Circle()
                            .fill(isToday ? Color.white : dot.kind.color)
                            .frame(width: 4, height: 4)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isToday ? Color.accentColor : (isSelected ? Color.accentColor.opacity(scheme == .dark ? 0.22 : 0.14) : Color.clear))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .accessibilityLabel(fullText(day: day))
    }

    // MARK: Footer

    private var footer: some View {
        HStack(alignment: .center, spacing: 8) {
            if let day = selectedDay {
                VStack(alignment: .leading, spacing: 3) {
                    Text(fullText(day: day))
                        .font(.system(size: 12.5, weight: .semibold))
                    if let date = NepaliDate.gregorianDate(year: year, month: month, day: day) {
                        Text(date.formatted(date: .complete, time: .omitted))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    if let tithi = NepaliHolidays.tithi(year: year, month: month, day: day, nepali: nepali) {
                        Label(tithi, systemImage: "moon.stars")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(NepaliHolidays.events(year: year, month: month, day: day)) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Circle().fill(event.kind.color).frame(width: 6, height: 6)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(nepali ? event.titleNepali : event.title)
                                    .font(.system(size: 11.5, weight: .medium))
                                if let note = nepali ? event.noteNepali : event.note {
                                    Text(note)
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Spacer()
                Button {
                    let text = fullText(day: day)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    Toast.shared.show("Copied", message: text, symbol: "calendar")
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .frame(width: 26, height: 24)
                        .panelCard(cornerRadius: 7)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PKPressStyle())
                .help("Copy date")
            } else {
                Text("Pick a day").font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    /// "Next holiday: Martyrs' Day · in 52 days".
    @ViewBuilder
    private var nextHolidayLine: some View {
        if let today, let next = NepaliHolidays.nextHoliday(after: today) {
            let name = nepali ? next.event.titleNepali : next.event.title
            let when: String = next.days == 0
                ? (nepali ? "आज" : "today")
                : next.days == 1 ? (nepali ? "भोलि" : "tomorrow")
                : (nepali ? "\(NepaliDate.devanagari(next.days)) दिनपछि" : "in \(next.days) days")
            HStack(spacing: 5) {
                Circle().fill(Color.red).frame(width: 6, height: 6)
                Text(nepali ? "अर्को बिदा: \(name) · \(when)" : "Next holiday: \(name) · \(when)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Helpers

    private var monthTitle: String {
        nepali
            ? "\(NepaliDate.monthNamesNepali[month - 1]) \(NepaliDate.devanagari(year))"
            : "\(NepaliDate.monthNames[month - 1]) \(year)"
    }

    /// "Nov – Dec 2026": the A.D. months this B.S. month spans.
    private var gregorianSpan: String {
        guard let length = NepaliDate.daysInMonth(year: year, month: month),
              let first = NepaliDate.gregorianDate(year: year, month: month, day: 1),
              let last = NepaliDate.gregorianDate(year: year, month: month, day: length)
        else { return "" }
        let start = first.formatted(.dateTime.month(.abbreviated))
        let end = last.formatted(.dateTime.month(.abbreviated).year())
        return "\(start) – \(end)"
    }

    /// 1 = Sunday … 7 = Saturday for the first day of the shown month.
    private var firstWeekday: Int {
        guard let first = NepaliDate.gregorianDate(year: year, month: month, day: 1) else { return 1 }
        return Calendar(identifier: .gregorian).component(.weekday, from: first)
    }

    private func fullText(day: Int) -> String {
        let weekdayIndex = (firstWeekday - 1 + day - 1) % 7
        if nepali {
            return "\(NepaliDate.weekdayNamesNepali[weekdayIndex]), \(NepaliDate.devanagari(day)) \(NepaliDate.monthNamesNepali[month - 1]) \(NepaliDate.devanagari(year))"
        }
        return "\(NepaliDate.weekdayNames[weekdayIndex]), \(day) \(NepaliDate.monthNames[month - 1]) \(year)"
    }

    private var isShowingToday: Bool {
        today?.year == year && today?.month == month
    }

    private func goToToday() {
        guard let today else { return }
        year = today.year
        month = today.month
        selectedDay = today.day
    }

    private func step(_ delta: Int) {
        var newMonth = month + delta
        var newYear = year
        if newMonth < 1 { newMonth = 12; newYear -= 1 }
        if newMonth > 12 { newMonth = 1; newYear += 1 }
        guard (NepaliDate.firstYear...NepaliDate.lastYear).contains(newYear) else { return }
        year = newYear
        month = newMonth
        selectedDay = isShowingToday ? today?.day : nil
    }
}
