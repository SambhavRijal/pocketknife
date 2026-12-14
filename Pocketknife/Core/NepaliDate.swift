import Foundation
import PocketknifeKit

/// A date in Bikram Sambat (B.S.), Nepal's official calendar.
///
/// B.S. months don't follow a formula: their lengths are fixed each year from astronomical
/// tables and published in the official patro. So conversion walks a table of month lengths,
/// counting days from a known anchor: 1 Baishakh 2000 B.S. = 14 April 1943.
/// The table covers 2000–2090 B.S. (1943 to early 2034).
struct NepaliDate: Equatable {
    let year: Int
    /// 1 = Baishakh … 12 = Chaitra.
    let month: Int
    let day: Int
    /// 1 = Sunday … 7 = Saturday, matching `Calendar.component(.weekday)`.
    let weekday: Int

    static let monthNames = ["Baishakh", "Jestha", "Asar", "Shrawan", "Bhadra", "Ashwin",
                             "Kartik", "Mangsir", "Poush", "Magh", "Falgun", "Chaitra"]
    static let monthNamesNepali = ["बैशाख", "जेठ", "असार", "साउन", "भदौ", "असोज",
                                   "कात्तिक", "मंसिर", "पुस", "माघ", "फागुन", "चैत"]
    static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    static let weekdayNamesNepali = ["आइतबार", "सोमबार", "मंगलबार", "बुधबार", "बिहिबार", "शुक्रबार", "शनिबार"]

    var monthName: String { Self.monthNames[month - 1] }
    var monthNameNepali: String { Self.monthNamesNepali[month - 1] }
    var weekdayName: String { Self.weekdayNames[weekday - 1] }
    var weekdayNameNepali: String { Self.weekdayNamesNepali[weekday - 1] }

    /// "१ मंसिर २०८३"
    var nepaliString: String { "\(Self.devanagari(day)) \(monthNameNepali) \(Self.devanagari(year))" }
    /// "1 Mangsir 2083"
    var englishString: String { "\(day) \(monthName) \(year)" }

    static func devanagari(_ number: Int) -> String {
        let digits: [Character] = ["०", "१", "२", "३", "४", "५", "६", "७", "८", "९"]
        return String(String(number).map { $0.isNumber ? digits[Int(String($0))!] : $0 })
    }

    /// Converts the calendar day that `date` falls on in `timeZone` (default: this Mac's).
    /// Returns nil outside the table's range.
    init?(_ date: Date = .now, timeZone: TimeZone = .current) {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        let parts = local.dateComponents([.year, .month, .day, .weekday], from: date)

        // Count whole days between the anchor and that calendar day, independent of time zone.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        guard let anchor = utc.date(from: DateComponents(year: 1943, month: 4, day: 14)),
              let target = utc.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day)),
              var remaining = utc.dateComponents([.day], from: anchor, to: target).day,
              remaining >= 0 else { return nil }

        for (index, months) in Self.monthLengths.enumerated() {
            for (monthIndex, length) in months.enumerated() {
                if remaining < length {
                    self.year = Self.firstYear + index
                    self.month = monthIndex + 1
                    self.day = remaining + 1
                    self.weekday = parts.weekday ?? 1
                    return
                }
                remaining -= length
            }
        }
        return nil
    }

    static let firstYear = 2000

    /// Days in each month (Baishakh … Chaitra) for 2000–2090 B.S.
    private static let monthLengths: [[Int]] = [
        [30, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2000,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2001,
        [31, 31, 32, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2002,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2003,
        [30, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2004,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2005,
        [31, 31, 32, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2006,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2007,
        [31, 31, 31, 32, 31, 31, 29, 30, 30, 29, 29, 31], // 2008,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2009,
        [31, 31, 32, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2010,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2011,
        [31, 31, 31, 32, 31, 31, 29, 30, 30, 29, 30, 30], // 2012,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2013,
        [31, 31, 32, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2014,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2015,
        [31, 31, 31, 32, 31, 31, 29, 30, 30, 29, 30, 30], // 2016,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2017,
        [31, 32, 31, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2018,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2019,
        [31, 31, 31, 32, 31, 31, 30, 29, 30, 29, 30, 30], // 2020,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2021,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 30], // 2022,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2023,
        [31, 31, 31, 32, 31, 31, 30, 29, 30, 29, 30, 30], // 2024,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2025,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2026,
        [30, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2027,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2028,
        [31, 31, 32, 31, 32, 30, 30, 29, 30, 29, 30, 30], // 2029,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2030,
        [30, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2031,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2032,
        [31, 31, 32, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2033,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2034,
        [30, 32, 31, 32, 31, 31, 29, 30, 30, 29, 29, 31], // 2035,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2036,
        [31, 31, 32, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2037,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2038,
        [31, 31, 31, 32, 31, 31, 29, 30, 30, 29, 30, 30], // 2039,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2040,
        [31, 31, 32, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2041,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2042,
        [31, 31, 31, 32, 31, 31, 29, 30, 30, 29, 30, 30], // 2043,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2044,
        [31, 32, 31, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2045,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2046,
        [31, 31, 31, 32, 31, 31, 30, 29, 30, 29, 30, 30], // 2047,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2048,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 30], // 2049,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2050,
        [31, 31, 31, 32, 31, 31, 30, 29, 30, 29, 30, 30], // 2051,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2052,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 30], // 2053,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2054,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2055,
        [31, 31, 32, 31, 32, 30, 30, 29, 30, 29, 30, 30], // 2056,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2057,
        [30, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2058,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2059,
        [31, 31, 32, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2060,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2061,
        [30, 32, 31, 32, 31, 31, 29, 30, 29, 30, 29, 31], // 2062,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2063,
        [31, 31, 32, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2064,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2065,
        [31, 31, 31, 32, 31, 31, 29, 30, 30, 29, 29, 31], // 2066,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2067,
        [31, 31, 32, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2068,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2069,
        [31, 31, 31, 32, 31, 31, 29, 30, 30, 29, 30, 30], // 2070,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2071,
        [31, 32, 31, 32, 31, 30, 30, 29, 30, 29, 30, 30], // 2072,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 31], // 2073,
        [31, 31, 31, 32, 31, 31, 30, 29, 30, 29, 30, 30], // 2074,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2075,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 30], // 2076,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2077,
        [31, 31, 31, 32, 31, 31, 30, 29, 30, 29, 30, 30], // 2078,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2079,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 29, 30, 30], // 2080,
        [31, 32, 31, 32, 31, 30, 30, 30, 29, 30, 29, 31], // 2081,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2082,
        [31, 31, 32, 31, 31, 31, 30, 29, 30, 29, 30, 30], // 2083,
        [31, 31, 32, 31, 31, 30, 30, 30, 29, 30, 30, 30], // 2084,
        [31, 32, 31, 32, 30, 31, 30, 30, 29, 30, 30, 30], // 2085,
        [30, 32, 31, 32, 31, 30, 30, 30, 29, 30, 30, 30], // 2086,
        [31, 31, 32, 31, 31, 31, 30, 30, 29, 30, 30, 30], // 2087,
        [30, 31, 32, 32, 30, 31, 30, 30, 29, 30, 30, 30], // 2088,
        [30, 32, 31, 32, 31, 30, 30, 30, 29, 30, 30, 30], // 2089,
        [30, 32, 31, 32, 31, 30, 30, 30, 29, 30, 30, 30], // 2090
    ]
}

// MARK: - B.S. → A.D. (for the calendar)

extension NepaliDate {
    /// The last B.S. year the table covers.
    static var lastYear: Int { firstYear + monthLengths.count - 1 }

    /// Days in a B.S. month, or nil outside the table.
    static func daysInMonth(year: Int, month: Int) -> Int? {
        guard (firstYear...lastYear).contains(year), (1...12).contains(month) else { return nil }
        return monthLengths[year - firstYear][month - 1]
    }

    /// The A.D. date (noon, this Mac's time zone) of a B.S. day.
    static func gregorianDate(year: Int, month: Int, day: Int) -> Date? {
        guard let length = daysInMonth(year: year, month: month), (1...length).contains(day) else { return nil }
        var days = 0
        for y in firstYear..<year { days += monthLengths[y - firstYear].reduce(0, +) }
        for m in 1..<month { days += monthLengths[year - firstYear][m - 1] }
        days += day - 1
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let anchor = calendar.date(from: DateComponents(year: 1943, month: 4, day: 14, hour: 12)) else { return nil }
        return calendar.date(byAdding: .day, value: days, to: anchor)
    }
}
