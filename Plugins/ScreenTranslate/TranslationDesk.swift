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
        let owner: Int
        /// These are its sentences.
        let paragraph: String?
        let deliver: Delivery
    }
    private var jobs: [Job] = []
    private var isBusy = false
    /// "source|target|text" → translation. Only kept in memory: it's what was on the screen.
    private var cache: [String: String] = [:]
    private var failedOnce: Set<String> = []

    private init() {}
    /// For tests: how much was really translated.
    var sent = 0

    func trim() {
        if cache.count > 20_000 { cache.removeAll() }
    }

    func translate(_ texts: [String], from source: String, to target: String, isInOrder: Bool = false, owner: Int = 0, deliver: @escaping Delivery) {
        // Long texts go sentence by sentence. A paragraph that gets longer while the page scrolls, or
        // is read a little differently, then only needs its new sentences.
        var whole: [String] = []
        for text in texts {
            let parts = Self.sentences(text)
            guard parts.count > 1, cache[key(source, target, text)] == nil else { whole.append(text); continue }
            var answers = [String?](repeating: nil, count: parts.count), open = Set(parts)
            translate(Array(open), from: source, to: target, isInOrder: isInOrder, owner: owner, paragraph: text) { [weak self] found in
                for (part, answer) in found where open.remove(part) != nil {
                    for i in parts.indices where parts[i] == part { answers[i] = answer ?? part }
                }
                guard open.isEmpty, let self else { return }
                let answer = answers.map { $0! }.joined(separator: " ")
                self.cache[self.key(source, target, text)] = answer
                deliver([text: answer == text ? nil : answer])
            }
        }
        if !whole.isEmpty { translate(whole, from: source, to: target, isInOrder: isInOrder, owner: owner, paragraph: nil, deliver: deliver) }
    }

    /// Ends of sentences, but not inside brackets, and never so short that they say nothing alone.
    static func sentences(_ text: String) -> [String] {
        guard text.count > 40, text.contains(where: { "。！？".contains($0) }) else { return [text] }
        var parts: [String] = [], now = "", depth = 0, isEnd = false
        for c in text {
            if isEnd, !"。！？」』）)]］".contains(c), now.count >= 12 { parts.append(now); now = "" }
            isEnd = false
            now.append(c)
            if "「『（(【".contains(c) { depth += 1 } else if "」』）)】".contains(c) { depth = max(0, depth - 1) } else if depth == 0, "。！？".contains(c) { isEnd = true }
        }
        if now.count < 6, let last = parts.last { parts[parts.count - 1] = last + now } else if !now.isEmpty { parts.append(now) }
        return parts
    }

    private func translate(_ texts: [String], from source: String, to target: String, isInOrder: Bool, owner: Int, paragraph: String?, deliver: @escaping Delivery) {
        var known: [String: String?] = [:], new: [String] = []
        for text in texts {
            if let answer = CommonLabels.answer(text, from: source, to: target) { known.updateValue(answer, forKey: text) } else if let answer = cache[key(source, target, text)] { known.updateValue(clean(answer, text), forKey: text) } else { new.append(text) }
        }
        if !known.isEmpty { deliver(known) }
        guard !new.isEmpty else { return }
        // A page sends a few at a time in the right order already, so its first are not to wait for its last.
        jobs.insert(Job(source: source, target: target, texts: new, owner: owner, paragraph: paragraph, deliver: deliver), at: isInOrder ? 0 : jobs.count)
        run()
    }

    /// These are not on screen any more.
    func forget(_ texts: [String], owner: Int) {
        let gone = Set(texts)
        jobs.removeAll { $0.owner == owner && $0.paragraph.map(gone.contains) ?? false }
        for i in jobs.indices where jobs[i].owner == owner && jobs[i].paragraph == nil { jobs[i].texts.removeAll(where: gone.contains) }
        jobs.removeAll { $0.texts.isEmpty }
    }

    func cancelAll() {
        jobs.removeAll()
        failedOnce.removeAll()
    }

    private func run() {
        guard !isBusy, var job = jobs.popLast() else { return }
        // Asked for twice, and the first answer has come meanwhile.
        let ready = job.texts.filter { cache[key(job.source, job.target, $0)] != nil }
        if !ready.isEmpty {
            job.texts.removeAll(where: ready.contains)
            job.deliver(Dictionary(ready.map { ($0, clean(cache[key(job.source, job.target, $0)]!, $0)) }) { a, _ in a })
            if job.texts.isEmpty { run(); return }
        }
        isBusy = true
        // A few at a time, so something newer never waits long.
        let size = TranslationEngine.shared.isFast(from: job.source, to: job.target) ? 8 : 2
        let now = Array(job.texts.prefix(size))
        job.texts.removeFirst(now.count)
        sent += now.map(\.count).reduce(0, +)
        if !job.texts.isEmpty { jobs.append(job) }
        Task {
            var answered: Set<String> = []
            try? await TranslationEngine.shared.translate(now.map { LargeNumbers.written(out: $0, from: job.source, to: job.target) }, from: job.source, to: job.target) { index, answer in
                let text = now[index]
                answered.insert(text)
                self.cache[self.key(job.source, job.target, text)] = answer
                job.deliver([text: self.clean(answer, text)])
            }
            // No answer at all, like while the model is still loading: once more, but not for ever.
            var failed = now.filter { !answered.contains($0) }
            let again = failed.filter { self.failedOnce.insert(self.key(job.source, job.target, $0)).inserted }
            if !again.isEmpty {
                failed.removeAll(where: again.contains)
                var next = job
                next.texts = again
                self.jobs.insert(next, at: 0)
            }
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
