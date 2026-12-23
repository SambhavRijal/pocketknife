import AppKit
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
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    /// "source|target|text" → translation, so Live mode only translates what's new.
    @ObservationIgnored private var cache: [String: String] = [:]
    @ObservationIgnored private var availability: [String: Bool] = [:]
    @ObservationIgnored private var warnedAbout: Set<String> = []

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
        if cache.count > 4000 { cache.removeAll() }
        TranslateMenuBarItem.shared.refresh()
        installPeekMonitors()
        showPill()

        starting = Task { [weak self] in
            await self?.startDisplays(live: live)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in ScreenTranslator.shared.restart() }
        }
    }

    /// Applies changed settings or displays right away.
    func restart() {
        guard isActive else { return }
        let live = isLive
        dismiss()
        start(live: live)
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
                // Captured in the display's own colours, so nothing shifts when the overlay appears.
                let space = CGColorSpace(name: screen.canRepresent(.p3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
                let translator = DisplayTranslator(options: options, colorSpace: space) { blocks in
                    await ScreenTranslator.shared.translate(blocks)
                }
                translator.present = { [weak overlay, weak translator] frame, placements in
                    Task { @MainActor in
                        overlay?.show(frame, placements)
                        translator?.presented()
                    }
                }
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

    private func fail(_ error: Error) {
        guard isActive else { return }
        Toast.shared.show("Couldn't read the screen", message: error.localizedDescription, symbol: "exclamationmark.triangle.fill")
        dismiss()
    }

    private func update(_ status: DisplayTranslator.Status, for id: CGDirectDisplayID) {
        guard isActive, displays[id] != nil else { return }
        statuses[id] = status
        translatedCount = statuses.values.map(\.translated).reduce(0, +)
        sourceNames = Set(statuses.values.flatMap(\.languages)).map { ScreenTranslateSettings.name(of: $0) }.sorted()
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

    /// Answers one display's batch. A nil answer leaves the text alone; a missing one is asked
    /// for again on the next read.
    private func translate(_ blocks: [ScreenTextBlock]) async -> [String: String?] {
        guard #available(macOS 15.0, *) else { return [:] }
        let target = settings.targetLanguage
        var answers: [String: String?] = [:]
        var missing: [String] = []
        for (language, group) in Dictionary(grouping: blocks, by: { $0.language ?? "" }) where !language.isEmpty {
            let texts = Array(Set(group.map(\.text)))
            guard await isInstalled(language, target) else {
                missing.append(language)
                for text in texts { answers.updateValue(nil, forKey: text) }
                continue
            }
            let new = texts.filter { cache[key(language, target, $0)] == nil }
            if !new.isEmpty, let translated = try? await TranslationEngine.shared.translate(new, from: language, to: target) {
                for (source, result) in zip(new, translated) { cache[key(language, target, source)] = result }
            }
            for text in texts {
                guard let result = cache[key(language, target, text)]?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
                answers.updateValue(result.isEmpty || result == text ? nil : result, forKey: text)
            }
        }
        warn(about: missing)
        return answers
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

    private func key(_ source: String, _ target: String, _ text: String) -> String {
        "\(source)|\(target)|\(text)"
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
