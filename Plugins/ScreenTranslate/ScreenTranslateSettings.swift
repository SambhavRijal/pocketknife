import Foundation
import Observation

/// Screen Translate's preferences, saved in UserDefaults under `screenTranslate.*`.
@Observable
@MainActor
final class ScreenTranslateSettings {
    static let shared = ScreenTranslateSettings()

    enum Mode: String, CaseIterable, Identifiable {
        /// Translates once; the original comes back on the next click, scroll or app switch.
        case snapshot
        /// Follows the screen: translations scroll with the page and new text is picked up.
        case live

        var id: String { rawValue }
        var title: String { self == .snapshot ? "Snapshot" : "Live" }
        var detail: String {
            switch self {
            case .snapshot: "Translates once. Click, scroll or switch apps to put the original back."
            case .live: "Translations move with the page as you scroll, and new text is picked up as it appears, until you turn it off."
            }
        }
    }

    /// Language to translate into (BCP-47, e.g. "en").
    var targetLanguage: String { didSet { save(targetLanguage, "target"); ScreenTranslator.shared.restart() } }
    /// "auto", or a language to read the screen as when automatic detection guesses wrong.
    var sourceLanguage: String { didSet { save(sourceLanguage, "source"); ScreenTranslator.shared.restart() } }
    var mode: Mode { didSet { save(mode.rawValue, "mode") } }
    /// Seconds between looks at a picture that never holds still, like a video. New text on a page never waits.
    var liveInterval: Double { didSet { save(liveInterval, "lookInterval") } }
    /// Draw the translation in the colours of the text it covers, instead of a dark label.
    var matchColors: Bool { didSet { save(matchColors, "matchColors"); ScreenTranslator.shared.restart() } }
    enum BrowserPages: String, CaseIterable, Identifiable {
        /// Not chosen yet. It is asked once, with a page in front.
        case undecided
        /// The browser translates its pages, which sends their text to Google.
        case google
        /// Everything is translated here.
        case onMac

        var id: String { rawValue }
    }
    /// Who translates the pages of Chrome, Dia and the like.
    var browserPages: BrowserPages { didSet { save(browserPages.rawValue, "browserPages"); ScreenTranslator.shared.pagesChanged() } }
    /// Replace the text of a web page itself through scripts, instead of drawing over it.
    var translatesPages: Bool { didSet { save(translatesPages, "translatesPages"); ScreenTranslator.shared.pagesChanged() } }
    var showInMenuBar: Bool {
        didSet {
            save(showInMenuBar, "showInMenuBar")
            TranslateMenuBarItem.shared.sync()
        }
    }

    private init() {
        let d = UserDefaults.standard
        targetLanguage = d.string(forKey: "screenTranslate.target") ?? "en"
        sourceLanguage = d.string(forKey: "screenTranslate.source") ?? "auto"
        mode = d.string(forKey: "screenTranslate.mode").flatMap(Mode.init(rawValue:)) ?? .live
        let interval = d.double(forKey: "screenTranslate.lookInterval")
        liveInterval = interval > 0 ? interval : 0.3
        matchColors = d.object(forKey: "screenTranslate.matchColors") as? Bool ?? true
        browserPages = d.string(forKey: "screenTranslate.browserPages").flatMap(BrowserPages.init(rawValue:)) ?? .undecided
        // It needs a developer setting in the browser, so it is only for those who look for it.
        translatesPages = d.object(forKey: "screenTranslate.translatesPages") as? Bool ?? false
        showInMenuBar = d.object(forKey: "screenTranslate.showInMenuBar") as? Bool ?? true
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: "screenTranslate.\(key)")
    }

    // MARK: Languages

    struct Language: Identifiable, Hashable {
        let id: String
        let name: String
    }

    /// Languages Apple's on-device translation covers (macOS 15+).
    static let languages: [Language] = [
        ("en", "English"), ("ar", "Arabic"), ("zh-Hans", "Chinese (Simplified)"), ("zh-Hant", "Chinese (Traditional)"),
        ("nl", "Dutch"), ("fr", "French"), ("de", "German"), ("hi", "Hindi"), ("id", "Indonesian"),
        ("it", "Italian"), ("ja", "Japanese"), ("ko", "Korean"), ("pl", "Polish"), ("pt", "Portuguese"),
        ("ru", "Russian"), ("es", "Spanish"), ("th", "Thai"), ("tr", "Turkish"), ("uk", "Ukrainian"),
        ("vi", "Vietnamese"),
    ].map { Language(id: $0.0, name: $0.1) }

    static func name(of id: String) -> String {
        languages.first { $0.id == id }?.name
            ?? Locale.current.localizedString(forIdentifier: id)
            ?? id
    }
}
