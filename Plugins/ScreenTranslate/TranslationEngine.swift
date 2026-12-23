import AppKit
import SwiftUI
import Translation

/// Apple's on-device translation (the engine behind the Translate app and Safari).
/// Nothing leaves the Mac, and it works offline once a language is downloaded.
///
/// macOS 15 only hands out a `TranslationSession` through SwiftUI's `.translationTask`, so the
/// engine keeps an invisible 1 pt window with that modifier and feeds it one batch at a time.
/// On macOS 26 a session can be made directly, and that's used instead.
@available(macOS 15.0, *)
@MainActor
final class TranslationEngine {
    static let shared = TranslationEngine()

    enum EngineError: LocalizedError {
        case timedOut
        var errorDescription: String? { "Translation didn't answer in time." }
    }

    private let host = TranslationHost()
    private var window: NSPanel?
    private var tail: Task<Void, Never>?

    private init() {}

    // MARK: Availability

    enum Availability { case installed, needsDownload, unsupported }

    /// Pairs whose fast model is on this Mac. Since macOS 26.4 there are two: the default one
    /// takes a quarter of a second for every text, the fast one a fiftieth.
    private var fast: Set<String> = []
    private var checked: Set<String> = []

    func isFast(from source: String, to target: String) -> Bool { fast.contains("\(source)|\(target)") }

    /// Can it be translated at all, with either model?
    func availability(from source: String, to target: String) async -> Availability {
        await refreshFast(from: source, to: target)
        if isFast(from: source, to: target) { return .installed }
        return Self.simple(await LanguageAvailability().status(from: Locale.Language(identifier: source), to: Locale.Language(identifier: target)))
    }

    /// The fast model on its own. nil before macOS 26.4, where there is no choice.
    func fastAvailability(from source: String, to target: String) async -> Availability? {
        guard #available(macOS 26.4, *) else { return nil }
        return Self.simple(await LanguageAvailability(preferredStrategy: .lowLatency)
            .status(from: Locale.Language(identifier: source), to: Locale.Language(identifier: target)))
    }

    private static func simple(_ status: LanguageAvailability.Status) -> Availability {
        switch status {
        case .installed: .installed
        case .supported: .needsDownload
        default: .unsupported
        }
    }

    private func refreshFast(from source: String, to target: String) async {
        let pair = "\(source)|\(target)"
        if await fastAvailability(from: source, to: target) == .installed {
            if fast.insert(pair).inserted { sessions[pair] = nil }
        } else if fast.remove(pair) != nil {
            sessions[pair] = nil
        }
        checked.insert(pair)
    }

    /// Loads the model ahead of time; the first translation otherwise waits for it.
    func warmUp(from source: String, to target: String) async {
        guard source != "auto", await availability(from: source, to: target) == .installed else { return }
        try? await translate(["1"], from: source, to: target) { _, _ in }
    }

    // MARK: Translating

    /// Sessions are kept: making one costs more than translating a sentence.
    private var sessions: [String: TranslationSession] = [:]

    /// Translates a batch and hands over each answer as soon as it's there. One batch at a time.
    func translate(_ texts: [String], from source: String, to target: String, each: @escaping @MainActor (Int, String) -> Void) async throws {
        guard !texts.isEmpty else { return }
        let previous = tail
        let job = Task { @MainActor () throws in
            await previous?.value
            try await self.run(texts, from: source, to: target, each: each)
        }
        tail = Task { _ = try? await job.value }
        try await job.value
    }

    private func run(_ texts: [String], from source: String, to target: String, each: @escaping @MainActor (Int, String) -> Void) async throws {
        let sourceLanguage = Locale.Language(identifier: source)
        let targetLanguage = Locale.Language(identifier: target)
        let pair = "\(source)|\(target)"
        if !checked.contains(pair) { await refreshFast(from: source, to: target) }
        let requests = texts.enumerated().map {
            TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
        }

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            // macOS's translation service can stop answering, for example while another app uses it.
            // Then a new session gets what is still missing.
            var left = Set(texts.indices)
            for attempt in 0..<2 {
                let session = session(for: pair, sourceLanguage, targetLanguage)
                do {
                    try await collect(session, requests.enumerated().filter { left.contains($0.offset) }.map(\.element), patience: attempt == 0 ? 4 : 8) { index, answer in
                        if left.remove(index) != nil { each(index, answer) }
                    }
                    return
                } catch {
                    sessions[pair] = nil // start afresh next time
                    guard attempt == 0, error is EngineError, !left.isEmpty else { throw error }
                }
            }
            return
        }
        #endif

        ensureWindow()
        let id = UUID()
        let answers: [String] = try await withCheckedThrowingContinuation { continuation in
            host.start(.init(id: id, requests: requests, fallback: texts, continuation: continuation),
                       source: sourceLanguage, target: targetLanguage)
            Task { @MainActor [host] in
                try? await Task.sleep(for: .seconds(20))
                host.fail(EngineError.timedOut, only: id)
            }
        }
        for (index, answer) in answers.enumerated() { each(index, answer) }
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private func session(for pair: String, _ source: Locale.Language, _ target: Locale.Language) -> TranslationSession {
        if let known = sessions[pair] { return known }
        let session: TranslationSession
        if #available(macOS 26.4, *) {
            session = TranslationSession(installedSource: source, target: target, preferredStrategy: fast.contains(pair) ? .lowLatency : .highFidelity)
        } else {
            session = TranslationSession(installedSource: source, target: target)
        }
        sessions[pair] = session
        return session
    }

    /// Hands over the answers as they come, and gives up once none came for `patience` seconds.
    @available(macOS 26.0, *)
    private func collect(_ session: TranslationSession, _ requests: [TranslationSession.Request], patience: Double,
                         each: @escaping @MainActor (Int, String) -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var isOver = false, last = ContinuousClock.now
            func finish(_ result: Result<Void, Error>) {
                guard !isOver else { return }
                isOver = true
                continuation.resume(with: result)
            }
            let work = Task { @MainActor in
                do {
                    for try await response in session.translate(batch: requests) {
                        guard !isOver else { return }
                        last = .now
                        if let id = response.clientIdentifier, let index = Int(id) { each(index, response.targetText) }
                    }
                    finish(.success(()))
                } catch {
                    finish(.failure(error))
                }
            }
            Task { @MainActor in
                while !isOver {
                    try? await Task.sleep(for: .milliseconds(250))
                    if !isOver, ContinuousClock.now - last > .seconds(patience) {
                        finish(.failure(EngineError.timedOut))
                        work.cancel()
                    }
                }
            }
        }
    }
    #endif

    nonisolated static func ordered(_ responses: [TranslationSession.Response], count: Int, fallback: [String]) -> [String] {
        var result = fallback
        for response in responses {
            if let id = response.clientIdentifier, let index = Int(id), index < count {
                result[index] = response.targetText
            }
        }
        return result
    }

    private func ensureWindow() {
        guard window == nil else { return }
        let panel = NSPanel(contentRect: NSRect(x: -10, y: -10, width: 1, height: 1),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: TranslationHostView(host: host))
        panel.orderFrontRegardless()
        window = panel
    }
}

// MARK: - Hidden SwiftUI host (macOS 15)

@available(macOS 15.0, *)
@Observable
@MainActor
final class TranslationHost {
    struct Job {
        let id: UUID
        let requests: [TranslationSession.Request]
        let fallback: [String]
        let continuation: CheckedContinuation<[String], Error>
    }

    var configuration: TranslationSession.Configuration?
    @ObservationIgnored private var job: Job?

    func start(_ job: Job, source: Locale.Language, target: Locale.Language) {
        self.job = job
        if configuration?.source == source, configuration?.target == target {
            configuration?.invalidate() // same pair: ask SwiftUI to run the task again
        } else {
            configuration = .init(source: source, target: target)
        }
    }

    /// Fails the waiting batch (only the one with `id`, when given).
    func fail(_ error: Error, only id: UUID? = nil) {
        guard let job, id == nil || job.id == id else { return }
        self.job = nil
        job.continuation.resume(throwing: error)
    }

    func perform(_ session: TranslationSession) async {
        guard let job else { return }
        do {
            let responses = try await session.translations(from: job.requests)
            guard self.job?.id == job.id else { return } // timed out meanwhile
            self.job = nil
            job.continuation.resume(returning: TranslationEngine.ordered(responses, count: job.fallback.count, fallback: job.fallback))
        } catch {
            fail(error, only: job.id)
        }
    }
}

@available(macOS 15.0, *)
private struct TranslationHostView: View {
    let host: TranslationHost

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(host.configuration) { session in
                await host.perform(session)
            }
    }
}

// MARK: - Downloading languages

/// Shown in Settings: asks macOS to download a language pair, with its own consent sheet.
@available(macOS 15.0, *)
struct LanguageDownloadButton: View {
    let source: String
    let target: String
    /// Ask for the fast model (macOS 26.4 and later).
    var fast = false
    var onDone: () -> Void = {}
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        Button("Download…") {
            let source = Locale.Language(identifier: source), target = Locale.Language(identifier: target)
            if fast, #available(macOS 26.4, *) {
                configuration = .init(source: source, target: target, preferredStrategy: .lowLatency)
            } else {
                configuration = .init(source: source, target: target)
            }
        }
        .translationTask(configuration) { session in
            try? await session.prepareTranslation()
            await MainActor.run { onDone() }
        }
    }
}
