import Foundation
import NaturalLanguage

/// A sentence of a web page: plain text, and the links and bold words in it.
struct PagePiece: Codable, Equatable {
    /// Which element of the sentence it is, or -1 for the text between them.
    let id: Int
    var text: String
}

struct PageBatch: Decodable {
    struct Item: Decodable { let id: Int, isVisible: Bool, pieces: [PagePiece] }
    let page: String, origin: String, language: String, left: Int, visible: Int, isHidden: Bool, items: [Item]
}

/// Translates sentences of a web page as a whole, with every link still on its own words.
@available(macOS 15.0, *)
@MainActor
final class PageText {
    static let shared = PageText()
    typealias Answer = @MainActor (Int, [PagePiece]?) -> Void

    /// nil: nothing to translate in it.
    func language(of text: String, page: String, target: String) -> String? {
        for c in text.unicodeScalars {
            switch c.value {
            case 0x3040...0x30FF: return other("ja", target)
            case 0xAC00...0xD7AF: return other("ko", target)
            case 0x0E00...0x0E7F: return other("th", target)
            case 0x0900...0x097F: return other("hi", target)
            default: break
            }
        }
        let own = page.isEmpty ? nil : page
        if text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            // Chinese characters alone can be either; the page knows.
            if let own, own.hasPrefix("ja") { return other("ja", target) }
            if let own, own.hasPrefix("zh") { return other(own.contains("TW") || own.contains("HK") || own.contains("Hant") ? "zh-Hant" : "zh-Hans", target) }
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = Self.languages
        if let own { recognizer.languageHints = [NLLanguage(String(own.prefix(2))): 0.5, NLLanguage(String(target.prefix(2))): 0.4] }
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first else { return nil }
        // A short word in the letters of the target is left alone unless it is clearly foreign.
        guard best.value > (text.count < 20 ? 0.85 : 0.6) else { return nil }
        return other(best.key.rawValue, target)
    }

    private static let languages: [NLLanguage] = [.english, .arabic, .simplifiedChinese, .traditionalChinese, .dutch, .french, .german, .hindi, .indonesian, .italian,
                                                  .japanese, .korean, .polish, .portuguese, .russian, .spanish, .thai, .turkish, .ukrainian, .vietnamese]

    private func other(_ language: String, _ target: String) -> String? { ScreenReader.same(language, target) ? nil : language }

    /// A paragraph is translated sentence by sentence: that is quicker, and links are lost less often.
    func translate(_ items: [PageBatch.Item], from source: String, to target: String, answer: @escaping Answer) {
        var asking: [String: [Part]] = [:], texts: [String] = []
        for item in items {
            let whole = item.pieces.map(\.text).joined()
            if !whole.contains(where: \.isLetter) {
                // Only a full stop, comma or bracket.
                answer(item.id, Self.hasSpaces(target) ? item.pieces.map { .init(id: $0.id, text: Self.marks($0.text)) } : nil)
                continue
            }
            let sentences = Self.sentences(item.pieces), job = Job(item: item, count: sentences.count, answer: answer)
            for (i, pieces) in sentences.enumerated() {
                let part = Part(job: job, index: i, pieces: pieces), text = part.marked
                if asking[text] == nil { texts.append(text) }
                asking[text, default: []].append(part)
            }
        }
        TranslationDesk.shared.translate(texts, from: source, to: target, isInOrder: true) { found in
            for (text, result) in found { for part in asking[text] ?? [] { self.finish(part, result, source, target) } }
        }
    }

    private final class Job {
        let item: PageBatch.Item, answer: Answer
        var done: [[PagePiece]?], left: Int, hasNew = false
        init(item: PageBatch.Item, count: Int, answer: @escaping Answer) {
            self.item = item; self.answer = answer
            done = Array(repeating: nil, count: count); left = count
        }
    }

    private struct Part {
        let job: Job, index: Int, pieces: [PagePiece]
        /// Its links, or none if it is all one link.
        var links: [Int] {
            let ids = pieces.filter { $0.id >= 0 }.map(\.id)
            return ids.count == 1 && pieces.allSatisfy { $0.id >= 0 || $0.text.allSatisfy(\.isWhitespace) } ? [] : ids
        }
        /// With its links marked, as <a1>…</a1>. The fast model keeps the marks around the right words.
        var marked: String {
            let hasLinks = !links.isEmpty
            return pieces.map { $0.id >= 0 && hasLinks ? "<a\($0.id)>\($0.text)</a\($0.id)>" : $0.text }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var plain: String { pieces.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func sentences(_ pieces: [PagePiece]) -> [[PagePiece]] {
        guard pieces.map(\.text.count).reduce(0, +) > 40 else { return [pieces] }
        var out: [[PagePiece]] = [[]]
        for piece in pieces {
            // A footnote belongs to the sentence before it.
            if piece.id >= 0, "[（(".contains(piece.text.first ?? " "), out.count > 1, out[out.count - 1].isEmpty { out.removeLast() }
            guard piece.id < 0 else { out[out.count - 1].append(piece); continue }
            var text = ""
            for (i, c) in zip(piece.text.indices, piece.text) {
                text.append(c)
                let after = piece.text.index(after: i), next = after < piece.text.endIndex ? piece.text[after] : " "
                if "。！？".contains(c), !"」』）)。！？".contains(next) {
                    out[out.count - 1].append(.init(id: -1, text: text)); out.append([]); text = ""
                }
            }
            if !text.isEmpty { out[out.count - 1].append(.init(id: -1, text: text)) }
        }
        out.removeAll { $0.allSatisfy { $0.text.allSatisfy(\.isWhitespace) } }
        return out.isEmpty ? [pieces] : out
    }

    private func finish(_ part: Part, _ result: String?, _ source: String, _ target: String) {
        let links = part.links
        guard let result else { return deliver(part, nil, target) }
        if links.isEmpty { return deliver(part, [.init(id: part.pieces.first { $0.id >= 0 }?.id ?? -1, text: result)], target) }
        if let pieces = Self.pieces(of: result, links) { return deliver(part, pieces, target) }
        // The marks got lost: look for the words of every link in the plain translation, or else
        // translate each piece by itself. Less fluent, but every link works.
        let plain = part.plain, own = Set(part.pieces.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.contains(where: \.isLetter) })
        let texts = Array(own.union([plain]))
        var answers: [String: String?] = [:]
        TranslationDesk.shared.translate(texts, from: source, to: target) { found in
            answers.merge(found) { $1 }
            guard answers.count == texts.count else { return }
            if let whole = answers[plain] ?? nil, let pieces = Self.place(part.pieces.filter { $0.id >= 0 }, answers, in: whole) { return self.deliver(part, pieces, target) }
            self.deliver(part, part.pieces.map { p in
                .init(id: p.id, text: (answers[p.text.trimmingCharacters(in: .whitespacesAndNewlines)] ?? nil) ?? p.text)
            }, target)
        }
    }

    private func deliver(_ part: Part, _ pieces: [PagePiece]?, _ target: String) {
        let job = part.job
        job.done[part.index] = pieces ?? part.pieces
        job.hasNew = job.hasNew || pieces != nil
        job.left -= 1
        guard job.left == 0 else { return }
        guard job.hasNew else { return job.answer(job.item.id, nil) }
        var all: [PagePiece] = []
        for piece in job.done.enumerated().flatMap({ i, p in i > 0 && Self.hasSpaces(target) ? [PagePiece(id: -1, text: " ")] + p! : p! }) {
            if piece.id < 0, let last = all.last, last.id < 0 { all[all.count - 1].text += piece.text } else { all.append(piece) }
        }
        job.answer(job.item.id, Self.spaced(all, target))
    }

    private static func marks(_ text: String) -> String {
        String(text.map { ["。": ".", "、": ",", "，": ",", "．": ".", "（": "(", "）": ")", "：": ":", "；": ";"][$0] ?? $0 })
    }

    private static func hasSpaces(_ target: String) -> Bool { !["ja", "zh", "th"].contains(target.prefix(2)) }

    /// Finds every link in a translated sentence. nil unless each one is there for certain.
    private static func place(_ links: [PagePiece], _ answers: [String: String?], in whole: String) -> [PagePiece]? {
        var taken: [(NSRange, Int)] = []
        let text = whole as NSString
        for link in links.sorted(by: { $0.text.count > $1.text.count }) {
            let word = link.text.trimmingCharacters(in: .whitespacesAndNewlines), own = (answers[word] ?? nil) ?? word
            var range = SpanFinder.find(own, in: whole, avoiding: taken.map(\.0))
            for exact in [own, word] {
                let r = text.range(of: exact, options: [.caseInsensitive, .diacriticInsensitive])
                if r.location != NSNotFound, !taken.contains(where: { NSIntersectionRange($0.0, r).length > 0 }) { range = r; break }
            }
            guard let range, range.length > 0 else { return nil }
            taken.append((range, link.id))
        }
        var out: [PagePiece] = [], at = 0
        for (range, id) in taken.sorted(by: { $0.0.location < $1.0.location }) {
            if range.location > at { out.append(.init(id: -1, text: text.substring(with: NSRange(location: at, length: range.location - at)))) }
            out.append(.init(id: id, text: text.substring(with: range)))
            at = range.location + range.length
        }
        if at < text.length { out.append(.init(id: -1, text: text.substring(from: at))) }
        return out
    }

    /// Takes a marked translation apart. nil unless every link is in it exactly once.
    static func pieces(of text: String, _ links: [Int]) -> [PagePiece]? {
        var out: [PagePiece] = [], open: Int?, seen: [Int] = [], plain = ""
        var rest = Substring(text)
        func close() { if !plain.isEmpty || open != nil { out.append(.init(id: open ?? -1, text: plain)) }; plain = "" }
        while let c = rest.first {
            if c == "<", let m = rest.prefixMatch(of: #/<\s*(\/?)\s*[aA]\s*(\d+)\s*>/#), let id = Int(m.2), links.contains(id) {
                if m.1.isEmpty {
                    guard open == nil, !seen.contains(id) else { return nil }
                    close(); open = id; seen.append(id)
                } else {
                    guard open == id else { return nil }
                    close(); open = nil
                }
                rest = rest[m.range.upperBound...]
            } else { plain.append(c); rest = rest.dropFirst() }
        }
        guard open == nil, seen.count == links.count else { return nil }
        close()
        return out
    }

    /// Words of neighbouring pieces never run into each other.
    private static func spaced(_ pieces: [PagePiece], _ target: String) -> [PagePiece] {
        guard hasSpaces(target) else { return pieces }
        var out = pieces
        for i in out.indices.dropFirst() {
            guard let a = out[i - 1].text.last, let b = out[i].text.first, a.isLetter || a.isNumber || ".,!?:;)]".contains(a), b.isLetter || b.isNumber else { continue }
            if out[i - 1].id < 0 { out[i - 1].text += " " } else if out[i].id < 0 { out[i].text = " " + out[i].text } else { out.insert(.init(id: -1, text: " "), at: i); return spaced(out, target) }
        }
        return out
    }
}
