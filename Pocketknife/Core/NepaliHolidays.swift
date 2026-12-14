import SwiftUI
import PocketknifeKit

/// Something on a B.S. day: a public holiday, a holiday for some people or places, or a festival.
struct NepaliCalendarEvent: Identifiable {
    enum Kind {
        /// Nationwide public holiday: the date is shown in red.
        case holiday
        /// A holiday only in some districts, for some communities, or for women employees.
        case partialHoliday
        /// A festival or observance that isn't an official day off (or comes from community data).
        case festival

        var color: Color {
            switch self {
            case .holiday: .red
            case .partialHoliday: .orange
            case .festival: .purple
            }
        }
    }

    let id = UUID()
    let title: String
    let titleNepali: String
    let kind: Kind
    /// Who or where it applies to, for partial holidays.
    var note: String?
    var noteNepali: String?
}

/// Holidays, festivals and tithi for the calendar.
///
/// Public holidays for 2083 B.S. come from the Ministry of Home Affairs' official list (published
/// 2082/11/18). Tithi (2080–2083) and festivals for 2080–2082 come from @bsday.js/dataset (MIT).
/// Lunar festivals move every year, so years without data show only Saturdays.
enum NepaliHolidays {
    /// The year whose official holiday list is bundled.
    static let officialYear = 2083

    static func events(year: Int, month: Int, day: Int) -> [NepaliCalendarEvent] {
        if year == officialYear {
            return official2083[key(month, day)] ?? []
        }
        let code = year * 10_000 + month * 100 + day
        return NepaliCalendarData.communityEvents
            .filter { $0.0 == code }
            .map { NepaliCalendarEvent(title: $0.2, titleNepali: $0.3, kind: $0.1 ? .holiday : .festival) }
    }

    static func isPublicHoliday(year: Int, month: Int, day: Int) -> Bool {
        events(year: year, month: month, day: day).contains { $0.kind == .holiday }
    }

    /// Where this year's holidays come from, for the note under the calendar.
    static func sourceNote(year: Int, nepali: Bool) -> String? {
        if year == officialYear {
            return nepali ? "सार्वजनिक बिदा: गृह मन्त्रालय, २०८३" : "Public holidays: Ministry of Home Affairs list for 2083"
        }
        if NepaliCalendarData.communityEvents.contains(where: { $0.0 / 10_000 == year }) {
            return nepali ? "चाडपर्व: सामुदायिक डाटा, फरक पर्न सक्छ" : "Festivals from community data; may differ from the official list"
        }
        return nil
    }

    /// "शुक्ल अष्टमी" / "Shukla Ashtami", or nil outside 2080–2083.
    static func tithi(year: Int, month: Int, day: Int, nepali: Bool) -> String? {
        guard let codes = NepaliCalendarData.tithiCodes[year] else { return nil }
        var index = day - 1
        for m in 1..<month { index += NepaliDate.daysInMonth(year: year, month: m) ?? 0 }
        guard index >= 0, index < codes.count else { return nil }
        let scalar = codes.unicodeScalars[codes.unicodeScalars.index(codes.unicodeScalars.startIndex, offsetBy: index)]
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef".unicodeScalars)
        guard let code = alphabet.firstIndex(of: scalar) else { return nil }
        let krishna = code >= 15
        let number = code % 15
        if nepali {
            let names = ["प्रतिपदा", "द्वितीया", "तृतीया", "चतुर्थी", "पञ्चमी", "षष्ठी", "सप्तमी", "अष्टमी",
                         "नवमी", "दशमी", "एकादशी", "द्वादशी", "त्रयोदशी", "चतुर्दशी"]
            if number == 14 { return krishna ? "औंसी" : "पूर्णिमा" }
            return "\(krishna ? "कृष्ण" : "शुक्ल") \(names[number])"
        }
        let names = ["Pratipada", "Dwitiya", "Tritiya", "Chaturthi", "Panchami", "Shashthi", "Saptami", "Ashtami",
                     "Navami", "Dashami", "Ekadashi", "Dwadashi", "Trayodashi", "Chaturdashi"]
        if number == 14 { return krishna ? "Aunsi (new moon)" : "Purnima (full moon)" }
        return "\(krishna ? "Krishna" : "Shukla") \(names[number])"
    }

    /// The next nationwide holiday on or after a B.S. date, with how many days away it is.
    static func nextHoliday(after date: NepaliDate) -> (event: NepaliCalendarEvent, days: Int)? {
        var year = date.year, month = date.month, day = date.day
        for offset in 0..<120 {
            if let event = events(year: year, month: month, day: day).first(where: { $0.kind == .holiday }) {
                return (event, offset)
            }
            day += 1
            if day > (NepaliDate.daysInMonth(year: year, month: month) ?? 30) {
                day = 1
                month += 1
                if month > 12 { month = 1; year += 1 }
            }
        }
        return nil
    }

    // MARK: Official list, 2083 B.S.

    private static func key(_ month: Int, _ day: Int) -> Int { month * 100 + day }

    private static let official2083: [Int: [NepaliCalendarEvent]] = {
        typealias E = NepaliCalendarEvent
        func h(_ en: String, _ np: String) -> E { E(title: en, titleNepali: np, kind: .holiday) }
        func p(_ en: String, _ np: String, _ note: String, _ noteNp: String) -> E {
            E(title: en, titleNepali: np, kind: .partialHoliday, note: note, noteNepali: noteNp)
        }
        let valley = ("Holiday in Kathmandu Valley", "काठमाडौं उपत्यकामा बिदा")
        let women = ("Holiday for women", "महिलाका लागि बिदा")

        let list: [(Int, Int, E)] = [
            (1, 1, h("Nepali New Year", "नयाँ वर्ष")),
            (1, 18, h("Buddha Jayanti / Ubhauli", "बुद्ध जयन्ती / उभौली")),
            (1, 18, h("Labour Day", "मजदुर दिवस")),
            (2, 15, h("Republic Day", "गणतन्त्र दिवस")),
            (5, 12, h("Janai Purnima / Raksha Bandhan", "जनै पूर्णिमा / रक्षाबन्धन")),
            (5, 13, p("Gai Jatra", "गाईजात्रा", "Holiday for Newar communities and in Kathmandu Valley", "नेवार समुदाय र काठमाडौं उपत्यकामा बिदा")),
            (5, 19, h("Krishna Janmashtami", "श्रीकृष्ण जन्माष्टमी")),
            (5, 29, p("Haritalika Teej", "हरितालिका तीज", women.0, women.1)),
            (6, 3, h("Constitution Day", "संविधान दिवस")),
            (6, 9, p("Indra Jatra", "इन्द्रजात्रा", valley.0, valley.1)),
            (6, 18, p("Jitiya", "जितिया पर्व", "Holiday for women who observe it", "पर्व मनाउने महिलाका लागि बिदा")),
            (6, 25, h("Ghatasthapana", "घटस्थापना")),
            (6, 31, h("Fulpati", "फूलपाती")),
            (7, 1, h("Dashain holiday", "दशैं बिदा")),
            (7, 2, h("Maha Ashtami", "महाअष्टमी")),
            (7, 3, h("Maha Navami", "महानवमी")),
            (7, 4, h("Vijaya Dashami", "विजया दशमी")),
            (7, 5, h("Dashain holiday", "दशैं बिदा")),
            (7, 6, h("Dashain holiday", "दशैं बिदा")),
            (7, 22, h("Laxmi Puja", "लक्ष्मी पूजा")),
            (7, 23, h("Tihar holiday", "तिहार बिदा")),
            (7, 24, h("Govardhan Puja / Mha Puja", "गोवर्धन पूजा / म्हः पूजा")),
            (7, 25, h("Bhai Tika", "भाइटीका")),
            (7, 25, p("Falgunanda Jayanti", "फाल्गुनन्द जयन्ती", "Holiday for Kirat followers", "किरात धर्मावलम्बीका लागि बिदा")),
            (7, 26, h("Tihar holiday", "तिहार बिदा")),
            (7, 29, h("Chhath", "छठ पर्व")),
            (9, 9, h("Udhauli / Yomari Punhi", "उधौली / योमरी पुन्ही")),
            (9, 10, h("Christmas", "क्रिसमस")),
            (9, 15, h("Tamu Lhosar", "तमु ल्होसार")),
            (9, 27, h("Prithvi Jayanti", "पृथ्वी जयन्ती")),
            (10, 1, h("Maghe Sankranti", "माघे संक्रान्ति")),
            (10, 16, h("Martyrs' Day", "शहीद दिवस")),
            (10, 24, h("Sonam Lhosar", "सोनाम ल्होसार")),
            (11, 7, h("Democracy Day", "प्रजातन्त्र दिवस")),
            (11, 22, h("Maha Shivaratri", "महाशिवरात्रि")),
            (11, 24, h("International Women's Day", "अन्तर्राष्ट्रिय नारी दिवस")),
            (11, 25, h("Gyalpo Lhosar", "ग्याल्पो ल्होसार")),
            (12, 7, p("Holi", "फागु पूर्णिमा", "Holiday in the hill and mountain districts", "पहाडी तथा हिमाली जिल्लामा बिदा")),
            (12, 8, p("Holi", "फागु पूर्णिमा", "Holiday in the Terai districts", "तराईका जिल्लामा बिदा")),
            (12, 23, p("Ghode Jatra", "घोडेजात्रा", valley.0, valley.1)),
        ]
        var result: [Int: [E]] = [:]
        for (month, day, event) in list {
            result[key(month, day), default: []].append(event)
        }
        return result
    }()
}
