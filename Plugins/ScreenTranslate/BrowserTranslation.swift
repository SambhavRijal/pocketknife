import AppKit
import ApplicationServices
import os

/// Lets the browser in front translate its own pages (Settings ▸ Browsers ▸ Google Translate). The
/// overlay waits for it, then does the pictures and whatever the browser leaves.
@available(macOS 15.0, *)
@MainActor
final class BrowserTranslation {
    var isBusyChanged: ((Bool) -> Void)?

    private let target: String
    private let ticket = BrowserMenu.Ticket()
    private var loop: Task<Void, Never>?
    /// Pages that were dealt with, for as long as this translation is on. Without the part after #.
    private var settled: Set<String> = []
    /// How often a menu was opened on a page, and since when it is looked at.
    private var tries: [String: Int] = [:], since: [String: Date] = [:]
    private var used: Set<pid_t> = []
    private static let log = Logger(subsystem: "Pocketknife", category: "browserTranslate")

    init(target: String) { self.target = target }

    static func canTranslate(_ app: NSRunningApplication?) -> Bool {
        BrowserLink.browser(app?.bundleIdentifier).map { !$0.isSafari } ?? false
    }

    func start() {
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.step() else { return }
                try? await Task.sleep(for: .milliseconds(wait))
            }
        }
    }

    /// The page stays translated: only loading it again would bring the original back, and that
    /// could lose what someone typed in it.
    func stop() {
        ticket.cancel()
        loop?.cancel()
        loop = nil
        isBusyChanged?(false)
        // A look that is still under way must not switch it on again.
        isBusyChanged = nil
        for pid in used { BrowserMenu.finish(pid) }
    }

    private func step() async -> Int {
        guard let app = NSWorkspace.shared.frontmostApplication, Self.canTranslate(app) else { isBusyChanged?(false); return 400 }
        let pid = app.processIdentifier
        used.insert(pid)
        guard let page = await BrowserMenu.look(pid, target: target, readsText: false, ticket: ticket), !page.isPrivate, !settled.contains(Self.place(page)) else {
            isBusyChanged?(false)
            return 500
        }
        guard ticket.isValid else { return 300 }
        let place = Self.place(page)
        if since[place] == nil { since[place] = .now }
        // A page that never gets ready is the overlay's.
        guard Date.now.timeIntervalSince(since[place]!) < 15 else { return settle(place, "not ready") }
        isBusyChanged?(true)
        guard page.isLoaded, let read = await BrowserMenu.look(pid, target: target, readsText: true, ticket: ticket), read.address == page.address else { return 250 }
        guard !read.isPrivate else { return settle(place, "private") }
        guard read.all > 0 else { return 250 }
        // Already in the right language, perhaps because the browser translates by itself.
        guard read.isForeign else { return settle(place, "nothing to do") }

        // A menu must not open under someone's hand.
        for _ in 0..<40 where BrowserMenu.isInUse && ticket.isValid { try? await Task.sleep(for: .milliseconds(100)) }
        guard ticket.isValid, !BrowserMenu.isInUse else { return 300 }
        tries[place, default: 0] += 1
        let outcome = await BrowserMenu.translate(pid, address: read.address, target: target, ticket: ticket)
        guard ticket.isValid else { return 300 }
        if outcome != .pressed {
            // The browser needs a moment after loading to know the language of a page, and a page
            // that changed is looked at anew. Neither goes on for ever.
            if outcome == .noEntry || outcome == .changed, tries[place, default: 0] < 2 { return 1200 }
            return settle(place, outcome.rawValue)
        }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(200))
            guard ticket.isValid else { return 300 }
            guard let now = await BrowserMenu.look(pid, target: target, readsText: true, ticket: ticket) else { continue }
            if now.address != read.address || now.isPrivate || now.all > 0 && !now.isForeign { return settle(place, "translated") }
        }
        return settle(place, "pressed, no change seen")
    }

    private static func place(_ page: BrowserMenu.Page) -> String { String(page.address.prefix { $0 != "#" }) }

    private func settle(_ place: String, _ how: String) -> Int {
        guard ticket.isValid else { return 300 }
        settled.insert(place)
        since[place] = nil
        // No address and no text: only what happened.
        Self.log.info("Page: \(how, privacy: .public)")
        isBusyChanged?(false)
        return 500
    }
}
