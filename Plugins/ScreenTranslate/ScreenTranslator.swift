import AppKit
import ApplicationServices
import Observation
import PocketknifeKit
import ScreenCaptureKit

/// Runs Screen Translate: one `DisplayTranslator` per display, all sharing the same translations,
/// languages and control pill.
@Observable
@MainActor
final class ScreenTranslator {
    static let shared = ScreenTranslator()

    /// The overlay is up (or the first read is still running).
    private(set) var isActive = false
    private(set) var isLive = false
    private(set) var isWorking = false
    /// Languages found on screen in the last pass, for the control pill ("Japanese → English").
    private(set) var sourceNames: [String] = []
    private(set) var translatedCount = 0
    /// ⌥ is held: show the original underneath.
    private(set) var isPeeking = false

    @ObservationIgnored private var overlays: [CGDirectDisplayID: TranslationOverlayWindow] = [:]
    @ObservationIgnored private var displays: [CGDirectDisplayID: DisplayTranslator] = [:]
    @ObservationIgnored private var statuses: [CGDirectDisplayID: DisplayTranslator.Status] = [:]
    @ObservationIgnored private var pill: TranslationControlPill?
    @ObservationIgnored private var pillTimer: Task<Void, Never>?
    @ObservationIgnored private var starting: Task<Void, Never>?
    /// Pocketknife windows that hide from captures (the Dynamic Island), lifted above the overlay.
    @ObservationIgnored private var lifted: [(window: NSWindow, level: NSWindow.Level)] = []
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    /// The displays as they were when translating started.
    @ObservationIgnored private var screens: [String] = []
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var availability: [String: Bool] = [:]
    @ObservationIgnored private var warnedAbout: Set<String> = []
    @ObservationIgnored private var suggested: Set<String> = []

    @ObservationIgnored private var windowMap: WindowMap?
    @ObservationIgnored private var windowWatch: Task<Void, Never>?

    @ObservationIgnored private var pages: Any?
    @ObservationIgnored private var browser: Any?
    @ObservationIgnored private var pageLanguages: Set<String> = []
    @ObservationIgnored private var isPageBusy = false

    private let settings = ScreenTranslateSettings.shared

    private init() {}

    // MARK: Starting and stopping

    func toggle(live: Bool? = nil) {
        if isActive {
            dismiss()
        } else {
            start(live: live ?? (settings.mode == .live))
        }
    }

    func start(live: Bool) {
        guard #available(macOS 15.0, *) else {
            Toast.shared.show("Screen Translate needs macOS 15", message: "It uses Apple's on-device translation, added in macOS Sequoia.", symbol: "exclamationmark.triangle.fill")
            return
        }
        guard !isActive else { return }
        PocketknifeHost.dismissPopover()
        isActive = true
        isLive = live
        translatedCount = 0
        sourceNames = []
        warnedAbout = []
        screens = Self.layout()
        TranslationDesk.shared.trim()
        warmUp()
        TranslateMenuBarItem.shared.refresh()
        installPeekMonitors()
        showPill()

        if live {
            startBrowser()
            PageSetup.shared.start()
        }
        starting = Task { [weak self] in
            await self?.startDisplays(live: live)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            // Also sent for brightness and HDR changes, which move nothing.
            Task { @MainActor in
                if ScreenTranslator.shared.screens != Self.layout() { ScreenTranslator.shared.restart() }
            }
        }
    }

    private static func layout() -> [String] {
        NSScreen.screens.map { "\(displayID(of: $0)) \($0.frame) \($0.backingScaleFactor)" }
    }

    /// Applies changed settings or displays right away.
    func restart() {
        guard isActive else { return }
        let live = isLive
        dismiss()
        start(live: live)
    }

    /// Who translates web pages was changed, or can work only now. The overlay goes on meanwhile.
    func pagesChanged() {
        guard #available(macOS 15.0, *), isActive, isLive else { return }
        stopBrowser()
        startBrowser()
    }

    @available(macOS 15.0, *)
    private func startBrowser() {
        if settings.browserPages == .google {
            guard browser == nil, AXIsProcessTrusted() else { return }
            let own = BrowserTranslation(target: settings.targetLanguage)
            own.isBusyChanged = { [weak self] in self?.pageIsBusy($0) }
            browser = own
            // The browser goes first, or the overlay would draw on the page for a moment.
            pageIsBusy(BrowserTranslation.canTranslate(NSWorkspace.shared.frontmostApplication))
            own.start()
        } else if settings.translatesPages, pages == nil { startPages() }
    }

    @available(macOS 15.0, *)
    private func stopBrowser() {
        (browser as? BrowserTranslation)?.stop()
        (pages as? PageTranslator)?.stop()
        browser = nil
        pages = nil
        pageLanguages = []
        pageIsBusy(false)
    }

    private func pageIsBusy(_ busy: Bool) {
        guard busy != isPageBusy else { return }
        isPageBusy = busy
        for display in displays.values { display.setWaiting(busy) }
    }

    func pagesReady(in browser: BrowserLink.Browser) {
        guard #available(macOS 15.0, *) else { return }
        (pages as? PageTranslator)?.retry(browser)
    }

    func dismiss() {
        guard isActive else { return }
        isActive = false
        isWorking = false
        isPeeking = false
        starting?.cancel()
        starting = nil
        pillTimer?.cancel()
        pillTimer = nil
        removeMonitors()
        if #available(macOS 15.0, *) {
            stopBrowser()
            TranslationDesk.shared.cancelAll()
        }
        windowWatch?.cancel()
        windowWatch = nil
        PageSetup.shared.stop()
        for display in displays.values { display.stop() }
        displays.removeAll()
        statuses.removeAll()
        for overlay in overlays.values { overlay.dismiss() }
        overlays.removeAll()
        for item in lifted { item.window.level = item.level }
        lifted.removeAll()
        pill?.close()
        pill = nil
        TranslateMenuBarItem.shared.refresh()
    }

    // MARK: Web pages

    /// In a browser the page's own text is translated. The overlay does the rest: pictures, video,
    /// other apps, and browsers that don't allow it.
    @available(macOS 15.0, *)
    private func startPages() {
        let target = settings.targetLanguage
        let pages = PageTranslator(source: settings.sourceLanguage, target: target) { [weak self] items, language, answer in
            Task {
                guard let self, await self.isInstalled(language, target) else {
                    self?.warn(about: [language])
                    for item in items { answer(item.id, nil) }
                    return
                }
                guard self.isActive else { return }
                PageText.shared.translate(items, from: language, to: target, answer: answer)
            }
        }
        pages.isBusyChanged = { [weak self] in self?.pageIsBusy($0) }
        pages.found = { [weak self] language in
            guard let self, self.pageLanguages.insert(language).inserted else { return }
            self.sourceNames = self.pageLanguages.union(self.statuses.values.flatMap(\.languages)).map { ScreenTranslateSettings.name(of: $0) }.sorted()
        }
        pages.failed = { browser, failure in PageSetup.shared.failed(browser, failure) }
        pages.worked = { browser in PageSetup.shared.worked(browser) }
        self.pages = pages
        // Where pages worked before they go first, or the overlay would draw on them for a moment.
        // Everywhere else the overlay starts at once.
        pageIsBusy(PageSetup.shared.isReady(NSWorkspace.shared.frontmostApplication?.bundleIdentifier))
        pages.start()
    }

    // MARK: Displays

    private enum StartError: LocalizedError {
        case noDisplays, overlayNotReady
        var errorDescription: String? {
            switch self {
            case .noDisplays: "Couldn't find any displays to read."
            case .overlayNotReady: "The translation window didn't open. Try again."
            }
        }
    }

    @available(macOS 15.0, *)
    private func startDisplays(live: Bool) async {
        isWorking = true
        for screen in NSScreen.screens {
            let overlay = TranslationOverlayWindow(screen: screen)
            overlays[Self.displayID(of: screen)] = overlay
            overlay.orderFrontRegardless()
        }
        watchWindows()
        for window in NSApp.windows where window.isVisible && window.sharingType == .none {
            lifted.append((window, window.level))
            window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        }
        do {
            // The overlay must never be in its own picture, so wait until macOS lists it.
            let own = Set((overlays.values.map(\.windowNumber) + [pill?.windowNumber ?? 0]).filter { $0 > 0 }.map { CGWindowID($0) })
            var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            for _ in 0..<20 where !own.isSubset(of: Set(content.windows.map(\.windowID))) {
                try await Task.sleep(for: .milliseconds(50))
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            }
            guard isActive, !Task.isCancelled else { return }
            let excluded = content.windows.filter { own.contains($0.windowID) }
            guard excluded.count == own.count else { throw StartError.overlayNotReady }

            let options = DisplayTranslator.Options(
                sourceLanguage: settings.sourceLanguage, targetLanguage: settings.targetLanguage,
                matchColors: settings.matchColors, interval: settings.liveInterval, readsOnce: !live)
            for screen in NSScreen.screens {
                let id = Self.displayID(of: screen)
                guard let display = content.displays.first(where: { $0.displayID == id }), let overlay = overlays[id] else { continue }
                // sRGB on every display: telling pictures from letters depends on the colours, and
                // macOS converts them back exactly when the overlay is drawn.
                let space = CGColorSpace(name: CGColorSpace.sRGB)!
                let translator = DisplayTranslator(options: options, colorSpace: space) { texts, language, deliver in
                    ScreenTranslator.shared.translate(texts, from: language, owner: Int(id), deliver: deliver)
                }
                translator.forget = { TranslationDesk.shared.forget($0, owner: Int(id)) }
                translator.present = { [weak overlay, weak translator] frame, placements in
                    Task { @MainActor in
                        overlay?.show(frame, placements)
                        translator?.presented()
                    }
                }
                let place = CGDisplayBounds(id), scale = screen.backingScaleFactor
                translator.findWindows = { WindowMap().on(place).windows.map { .init(id: $0.id, rect: WindowMap.scaled($0.rect, scale)) } }
                translator.statusChanged = { status in
                    Task { @MainActor in ScreenTranslator.shared.update(status, for: id) }
                }
                translator.failed = { [weak translator] error in
                    Task { @MainActor in
                        guard let translator, ScreenTranslator.shared.displays[id] === translator else { return }
                        ScreenTranslator.shared.fail(error)
                    }
                }
                displays[id] = translator
                if isPageBusy { translator.setWaiting(true) }
                if let map = windowMap { apply(map, to: screen) }
                try await translator.start(display: display, size: screen.frame.size, scale: screen.backingScaleFactor, excluding: excluded)
                guard isActive, !Task.isCancelled else { translator.stop(); return }
            }
            guard !displays.isEmpty else { throw StartError.noDisplays }
            if !live { installSnapshotDismissal() }
        } catch {
            guard isActive, !Task.isCancelled else { return }
            fail(error)
        }
    }

    /// Only windows with translations in them are drawn over, and the menu bar never is. Asking
    /// where they are takes a moment, so it's done beside everything else.
    private func watchWindows() {
        windowMap = nil
        windowWatch = Task { [weak self] in
            var movedAt = Date.distantPast
            while !Task.isCancelled {
                let map = await Task.detached(priority: .userInitiated) { WindowMap() }.value
                guard let self, self.isActive, !Task.isCancelled else { return }
                if map != self.windowMap {
                    self.windowMap = map
                    movedAt = Date()
                    for screen in NSScreen.screens { self.apply(map, to: screen) }
                }
                try? await Task.sleep(for: .milliseconds(Date().timeIntervalSince(movedAt) < 0.5 ? 12 : 80))
            }
        }
    }

    private func apply(_ map: WindowMap, to screen: NSScreen) {
        let id = Self.displayID(of: screen), here = map.on(CGDisplayBounds(id)), scale = screen.backingScaleFactor
        overlays[id]?.windows = here.windows
        displays[id]?.setWindows(here.windows.map { .init(id: $0.id, rect: WindowMap.scaled($0.rect, scale)) }, quiet: here.quiet.map { WindowMap.scaled($0, scale) })
    }

    private func fail(_ error: Error) {
        guard isActive else { return }
        Toast.shared.show("Couldn't read the screen", message: error.localizedDescription, symbol: "exclamationmark.triangle.fill")
        dismiss()
    }

    private func update(_ status: DisplayTranslator.Status, for id: CGDirectDisplayID) {
        guard isActive, displays[id] != nil else { return }
        statuses[id] = status
        translatedCount = statuses.values.map(\.translated).reduce(0, +)
        sourceNames = pageLanguages.union(statuses.values.flatMap(\.languages)).map { ScreenTranslateSettings.name(of: $0) }.sorted()
        guard statuses.count == displays.count else { return }
        isWorking = false
        if translatedCount > 0 || isLive {
            if pillTimer == nil { hidePill(after: 2.5) }
        } else {
            if warnedAbout.isEmpty {
                Toast.shared.show("Nothing to translate", message: "Everything on screen is already in \(ScreenTranslateSettings.name(of: settings.targetLanguage)).", symbol: "translate")
            }
            dismiss()
        }
    }

    // MARK: Translating

    /// Loads the models before they are needed, so the first click is as quick as the next.
    func warmUp() {
        guard #available(macOS 15.0, *) else { return }
        let source = settings.sourceLanguage, target = settings.targetLanguage
        Task { await TranslationEngine.shared.warmUp(from: source, to: target) }
        DispatchQueue.global(qos: .userInitiated).async { ScreenReader.warmUp(sourceLanguage: source) }
    }

    /// Answers one display. Each text is delivered as soon as it's translated.
    private func translate(_ texts: [String], from language: String, owner: Int, deliver: @escaping @Sendable ([String: String?]) -> Void) {
        guard #available(macOS 15.0, *) else { return }
        let target = settings.targetLanguage
        Task {
            guard await isInstalled(language, target) else {
                warn(about: [language])
                deliver(Dictionary(uniqueKeysWithValues: texts.map { ($0, nil) }))
                return
            }
            guard isActive else { return }
            if !TranslationEngine.shared.isFast(from: language, to: target) { await suggestFast(language, target) }
            TranslationDesk.shared.translate(texts, from: language, to: target, owner: owner) { deliver($0) }
        }
    }

    /// Without the fast model every text takes a quarter of a second. Said once per language.
    @available(macOS 15.0, *)
    private func suggestFast(_ language: String, _ target: String) async {
        guard suggested.insert(language).inserted, await TranslationEngine.shared.fastAvailability(from: language, to: target) == .needsDownload else { return }
        Toast.shared.show("Make \(ScreenTranslateSettings.name(of: language)) instant",
                          message: "Download its fast model once in Settings ▸ Screen Translate ▸ Languages. Until then translations come in one by one.",
                          symbol: "bolt.fill", duration: 5)
    }

    private func warn(about missing: [String]) {
        let new = missing.filter { !warnedAbout.contains($0) }
        guard isActive, !new.isEmpty else { return }
        warnedAbout.formUnion(new)
        let names = new.map { ScreenTranslateSettings.name(of: $0) }.joined(separator: ", ")
        Toast.shared.show("Download \(names) to translate it",
                          message: "Settings ▸ Screen Translate ▸ Languages. Translation runs on your Mac, so each language is downloaded once.",
                          symbol: "arrow.down.circle.fill", duration: 4)
    }

    @available(macOS 15.0, *)
    private func isInstalled(_ source: String, _ target: String) async -> Bool {
        let pair = "\(source)|\(target)"
        if availability[pair] == true { return true }
        let installed = await TranslationEngine.shared.availability(from: source, to: target) == .installed
        availability[pair] = installed
        return installed
    }

    /// Forget cached availability (after downloading a language in Settings).
    func languagesChanged() {
        availability.removeAll()
        warnedAbout.removeAll()
        for display in displays.values { display.forgetSkipped() }
    }

    static func sameLanguage(_ a: String, _ b: String) -> Bool {
        ScreenReader.same(a, b)
    }

    // MARK: Windows

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    private func showPill() {
        pill?.close()
        pill = TranslationControlPill()
    }

    /// The pill only confirms that translation is on, then leaves, so nothing on screen gives the
    /// translation away. Holding ⌥ brings it back.
    private func hidePill(after seconds: Double) {
        pillTimer?.cancel()
        pillTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.pill?.setShown(false)
        }
    }

    // MARK: Events

    /// In Snapshot mode the translation is only true until something on screen moves.
    private func installSnapshotDismissal() {
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { _ in
            Task { @MainActor in ScreenTranslator.shared.dismiss() }
        }
        if let global { monitors.append(global) }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in ScreenTranslator.shared.dismiss() }
        }
    }

    /// Hold ⌥ to see the original underneath.
    private func installPeekMonitors() {
        let handler: (NSEvent) -> Void = { event in
            let peeking = event.modifierFlags.contains(.option)
            Task { @MainActor in ScreenTranslator.shared.setPeeking(peeking) }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { handler($0); return $0 }) {
            monitors.append(local)
        }
    }

    private func setPeeking(_ peeking: Bool) {
        guard isActive, peeking != isPeeking else { return }
        isPeeking = peeking
        for overlay in overlays.values { overlay.setPeeking(peeking) }
        if #available(macOS 15.0, *) { (pages as? PageTranslator)?.setPeeking(peeking) }
        if peeking {
            pillTimer?.cancel()
            pill?.setShown(true)
        } else {
            hidePill(after: 2.5)
        }
    }

    private func removeMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }
}
