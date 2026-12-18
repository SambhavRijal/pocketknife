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

    func availability(from source: String, to target: String) async -> Availability {
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: source),
                                                         to: Locale.Language(identifier: target))
        switch status {
        case .installed: return .installed
        case .supported: return .needsDownload
        default: return .unsupported
        }
    }

    // MARK: Translating

    /// Translates a batch, keeping the order. Batches run one after another.
    func translate(_ texts: [String], from source: String, to target: String) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        let previous = tail
        let job = Task { @MainActor () throws -> [String] in
            await previous?.value
            return try await self.run(texts, from: source, to: target)
        }
        tail = Task { _ = try? await job.value }
        return try await job.value
    }

    private func run(_ texts: [String], from source: String, to target: String) async throws -> [String] {
        let sourceLanguage = Locale.Language(identifier: source)
        let targetLanguage = Locale.Language(identifier: target)
        let requests = texts.enumerated().map {
            TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
        }

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let session = TranslationSession(installedSource: sourceLanguage, target: targetLanguage)
            return Self.ordered(try await session.translations(from: requests), count: texts.count, fallback: texts)
        }
        #endif

        ensureWindow()
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            host.start(.init(id: id, requests: requests, fallback: texts, continuation: continuation),
                       source: sourceLanguage, target: targetLanguage)
            Task { @MainActor [host] in
                try? await Task.sleep(for: .seconds(20))
                host.fail(EngineError.timedOut, only: id)
            }
        }
    }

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
    var onDone: () -> Void = {}
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        Button("Download…") {
            configuration = .init(source: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
        }
        .translationTask(configuration) { session in
            try? await session.prepareTranslation()
            await MainActor.run { onDone() }
        }
    }
}
