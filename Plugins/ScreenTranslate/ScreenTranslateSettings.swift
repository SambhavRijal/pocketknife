import Foundation
import Observation

/// Screen Translate's preferences, saved in UserDefaults under `screenTranslate.*`.
@Observable
@MainActor
final class ScreenTranslateSettings {
    static let shared = ScreenTranslateSettings()

    enum Mode: String, CaseIterable, Identifiable {
        /// One snapshot; the overlay goes away on the next click, scroll or app switch.
        case snapshot
        /// Keeps reading the screen and updating, for videos, games and scrolling pages.
        case live

        var id: String { rawValue }
        var title: String { self == .snapshot ? "Snapshot" : "Live" }
        var detail: String {
            switch self {
            case .snapshot: "Translates once. Click, scroll or switch apps to put the original back."
            case .live: "Keeps following the screen, so subtitles, videos and scrolling pages stay translated until you turn it off."
            }
        }
    }

    /// Language to translate into (BCP-47, e.g. "en").
    var targetLanguage: String { didSet { save(targetLanguage, "target") } }
    /// "auto", or a language to read the screen as when automatic detection guesses wrong.
    var sourceLanguage: String { didSet { save(sourceLanguage, "source") } }
    var mode: Mode { didSet { save(mode.rawValue, "mode") } }
    /// Seconds between reads in Live mode.
    var liveInterval: Double { didSet { save(liveInterval, "liveInterval") } }
    /// Draw the translation in the colours of the text it covers, instead of a dark label.
    var matchColors: Bool { didSet { save(matchColors, "matchColors") } }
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
        mode = d.string(forKey: "screenTranslate.mode").flatMap(Mode.init(rawValue:)) ?? .snapshot
        let interval = d.double(forKey: "screenTranslate.liveInterval")
        liveInterval = interval > 0 ? interval : 1.5
        matchColors = d.object(forKey: "screenTranslate.matchColors") as? Bool ?? true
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
