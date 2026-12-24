import AppKit
import ApplicationServices
import Observation
import PocketknifeKit
import SwiftUI

/// Asks once who is to translate web pages, with a page in front, and waits for the one permission
/// that needs. Also leads through setting up the script way, for those who choose it in Settings.
/// Nothing is switched on without a click, and the overlay translates in the meantime.
@Observable
@MainActor
final class PageSetup {
    static let shared = PageSetup()

    enum Step: Equatable {
        /// The browser's Google Translate, or everything on this Mac?
        case question
        /// Pressing the browser's own entry needs Accessibility.
        case accessibility
        case offer
        /// macOS is asking, or said no before.
        case permission(isRefused: Bool)
        case scripts
        case done
    }

    private(set) var browser: BrowserLink.Browser?
    private(set) var step = Step.offer

    @ObservationIgnored private var card: PageSetupCard?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?
    @ObservationIgnored private var offering: Task<Void, Never>?

    private init() {}

    // MARK: When to offer

    func start() {
        closing?.cancel()
        if observer == nil {
            observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in PageSetup.shared.offerSoon() }
            }
        }
        offerSoon()
    }

    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        offering?.cancel()
        // A setup that was begun is finished. An offer goes, unless translating only starts again.
        guard card != nil, step == .offer || step == .question else { return }
        close(after: 0.4)
    }

    /// A moment after the translation is up. Without an answer it comes back another day, and after
    /// three times everything simply stays on this Mac.
    private func offerSoon() {
        offering?.cancel()
        guard #available(macOS 15.0, *), ScreenTranslateSettings.shared.browserPages == .undecided else { return }
        offering = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            let app = NSWorkspace.shared.frontmostApplication
            guard !Task.isCancelled, let self, self.card == nil, ScreenTranslateSettings.shared.browserPages == .undecided,
                  BrowserTranslation.canTranslate(app), let browser = BrowserLink.browser(app?.bundleIdentifier) else { return }
            let asked = UserDefaults.standard.integer(forKey: Self.askedKey)
            guard Date.now.timeIntervalSince1970 >= UserDefaults.standard.double(forKey: Self.nextKey) else { return }
            guard asked < 3 else { ScreenTranslateSettings.shared.browserPages = .onMac; return }
            UserDefaults.standard.set(asked + 1, forKey: Self.askedKey)
            Self.askAgain(inDays: 1)
            self.show(browser, .question)
        }
    }

    private static let askedKey = "screenTranslate.pages.asked", nextKey = "screenTranslate.pages.nextAsk"
    private static func askAgain(inDays days: Double) { UserDefaults.standard.set(Date.now.timeIntervalSince1970 + days * 86400, forKey: nextKey) }

    /// Closed without choosing: in three days, and then once more after two weeks.
    func decideLater() {
        Self.askAgain(inDays: UserDefaults.standard.integer(forKey: Self.askedKey) < 2 ? 3 : 14)
        close()
    }

    func keepOnMac() {
        ScreenTranslateSettings.shared.browserPages = .onMac
        close()
    }

    func useGoogle() {
        ScreenTranslateSettings.shared.browserPages = .google
        if AXIsProcessTrusted() { close() } else { go(.accessibility) }
    }

    /// Chosen in Settings, or the permission was taken away since.
    func askForAccessibility() {
        guard !AXIsProcessTrusted() else { return }
        browser = nil
        show(nil, .accessibility)
        requestAccessibility()
    }

    /// macOS shows its own question or its settings, and the switch is noticed by itself.
    func requestAccessibility() {
        waiting?.cancel()
        waiting = Task { [weak self] in
            await Permissions.shared.request(.accessibility)
            for _ in 0..<600 {
                guard !Task.isCancelled else { return }
                if AXIsProcessTrusted() {
                    ScreenTranslator.shared.pagesChanged()
                    self?.go(.done)
                    self?.close(after: 2.5)
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
            if !Task.isCancelled { self?.close() }
        }
    }

    // MARK: What is known about each browser

    func isReady(_ id: String?) -> Bool { id.map { UserDefaults.standard.bool(forKey: "screenTranslate.pages.ready.\($0)") } ?? false }

    func worked(_ browser: BrowserLink.Browser) { UserDefaults.standard.set(true, forKey: "screenTranslate.pages.ready.\(browser.id)") }

    func failed(_ browser: BrowserLink.Browser, _ failure: BrowserLink.Failure) {
        UserDefaults.standard.removeObject(forKey: "screenTranslate.pages.ready.\(browser.id)")
    }

    // MARK: Steps

    /// The script way, from Settings.
    func setUp(_ browser: BrowserLink.Browser) {
        show(browser, .offer)
        begin()
    }

    func begin() {
        guard let browser else { return }
        closing?.cancel()
        waiting?.cancel()
        waiting = Task { [weak self] in
            guard let self else { return }
            // The first look finds out what is missing.
            if await self.look(browser) { return }
            if self.step == .permission(isRefused: false) {
                _ = await BrowserLink.ask(browser)
            }
            // Then it is noticed by itself, for as long as someone may need to find the switch.
            for _ in 0..<600 {
                guard !Task.isCancelled else { return }
                if await self.look(browser) { return }
                try? await Task.sleep(for: .seconds(1))
            }
            if !Task.isCancelled { self.close() }
        }
    }

    /// Whether everything is switched on now.
    private func look(_ browser: BrowserLink.Browser) async -> Bool {
        do {
            try await BrowserLink.check(browser)
            guard !Task.isCancelled else { return true }
            worked(browser)
            ScreenTranslateSettings.shared.translatesPages = true
            ScreenTranslator.shared.pagesReady(in: browser)
            go(.done)
            close(after: 3)
            return true
        } catch {
            guard !Task.isCancelled else { return true }
            switch error as? BrowserLink.Failure {
            case .notAsked: go(.permission(isRefused: false))
            case .notAllowed: go(.permission(isRefused: true))
            case .scriptsOff: go(.scripts)
            default: if step == .offer { go(.scripts) } // no page is open to try it in
            }
            return false
        }
    }

    private func go(_ new: Step) {
        guard step != new else { return }
        step = new
        card?.fit()
    }

    private func show(_ browser: BrowserLink.Browser?, _ step: Step) {
        waiting?.cancel()
        closing?.cancel()
        self.browser = browser
        self.step = step
        card?.close()
        card = PageSetupCard()
    }

    func close(after seconds: Double = 0) {
        closing?.cancel()
        closing = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled, let self else { return }
            self.waiting?.cancel()
            self.card?.close()
            self.card = nil
        }
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) }
    }
}

/// The card, in the top right corner. It never takes the keyboard from the browser.
@MainActor
private final class PageSetupCard: NSPanel {
    private let hosting = NSHostingView(rootView: AnyView(PageSetupView().pkAccent()))

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Above the overlay, and not in the picture it is made from.
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        contentView = hosting
        fit()
        orderFrontRegardless()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func fit() {
        // Once the new step is laid out.
        DispatchQueue.main.async { [self] in
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            let screen = frame.isEmpty ? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main : self.screen
            guard let visible = screen?.visibleFrame else { return }
            setFrame(NSRect(x: visible.maxX - size.width - 8, y: visible.maxY - size.height - 8, width: size.width, height: size.height), display: true)
        }
    }
}

private struct PageSetupView: View {
    private let setup = PageSetup.shared

    var body: some View {
        let name = setup.browser?.name ?? "The browser"
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                icon.frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title(name)).font(.system(size: 13, weight: .semibold))
                    Text(text(name))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if setup.step == .question {
                        Text("Pocketknife doesn't start it on pages it recognises as login, bank, mail or payment pages. Those are translated on this Mac.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let menu = setup.browser?.menu, setup.step == .scripts {
                        Text(menu)
                            .font(.system(size: 12, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 2)
                        Text("This lets any app you allow to control \(name) run scripts in its pages. You can turn it off at any time.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if setup.step == .question {
                // Both the same, so neither is the one to press.
                HStack(spacing: 8) {
                    Button { setup.keepOnMac() } label: { Text("Keep It on This Mac").frame(maxWidth: .infinity) }
                    Button { setup.useGoogle() } label: { Text("Use Google Translate").frame(maxWidth: .infinity) }
                }
                HStack {
                    Text("You can change this in Settings.").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Not Now") { setup.decideLater() }.buttonStyle(.link).font(.system(size: 11))
                }
            } else if setup.step != .done {
                HStack(spacing: 8) {
                    if isWaiting {
                        ProgressView().controlSize(.small)
                        Text("Waiting for you").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    buttons
                }
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .pkSurface(cornerRadius: 18, floating: true)
        .padding(12) // room for the shadow
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
    }

    private var isWaiting: Bool { setup.step != .offer && setup.step != .question && setup.step != .accessibility }

    @ViewBuilder private var icon: some View {
        if setup.step == .done {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(.green)
        } else if let id = setup.browser?.id, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable()
        } else {
            Image(systemName: "safari").font(.system(size: 18))
        }
    }

    private func title(_ name: String) -> String {
        switch setup.step {
        case .question: "Let \(name) translate web pages?"
        case .accessibility: "Allow Pocketknife to press Translate"
        case .offer: "Make \(name) pages look like the original"
        case .permission(let isRefused): isRefused ? "Allow Pocketknife to control \(name)" : "Press Allow when macOS asks"
        case .scripts: "One switch left in \(name)"
        case .done: "All set"
        }
    }

    private func text(_ name: String) -> String {
        switch setup.step {
        case .question: "\(name)'s Google Translate keeps a page's own fonts and layout, and sends its text to Google. Screen Translate can also do it on this Mac, drawn over the page."
        case .accessibility: "Screen Translate presses the browser's own Translate button for you. macOS asks for your permission once: turn on Pocketknife in the Accessibility list."
        case .offer: "Screen Translate can replace a page's own text, so its fonts, buttons and layout stay the same. It takes two short steps, and the text stays on your Mac."
        case .permission(let isRefused): isRefused ? "Turn on \(name) under Pocketknife in System Settings ▸ Privacy & Security ▸ Automation." : "It lets Pocketknife read and replace the text of the page you're looking at."
        case .scripts: "In \(name)'s menu bar, turn on:"
        case .done: "Most web pages are now translated in their own fonts and layout."
        }
    }

    @ViewBuilder private var buttons: some View {
        switch setup.step {
        case .question:
            EmptyView() // side by side, above
        case .accessibility:
            Button("Not Now") { setup.close() }
            Button("Continue") { setup.requestAccessibility() }.buttonStyle(.borderedProminent)
        case .offer:
            Button("Not Now") { setup.close() }
            Button("Set Up") { setup.begin() }.buttonStyle(.borderedProminent)
        case .permission(let isRefused):
            Button("Cancel") { setup.close() }
            if isRefused { Button("Open System Settings") { setup.openAutomationSettings() }.buttonStyle(.borderedProminent) }
        case .scripts:
            Button("Cancel") { setup.close() }
        case .done:
            EmptyView()
        }
    }
}

/// Settings ▸ Screen Translate ▸ Browsers: each installed browser and whether it is set up.
struct BrowsersSection: View {
    @Bindable private var settings = ScreenTranslateSettings.shared
    private let setup = PageSetup.shared

    private var installed: [BrowserLink.Browser] {
        BrowserLink.browsers.filter { $0.takesScripts && NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }
    }

    var body: some View {
        Section {
            Picker("Web pages in Chrome, Dia and similar", selection: $settings.browserPages) {
                if settings.browserPages == .undecided { Text("Ask me").tag(ScreenTranslateSettings.BrowserPages.undecided) }
                Text("Browser's Google Translate").tag(ScreenTranslateSettings.BrowserPages.google)
                Text("On this Mac").tag(ScreenTranslateSettings.BrowserPages.onMac)
            }
            .onChange(of: settings.browserPages) { _, new in if new == .google { setup.askForAccessibility() } }
            if settings.browserPages == .google, !Permissions.shared.isGranted(.accessibility) {
                LabeledContent("Needs Accessibility") { Button("Allow…") { setup.askForAccessibility() } }
            }
            if settings.browserPages != .google {
                DisclosureGroup("Advanced") {
                    Toggle("Replace page text with scripts", isOn: $settings.translatesPages)
                    ForEach(installed, id: \.id) { browser in
                        LabeledContent(browser.name) {
                            if setup.isReady(browser.id) {
                                Text("Ready").foregroundStyle(.secondary)
                            } else {
                                Button("Set Up…") { setup.setUp(browser) }
                            }
                        }
                    }
                    Text("Keeps a page's own fonts and layout with everything translated on this Mac. It needs a developer setting in the browser, Allow JavaScript from Apple Events, which lets any app you allow to control the browser run scripts in its pages. What you type is never changed. If a site copies its own text into an edit field, check that field before saving.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Browsers")
        } footer: {
            Text(settings.browserPages == .google ? "In Live mode, Pocketknife starts the browser's translation, which sends the page's text to Google. Screen Translate does the pictures. Pocketknife doesn't start it on pages with a password field, or that it recognises as login, bank, mail, payment or account pages. It can miss one, and the browser may go on by itself when you follow a link from a translated page. A page stays translated until you reload it." : "Web pages are translated on this Mac, drawn over the page. The browser's Google Translate keeps a page's own fonts and layout, but sends its text to Google.")
        }
    }
}
