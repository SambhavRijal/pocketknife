import AppKit
import Observation
import PocketknifeKit

/// Runs Screen Translate: reads every display, translates what isn't already in the target
/// language, and paints the translation over the original, in place.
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
    @ObservationIgnored private var pill: TranslationControlPill?
    @ObservationIgnored private var loop: Task<Void, Never>?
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

        loop = Task { [weak self] in
            var first = true
            while let self, self.isActive, !Task.isCancelled {
                if #available(macOS 15.0, *) {
                    await self.pass(first: first)
                }
                first = false
                guard self.isLive, self.isActive else { break }
                try? await Task.sleep(for: .seconds(self.settings.liveInterval))
            }
        }
    }

    func dismiss() {
        guard isActive else { return }
        isActive = false
        isWorking = false
        isPeeking = false
        loop?.cancel()
        loop = nil
        removeMonitors()
        for overlay in overlays.values { overlay.fadeOut() }
        overlays.removeAll()
        pill?.close()
        pill = nil
        TranslateMenuBarItem.shared.refresh()
    }

    // MARK: One pass

    @available(macOS 15.0, *)
    private func pass(first: Bool) async {
        isWorking = true
        defer { isWorking = false }

        let target = settings.targetLanguage
        let readings: [ScreenReading]
        do {
            readings = try await ScreenReader.readAllScreens(sourceLanguage: settings.sourceLanguage)
        } catch {
            guard isActive else { return }
            Toast.shared.show("Couldn't read the screen", message: error.localizedDescription, symbol: "exclamationmark.triangle.fill")
            dismiss()
            return
        }
        guard isActive, !Task.isCancelled else { return }

        // What needs translating, grouped by language.
        var byLanguage: [String: [String]] = [:]
        for reading in readings {
            for block in reading.blocks {
                guard let language = block.language, !Self.sameLanguage(language, target) else { continue }
                if cache[key(language, target, block.text)] == nil {
                    byLanguage[language, default: []].append(block.text)
                }
            }
        }

        var missing: [String] = []
        for (language, texts) in byLanguage {
            guard await isInstalled(language, target) else {
                missing.append(language)
                continue
            }
            let unique = Array(Set(texts))
            do {
                let translated = try await TranslationEngine.shared.translate(unique, from: language, to: target)
                for (source, result) in zip(unique, translated) {
                    cache[key(language, target, source)] = result
                }
            } catch {
                // One language failing shouldn't hide the rest.
                continue
            }
        }
        guard isActive, !Task.isCancelled else { return }

        // Paint.
        var count = 0
        var languages: Set<String> = []
        for reading in readings {
            let blocks: [TranslatedBlock] = reading.blocks.compactMap { block in
                guard let language = block.language, !Self.sameLanguage(language, target),
                      let text = cache[key(language, target, block.text)],
                      text.trimmingCharacters(in: .whitespacesAndNewlines) != block.text else { return nil }
                languages.insert(language)
                return TranslatedBlock(block: block, translation: text, matchColors: settings.matchColors)
            }
            count += blocks.count
            overlay(for: reading.screen).show(blocks)
        }
        translatedCount = count
        sourceNames = languages.map { ScreenTranslateSettings.name(of: $0) }.sorted()

        let newlyMissing = missing.filter { !warnedAbout.contains($0) }
        if !newlyMissing.isEmpty {
            warnedAbout.formUnion(newlyMissing)
            let names = newlyMissing.map { ScreenTranslateSettings.name(of: $0) }.joined(separator: ", ")
            Toast.shared.show("Download \(names) to translate it",
                              message: "Settings ▸ Screen Translate ▸ Languages. Translation runs on your Mac, so each language is downloaded once.",
                              symbol: "arrow.down.circle.fill", duration: 4)
        }

        if first {
            if count == 0 && !isLive {
                if missing.isEmpty {
                    Toast.shared.show("Nothing to translate", message: "Everything on screen is already in \(ScreenTranslateSettings.name(of: target)).", symbol: "translate")
                }
                dismiss()
                return
            }
            if !isLive { installSnapshotDismissal() }
        }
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
    }

    static func sameLanguage(_ a: String, _ b: String) -> Bool {
        Locale.Language(identifier: a).languageCode == Locale.Language(identifier: b).languageCode
    }

    // MARK: Windows

    private func overlay(for screen: NSScreen) -> TranslationOverlayWindow {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        if let existing = overlays[id] {
            existing.setFrame(screen.frame, display: false)
            return existing
        }
        let window = TranslationOverlayWindow(screen: screen)
        overlays[id] = window
        return window
    }

    private func showPill() {
        pill?.close()
        pill = TranslationControlPill()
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
    }

    private func removeMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
    }
}
