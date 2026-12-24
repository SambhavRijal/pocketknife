import AppKit

/// Keeps the page in front of the user translated: its own text is replaced, so its fonts, badges
/// and backgrounds stay exactly the website's. What isn't text in the page is left to the overlay.
@available(macOS 15.0, *)
@MainActor
final class PageTranslator {
    /// Whether the page still has text on screen that it is about to translate itself.
    var isBusyChanged: ((Bool) -> Void)?
    var found: ((_ language: String) -> Void)?
    var failed: ((BrowserLink.Browser, BrowserLink.Failure) -> Void)?
    /// The first page of a browser was read.
    var worked: ((BrowserLink.Browser) -> Void)?

    private let source: String, target: String
    private let translate: (_ items: [PageBatch.Item], _ language: String, _ answer: @escaping PageText.Answer) -> Void
    private var loop: Task<Void, Never>?
    private var browser: BrowserLink.Browser?
    private var refused: Set<String> = []
    private var observer: NSObjectProtocol?
    private var page = "", origin = "", asked = 0, answers: [(Int, [PagePiece]?)] = []
    private var isPeeking = false, allowed: Set<String> = []

    init(source: String, target: String, translate: @escaping (_ items: [PageBatch.Item], _ language: String, _ answer: @escaping PageText.Answer) -> Void) {
        self.source = source; self.target = target; self.translate = translate
    }

    func start() {
        follow(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor in self?.follow(id) }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.step() else { return }
                try? await Task.sleep(for: .milliseconds(wait))
            }
        }
    }

    /// Puts the page back as it was.
    func stop() {
        loop?.cancel(); loop = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        // Tabs in the background put themselves back once nobody asks for them.
        if let browser, !page.isEmpty { Task { _ = try? await BrowserLink.run(Self.quick("stop()"), in: browser) } }
    }

    func setPeeking(_ on: Bool) {
        isPeeking = on
        guard let browser, !page.isEmpty else { return }
        Task { _ = try? await BrowserLink.run(Self.quick("peek(\(on))"), in: browser) }
    }

    /// The last browser used is followed, also while another app is in front of it.
    private func follow(_ id: String?) {
        guard let new = BrowserLink.browser(id), new.takesScripts, new != browser else { return }
        guard refused.contains(new.id) else { browser = new; forgetPage(); return }
        // It may have been switched on since.
        Task { if (try? await BrowserLink.check(new)) != nil { retry(new) } }
    }

    /// It was just set up.
    func retry(_ new: BrowserLink.Browser) {
        refused.remove(new.id)
        guard loop != nil, browser == nil || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == new.id else { return }
        browser = new
        forgetPage()
    }

    private func forgetPage() { page = ""; origin = ""; asked = 0; answers = [] }

    /// Only a few letters when the page has the script already.
    private static func quick(_ call: String) -> String { "window.__pocketknifeTranslate&&window.__pocketknifeTranslate.take?window.__pocketknifeTranslate.\(call):'new'" }

    /// One look at the page. Returns how long to wait for the next, in milliseconds.
    private func step() async -> Int {
        guard let browser else { return 300 }
        do {
            if !allowed.contains(browser.id) {
                try await BrowserLink.check(browser)
                guard !Task.isCancelled else { return 300 }
                allowed.insert(browser.id)
                worked?(browser)
            }
            if !answers.isEmpty {
                let now = answers; answers = []
                // Another tab may be in front by now. It must not get to see this page's text.
                let here = "(location.origin==='null'?location.href:location.origin)===\(Self.json(origin))"
                let reply = try await BrowserLink.run("\(here)?(\(Self.quick("put(\(Self.json(page)),\(Self.json(now)))"))):'other'", in: browser)
                if reply != "ok" { forgetPage() }
            }
            guard !Task.isCancelled else { return 300 }
            // The next texts are fetched once most of the last are done, so what comes on screen never waits long.
            guard asked < 10 else { return 30 }
            let take = "take(24,\(Self.json(page)))"
            var reply = try await BrowserLink.run(Self.quick(take), in: browser)
            guard !Task.isCancelled else { return 300 }
            if reply == "new" { reply = try await BrowserLink.run(PageScript.call(take), in: browser) }
            guard !Task.isCancelled else { return 300 }
            guard browser == self.browser, let batch = try? JSONDecoder().decode(PageBatch.self, from: Data(reply.utf8)) else { return 200 }
            if batch.page != page {
                forgetPage()
                page = batch.page; origin = batch.origin
                if isPeeking { setPeeking(true) }
            }
            isBusyChanged?(batch.visible > 0)
            ask(batch)
            return batch.items.isEmpty ? (batch.visible > 0 ? 30 : 120) : 20
        } catch let failure as BrowserLink.Failure where failure != .noPage {
            guard !Task.isCancelled else { return 300 } // a new one may have started
            refused.insert(browser.id)
            self.browser = nil
            allowed.remove(browser.id)
            forgetPage()
            isBusyChanged?(false)
            failed?(browser, failure)
            return 300
        } catch {
            guard !Task.isCancelled else { return 300 }
            isBusyChanged?(false)
            forgetPage()
            return 500
        }
    }

    private func ask(_ batch: PageBatch) {
        var byLanguage: [String: [PageBatch.Item]] = [:]
        for item in batch.items {
            let text = item.pieces.map(\.text).joined()
            let language = source == "auto" ? PageText.shared.language(of: text, page: batch.language, target: target) : source
            if let language { byLanguage[language, default: []].append(item) } else { answers.append((item.id, nil)) }
        }
        let own = batch.page
        for (language, items) in byLanguage {
            asked += items.count
            found?(language)
            translate(items, language) { [weak self] id, pieces in
                guard let self, self.page == own else { return }
                self.asked = max(0, self.asked - 1)
                self.answers.append((id, pieces))
            }
        }
    }

    private static func json(_ text: String) -> String { String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self) }

    private static func json(_ answers: [(Int, [PagePiece]?)]) -> String {
        let all: [Any] = answers.map { [$0.0, $0.1.map { $0.map { [$0.id, $0.text] as [Any] } as Any } ?? NSNull()] as [Any] }
        guard let data = try? JSONSerialization.data(withJSONObject: all) else { return "[]" }
        // Two characters JSON allows and older JavaScript does not.
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\u{2028}", with: " ").replacingOccurrences(of: "\u{2029}", with: " ")
    }
}
