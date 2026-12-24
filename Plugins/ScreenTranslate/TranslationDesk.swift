import Foundation

/// Hands out translations: remembered ones at once, new ones as soon as each is ready.
///
/// macOS works through one text at a time however many are sent, so what matters is the order.
/// Whatever was asked for last is what is on screen now, and goes first.
@available(macOS 15.0, *)
@MainActor
final class TranslationDesk {
    static let shared = TranslationDesk()

    /// text → translation. nil: leave it as it is.
    typealias Delivery = @MainActor ([String: String?]) -> Void

    private struct Job {
        let source: String, target: String
        var texts: [String]
        let deliver: Delivery
    }
    private var jobs: [Job] = []
    private var isBusy = false
    /// "source|target|text" → translation. Only kept in memory: it's what was on the screen.
    private var cache: [String: String] = [:]

    private init() {}

    func trim() {
        if cache.count > 20_000 { cache.removeAll() }
    }

    func translate(_ texts: [String], from source: String, to target: String, isInOrder: Bool = false, deliver: @escaping Delivery) {
        var known: [String: String?] = [:], new: [String] = []
        for text in texts {
            if let answer = CommonLabels.answer(text, from: source, to: target) { known.updateValue(answer, forKey: text) } else if let answer = cache[key(source, target, text)] { known.updateValue(clean(answer, text), forKey: text) } else { new.append(text) }
        }
        if !known.isEmpty { deliver(known) }
        guard !new.isEmpty else { return }
        // A page sends a few at a time in the right order already, so its first are not to wait for its last.
        jobs.insert(Job(source: source, target: target, texts: new, deliver: deliver), at: isInOrder ? 0 : jobs.count)
        run()
    }

    func cancelAll() { jobs.removeAll() }

    private func run() {
        guard !isBusy, var job = jobs.popLast() else { return }
        isBusy = true
        // A few at a time, so something newer never waits long.
        let size = TranslationEngine.shared.isFast(from: job.source, to: job.target) ? 8 : 2
        let now = Array(job.texts.prefix(size))
        job.texts.removeFirst(now.count)
        if !job.texts.isEmpty { jobs.append(job) }
        Task {
            var answered: Set<String> = []
            try? await TranslationEngine.shared.translate(now, from: job.source, to: job.target) { index, answer in
                let text = now[index]
                answered.insert(text)
                self.cache[self.key(job.source, job.target, text)] = answer
                job.deliver([text: self.clean(answer, text)])
            }
            // No answer at all: leave it, rather than ask for ever.
            let failed = now.filter { !answered.contains($0) }
            if !failed.isEmpty { job.deliver(Dictionary(uniqueKeysWithValues: failed.map { ($0, nil) })) }
            self.isBusy = false
            self.run()
        }
    }

    private func clean(_ answer: String, _ text: String) -> String? {
        let answer = answer.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.isEmpty || answer == text ? nil : withoutArticle(answer, text)
    }

    /// The fast model turns a label like "メッセージ" into "A message".
    private func withoutArticle(_ answer: String, _ text: String) -> String {
        guard text.count <= 12, ScreenReader.isCJK(text.first), !text.contains(where: { "。、！？!?はがをに".contains($0) }) else { return answer }
        for article in ["A ", "An ", "The "] where answer.hasPrefix(article) && answer.split(separator: " ").count <= 4 {
            let rest = answer.dropFirst(article.count)
            return rest.prefix(1).uppercased() + rest.dropFirst()
        }
        return answer
    }

    private func key(_ source: String, _ target: String, _ text: String) -> String { "\(source)|\(target)|\(text)" }
}
