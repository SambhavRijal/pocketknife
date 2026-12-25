import AppKit
import ApplicationServices
import NaturalLanguage

/// Presses "Translate to …" in the context menu of the page in front, the way someone would, through
/// Pocketknife's Accessibility permission. No mouse, no keys, and no setting of the browser changes.
enum BrowserMenu {
    /// What can be told about the page in front without changing anything.
    struct Page: Sendable {
        /// The whole address. Never logged or saved.
        let address: String
        let isLoaded: Bool
        /// It looks like a login, bank, mail, payment or account page, someone writes in it, or it
        /// couldn't be told.
        let isPrivate: Bool
        /// Letters in another language than the target's, and all letters looked at.
        let foreign: Int, all: Int
        /// Enough of it to be worth translating. A few foreign names in an English page are not.
        var isForeign: Bool { foreign >= 20 && foreign * 4 >= all }
    }

    enum Outcome: String, Sendable {
        case pressed
        /// No page, or the browser doesn't show it to other apps.
        case noPage
        /// The menu didn't open, or too late.
        case noMenu
        /// The menu has no such entry, or it is switched off.
        case noEntry
        /// The browser would translate into another language.
        case otherLanguage
        /// Another page, tab or app is in front than the one that was checked.
        case changed
        /// It turned out to be private at the last look.
        case isPrivate
        /// Translating was stopped, or no longer wanted.
        case stopped
    }

    /// Permission to press, for as long as translating is on and Google is chosen.
    final class Ticket: @unchecked Sendable {
        private let lock = NSLock()
        private var isOn = true
        var isValid: Bool { lock.withLock { isOn } }
        func cancel() { lock.withLock { isOn = false } }
    }

    private static let queue = DispatchQueue(label: "pocketknife.screenTranslate.browserMenu", qos: .userInitiated)

    /// The address alone, or also the fields and some of the text.
    static func look(_ pid: pid_t, target: String, readsText: Bool, ticket: Ticket) async -> Page? {
        await withCheckedContinuation { done in queue.async { done.resume(returning: ticket.isValid ? page(pid, target, readsText) : nil) } }
    }

    /// Only the page at this address is translated. It is checked again right before the menu opens
    /// and right before the entry is pressed.
    static func translate(_ pid: pid_t, address: String, target: String, ticket: Ticket) async -> Outcome {
        await withCheckedContinuation { done in queue.async { done.resume(returning: press(pid, address, target, ticket)) } }
    }

    /// The browser may stop describing its pages to other apps, which costs it a little.
    static func finish(_ pid: pid_t) {
        queue.async {
            guard woken.remove(pid) != nil else { return }
            for name in wakers { AXUIElementSetAttributeValue(app(pid), name as CFString, kCFBooleanFalse) }
        }
    }

    // MARK: Finding the page

    /// Only used on the queue.
    nonisolated(unsafe) private static var woken: Set<pid_t> = []
    private static let wakers = ["AXManualAccessibility", "AXEnhancedUserInterface"]

    private static func app(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        return app
    }

    private static func area(_ pid: pid_t) -> AXUIElement? {
        let app = app(pid)
        if let found = search(app) { return found }
        guard !woken.contains(pid) else { return nil }
        // Chromium only describes a page once somebody asks for it.
        woken.insert(pid)
        // The first name is Electron's, the second Chrome's own; a browser may know only one.
        for name in wakers {
            guard AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanTrue) == .success else { continue }
            for _ in 0..<8 {
                Thread.sleep(forTimeInterval: 0.1)
                if let found = search(app) { return found }
            }
        }
        return nil
    }

    private static func search(_ app: AXUIElement) -> AXUIElement? {
        guard let window: AXUIElement = value(app, kAXFocusedWindowAttribute) else { return nil }
        var next = [window], looked = 0, best: AXUIElement?, most: CGFloat = 0
        while !next.isEmpty, looked < 1200 {
            let e = next.removeFirst()
            looked += 1
            if role(e) == "AXWebArea" {
                // The side panel of a browser can be a page as well. The largest is the one being read.
                let size = size(e), space = size.width * size.height
                if best == nil || space > most { best = e; most = space }
                continue
            }
            next += children(e)
        }
        return best
    }

    private static func page(_ pid: pid_t, _ target: String, _ readsText: Bool) -> Page? {
        guard let area = area(pid), let url: URL = value(area, kAXURLAttribute), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        let isLoaded: Bool = value(area, "AXLoaded") ?? true
        var isPrivate = PrivatePages.contains(url), foreign = 0, all = 0
        // Before anything of it is read, and to the end of the page.
        if readsText, !isPrivate { isPrivate = asksForSecrets(area) }
        if readsText, !isPrivate {
            var next = children(area), looked = 0
            while let e = next.popLast(), looked < 700, all < 1500 {
                looked += 1
                if role(e) == kAXStaticTextRole as String {
                    if let text: String = value(e, kAXValueAttribute) {
                        let letters = text.filter(\.isLetter).count
                        all += letters
                        if isForeign(text, target) { foreign += letters }
                    }
                } else { next += children(e).reversed() }
            }
        }
        return Page(address: url.absoluteString, isLoaded: isLoaded, isPrivate: isPrivate, foreign: foreign, all: all)
    }

    /// Whether the page has a password field or a large place to write in, or its title speaks of
    /// logging in. A search that doesn't get to the end counts as yes.
    private static func asksForSecrets(_ area: AXUIElement) -> Bool {
        if let title: String = value(area, kAXTitleAttribute), PrivatePages.isPrivate(title: title) { return true }
        guard let fields = fields(in: area) else { return true }
        return fields.contains { field in
            guard let role = role(field) else { return true } // it is gone, so the page is changing
            if value(field, kAXSubroleAttribute) == kAXSecureTextFieldSubrole as String { return true }
            let size = size(field)
            return PrivatePages.isEditor(size, isTextArea: role == kAXTextAreaRole as String)
        }
    }

    /// Every field of the page. nil: not all of it could be searched.
    private static func fields(in area: AXUIElement) -> [AXUIElement]? {
        // Chromium searches the whole page itself, in one question.
        func search(_ key: String, _ limit: Int) -> [AXUIElement]? {
            let question: [String: Any] = ["AXSearchKey": key, "AXDirection": "AXDirectionNext", "AXResultsLimit": limit, "AXVisibleOnly": false, "AXImmediateDescendantsOnly": false]
            var found: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(area, "AXUIElementsForSearchPredicate" as CFString, question as CFDictionary, &found) == .success else { return nil }
            return found as? [AXUIElement]
        }
        AXUIElementSetMessagingTimeout(area, 1)
        defer { AXUIElementSetMessagingTimeout(area, 0.6) }
        let limit = 300
        // No fields is only believed from a browser that finds something at all this way.
        if let any = search("AXAnyTypeSearchKey", 1), !any.isEmpty, let found = search("AXTextFieldSearchKey", limit) { return found.count < limit ? found : nil }

        // Otherwise one element after the other. A long page takes too long for that.
        let until = Date().addingTimeInterval(1.2)
        var next = [area], fields: [AXUIElement] = []
        while let e = next.popLast() {
            guard Date() < until, let role = role(e) else { return nil }
            if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) { fields.append(e) }
            var found: CFTypeRef?
            switch AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &found) {
            case .success: next += found as? [AXUIElement] ?? []
            case .noValue, .attributeUnsupported: break
            default: return nil
            }
        }
        return fields
    }

    static func isForeign(_ text: String, _ target: String) -> Bool {
        let own = String(target.prefix { $0 != "-" })
        for c in text.unicodeScalars {
            switch c.value {
            case 0x3040...0x30FF: return own != "ja"
            case 0xAC00...0xD7AF: return own != "ko"
            case 0x4E00...0x9FFF: return own != "zh" && own != "ja"
            default: break
            }
        }
        guard text.count >= 20 else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value > 0.7 else { return false }
        return best.key.rawValue.prefix { $0 != "-" } != own
    }

    // MARK: Pressing the entry

    /// What the browser says about its menus while one is asked for.
    private final class Opened {
        let since = Date()
        var menu: AXUIElement?
        var isClosed = false
        /// Someone clicked or typed before it opened, so it can be their own.
        var isTheirs = false
    }

    /// nil: still the page that was checked, and still nothing private in it.
    private static func objection(_ pid: pid_t, _ area: AXUIElement, _ address: String, _ ticket: Ticket) -> Outcome? {
        // The slow part first, so that nothing much can happen after the rest.
        guard !asksForSecrets(area) else { return .isPrivate }
        guard ticket.isValid else { return .stopped }
        let app = app(pid)
        guard value(app, kAXFrontmostAttribute) == true, let front = search(app), CFEqual(front, area),
              let url: URL = value(area, kAXURLAttribute), url.absoluteString == address, value(area, "AXLoaded") ?? true else { return .changed }
        return PrivatePages.contains(url) ? .isPrivate : nil
    }

    private static func press(_ pid: pid_t, _ address: String, _ target: String, _ ticket: Ticket) -> Outcome {
        guard ticket.isValid else { return .stopped }
        guard let area = area(pid) else { return .noPage }
        var outcome = Outcome.noMenu
        // A plain text first: Dia opens no menu for the page itself, and where a picture or a link is
        // in its middle the menu is another one. Then the page, for one without such a text.
        for isText in [true, false] {
            guard let element = isText ? plainText(in: area, of: pid) : area else { continue }
            if let objection = objection(pid, area, address, ticket) { return objection }
            guard !isInUse else { return .changed }
            guard let next = open(element, pid, { menu in
                guard let entry = entry(for: target, in: menu) else { return .noEntry }
                guard let entry = entry.element else { return .otherLanguage }
                if let objection = objection(pid, area, address, ticket) { return objection }
                return AXUIElementPerformAction(entry, kAXPressAction as CFString) == .success ? .pressed : .noEntry
            }) else { return .noMenu }
            outcome = next
            guard outcome == .noEntry else { return outcome }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return outcome
    }

    /// Opens the menu of an element and closes it again, however this ends and however late it
    /// comes. nil: there was none to use.
    private static func open(_ element: AXUIElement, _ pid: pid_t, _ use: (AXUIElement) -> Outcome) -> Outcome? {
        // A menu says so when it opens. Waiting for that is quicker and surer than searching for it.
        let opened = Opened()
        var made: AXObserver?
        AXObserverCreate(pid, { _, element, name, info in
            guard let info else { return }
            let opened = Unmanaged<Opened>.fromOpaque(info).takeUnretainedValue()
            if name as String == kAXMenuOpenedNotification as String {
                guard opened.menu == nil else { return } // a menu inside it
                opened.menu = element
                opened.isTheirs = BrowserMenu.hasActed(since: opened.since)
            } else if let menu = opened.menu, CFEqual(menu, element) { opened.isClosed = true }
        }, &made)
        guard let observer = made else { return nil }
        let app = app(pid), source = AXObserverGetRunLoopSource(observer), info = Unmanaged.passUnretained(opened).toOpaque()
        // Without word of the menu it could not be closed, so then it isn't opened.
        guard AXObserverAddNotification(observer, app, kAXMenuOpenedNotification as CFString, info) == .success else { return nil }
        AXObserverAddNotification(observer, app, kAXMenuClosedNotification as CFString, info)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
        defer {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode)
            AXObserverRemoveNotification(observer, app, kAXMenuOpenedNotification as CFString)
            AXObserverRemoveNotification(observer, app, kAXMenuClosedNotification as CFString)
            withExtendedLifetime(opened) {}
        }
        func wait(_ seconds: Double, for isDone: () -> Bool) {
            let until = Date().addingTimeInterval(seconds)
            while !isDone(), Date() < until { CFRunLoopRunInMode(.defaultMode, 0.02, true) }
        }

        AXUIElementSetMessagingTimeout(element, 0.3)
        let answer = AXUIElementPerformAction(element, kAXShowMenuAction as CFString)
        AXUIElementSetMessagingTimeout(element, 0.6)
        if answer == .actionUnsupported { return .noEntry } // nothing opened, so a text can be tried
        if answer == .invalidUIElement || answer == .apiDisabled { return nil }
        wait(0.7) { opened.menu != nil }
        let isLate = opened.menu == nil
        // A busy page can open it later. Nobody waits for it by then, so it only gets closed.
        if isLate { wait(4) { opened.menu != nil } }
        guard let menu = opened.menu, !opened.isTheirs else { return nil }
        AXUIElementSetMessagingTimeout(menu, 0.5)
        let outcome = isLate ? nil : use(menu)
        if outcome == .pressed { return outcome }
        for _ in 0..<5 where !opened.isClosed {
            AXUIElementPerformAction(menu, kAXCancelAction as CFString)
            wait(0.2) { opened.isClosed }
        }
        return outcome
    }

    /// nil: no entry translates the page. Without an element: only into another language.
    private static func entry(for target: String, in menu: AXUIElement) -> (element: AXUIElement?, Void)? {
        var right: [AXUIElement] = [], isOther = false
        for entry in children(menu) {
            guard let title: String = value(entry, kAXTitleAttribute) else { continue }
            switch match(title, target) {
            case .yes: if value(entry, kAXEnabledAttribute) ?? true { right.append(entry) }
            case .otherLanguage: isOther = true
            case .no: break
            }
        }
        // Two of the same name: one belongs to an extension, and nobody can tell which.
        if right.count == 1 { return (right[0], ()) }
        return isOther ? (nil, ()) : nil
    }

    /// Someone is clicking, scrolling or typing.
    static var isInUse: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left) || CGEventSource.buttonState(.combinedSessionState, button: .right)
            || CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 0.7
            || CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel) < 0.3
            || CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseUp) < 0.3
    }

    private static func hasActed(since: Date) -> Bool {
        let time = Date().timeIntervalSince(since)
        return [CGEventType.leftMouseDown, .rightMouseDown, .keyDown].contains { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < time }
    }

    /// One that is on screen, or else the first of the page: it may be scrolled down.
    private static func plainText(in area: AXUIElement, of pid: pid_t) -> AXUIElement? {
        let window: AXUIElement? = value(app(pid), kAXFocusedWindowAttribute), until = Date().addingTimeInterval(0.6)
        var seen = window.flatMap(frame) ?? .null
        // Not right at the edge, where a bar of the browser or of the page can cover it.
        if !seen.isNull { seen = seen.insetBy(dx: seen.width * 0.05, dy: seen.height * 0.2) }
        var next = children(area), looked = 0, first: AXUIElement?
        while let e = next.popLast(), looked < 3000, Date() < until {
            looked += 1
            let role = role(e)
            if role == kAXStaticTextRole as String {
                guard let text: String = value(e, kAXValueAttribute), text.count > 12 else { continue }
                if first == nil { first = e }
                guard let place = frame(e) else { continue }
                if seen.contains(CGPoint(x: place.midX, y: place.midY)) { return e }
            } else if !["AXLink", kAXButtonRole, kAXImageRole, kAXTextFieldRole, kAXTextAreaRole].contains(role ?? "") { next += children(e).reversed() }
        }
        return first
    }

    private static func frame(_ e: AXUIElement) -> CGRect? {
        guard let at: AXValue = value(e, kAXPositionAttribute) else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(at, .cgPoint, &point) else { return nil }
        return CGRect(origin: point, size: size(e))
    }

    enum Match { case yes, otherLanguage, no }

    /// Whether a menu entry is the browser's own "Translate to …" for this language, in whatever
    /// language the browser speaks. The whole name has to be the same: "English with DeepL" is an
    /// extension's, and Simplified Chinese is not Traditional.
    static func match(_ title: String, _ target: String) -> Match {
        let title = title.replacingOccurrences(of: #"\s*\(&?T\)$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        var match = Match.no
        for (speaks, pattern) in titles {
            let parts = pattern.components(separatedBy: "$1")
            // By code points: in some scripts the last letter of the name and the ending are drawn as one.
            let all = Array(title.unicodeScalars), start = Array((parts.first ?? "").unicodeScalars), end = Array((parts.last ?? "").unicodeScalars)
            guard parts.count == 2, all.count > start.count + end.count, all.starts(with: start), all.reversed().starts(with: end.reversed()) else { continue }
            var found = String.UnicodeScalarView()
            found.append(contentsOf: all.dropFirst(start.count).dropLast(end.count))
            let name = key(String(found))
            if names(target, speaks).contains(where: { key($0) == name }) { return .yes }
            match = .otherLanguage
        }
        return match
    }

    /// What a language is called in one of the languages a browser speaks.
    static func names(_ target: String, _ speaks: String) -> [String] {
        let locale = Locale(identifier: speaks), code = String(target.prefix { $0 != "-" })
        var names: [String?] = []
        switch target {
        case "zh-Hans", "zh-Hant":
            // macOS says "Chinese, Traditional" or "Traditional Chinese", Chromium "Chinese (Traditional)".
            names.append(locale.localizedString(forIdentifier: target))
            if let chinese = locale.localizedString(forLanguageCode: "zh"), let script = locale.localizedString(forScriptCode: String(target.suffix(4))) { names.append(chinese + " " + script) }
        case "pt": names += ["pt", "pt-BR", "pt-PT"].map { locale.localizedString(forIdentifier: $0) }
        default: names += [locale.localizedString(forIdentifier: target), target == code ? locale.localizedString(forLanguageCode: code) : nil]
        }
        return names.compactMap { $0 }
    }

    /// A name without its brackets and commas, and in no order: "Chinese (Traditional)" and
    /// "Traditional Chinese" are the same.
    private static func key(_ name: String) -> [String] {
        name.lowercased().precomposedStringWithCompatibilityMapping.split { !$0.isLetter && !$0.unicodeScalars.contains { $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .spacingMark } }
            .flatMap { word in word.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } ? word.map(String.init) : [String(word)] }.sorted()
    }

    // Chromium's own titles, the same in Chrome, Brave, Edge and Dia.
    private static let titles: [String: String] = [
        "af": "Vertaal in $1", "am": "ወደ $1 ተርጉም", "ar": "ترجمة إلى $1", "bg": "Превод на $1", "bn": "এতে অনুবাদ করুন $1", "ca": "Tradueix a: $1",
        "cs": "Přeložit do jazyka $1", "da": "Oversæt til $1", "de": "Übersetzen in $1", "el": "Μετάφραση σε $1", "en": "Translate to $1",
        "en-GB": "Translate to $1", "es": "Traducir a $1", "es-419": "Traducir al $1", "et": "Tõlgi järgmisesse keelde: $1", "fa": "ترجمه به $1",
        "fi": "Käännä kielelle $1", "fil": "Isalin sa $1", "fr": "Traduire en $1", "gu": "$1 માં અનુવાદ કરો", "he": "תרגום ל-$1",
        "hi": "$1 में अनुवाद करें", "hr": "Prevedi na $1", "hu": "Fordítás $1 nyelvre", "id": "Terjemahkan ke $1", "it": "Traduci in $1",
        "ja": "$1に翻訳", "kn": "$1 ಗೆ ಭಾಷಾಂತರಿಸಿ", "ko": "$1(으)로 번역", "lt": "Versti į $1", "lv": "Tulkot $1 valodā", "ml": "$1 ലേക്ക് വിവർത്തനം ചെയ്യുക",
        "mr": "$1 मध्ये अनुवाद करा", "ms": "Terjemahkan ke $1", "nb": "Oversett til $1", "nl": "Vertalen naar het $1", "pl": "Przetłumacz na $1",
        "pt-BR": "Traduzir para o $1", "pt-PT": "Traduzir para $1", "ro": "Tradu în $1", "ru": "Перевести на $1", "sk": "Preložiť do jazyka $1",
        "sl": "Prevedi v $1", "sr": "Преведи на $1", "sv": "Översätt till $1", "sw": "Tafsiri hadi $1", "ta": "$1 க்கு மொழிபெயர்",
        "te": "$1కు అనువదించు", "th": "แปลเป็น$1", "tr": "$1 diline çevir", "uk": "Перекласти такою мовою: $1", "ur": "$1 میں ترجمہ کریں",
        "vi": "Dịch sang $1", "zh-CN": "翻译成$1", "zh-TW": "翻譯成$1",
    ]

    // MARK: Reading elements

    private static func value<T>(_ e: AXUIElement, _ name: String) -> T? {
        var found: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &found) == .success else { return nil }
        return found as? T
    }
    private static func role(_ e: AXUIElement) -> String? { value(e, kAXRoleAttribute) }
    private static func children(_ e: AXUIElement) -> [AXUIElement] { value(e, kAXChildrenAttribute) ?? [] }
    private static func size(_ e: AXUIElement) -> CGSize {
        var found: CFTypeRef?, size = CGSize.zero
        if AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &found) == .success, let found, CFGetTypeID(found) == AXValueGetTypeID() {
            AXValueGetValue(found as! AXValue, .cgSize, &size)
        }
        return size
    }
}
