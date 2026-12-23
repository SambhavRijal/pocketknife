import CoreGraphics
import Foundation
import NaturalLanguage
import Vision

/// A paragraph, heading or label found on screen, in capture pixels with a top-left origin.
struct ScreenTextBlock {
    var text: String
    var lines: [CGRect]
    /// The first line's own words, used to recognise its font.
    var firstLine: String
    /// BCP-47 code, nil when it can't be told or there are no letters.
    var language: String?

    var rect: CGRect { lines.dropFirst().reduce(lines[0]) { $0.union($1) } }
    var lineHeight: CGFloat { lines.map(\.height).reduce(0, +) / CGFloat(lines.count) }
}

/// Turns a capture into positioned blocks of text, each with its language.
enum ScreenReader {
    static func read(_ image: CGImage, sourceLanguage: String, target: String) throws -> [ScreenTextBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.004
        if sourceLanguage == "auto" {
            request.automaticallyDetectsLanguage = true
            request.usesLanguageCorrection = true
        } else {
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = [sourceLanguage, "en-US"]
            request.usesLanguageCorrection = false
        }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

        let w = CGFloat(image.width), h = CGFloat(image.height)
        let lines: [(String, CGRect)] = (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence > 0.3 else { return nil }
            let box = observation.boundingBox
            let rect = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            // Text cut off by the edge would be misread; it's read once it's whole.
            guard rect.minY > 2, rect.maxY < h - 2, rect.width > 6, text.contains(where: \.isLetter) else { return nil }
            return (text, rect)
        }
        return assignLanguages(groupIntoBlocks(lines), forced: sourceLanguage == "auto" ? nil : sourceLanguage, target: target)
    }

    // MARK: Paragraphs

    /// Joins the lines of one paragraph, so it's translated as whole sentences. Rows of a list
    /// or menu stay separate: a line only continues when the one before it was full.
    static func groupIntoBlocks(_ input: [(String, CGRect)]) -> [ScreenTextBlock] {
        var blocks: [ScreenTextBlock] = []
        for (text, r) in input.sorted(by: { ($0.1.minY, $0.1.minX) < ($1.1.minY, $1.1.minX) }) {
            let match = blocks.lastIndex { block in
                let last = block.lines[block.lines.count - 1], height = last.height
                let gap = r.minY - last.maxY
                let sameLeft = abs(r.minX - block.rect.minX) < height * 0.5
                let sameCentre = abs(r.midX - block.rect.midX) < height * 0.4
                let wasFull = last.width > height * 10 && last.width > block.rect.width * 0.8 && last.width > r.width * 0.8
                return abs(r.height - height) < height * 0.3 && gap > -height * 0.4 && gap < height * 0.9
                    && (sameLeft || sameCentre) && wasFull
            }
            if let match {
                blocks[match].text = join(blocks[match].text, text)
                blocks[match].lines.append(r)
            } else {
                blocks.append(ScreenTextBlock(text: text, lines: [r], firstLine: text))
            }
        }
        return blocks
    }

    private static func join(_ a: String, _ b: String) -> String {
        if a.hasSuffix("-"), let first = b.first, first.isLowercase { return String(a.dropLast()) + b }
        return isCJK(a.last) || isCJK(b.first) ? a + b : a + " " + b
    }

    private static func isCJK(_ c: Character?) -> Bool {
        guard let scalar = c?.unicodeScalars.first?.value else { return false }
        return (0x3000...0x9FFF).contains(scalar) || (0xAC00...0xD7AF).contains(scalar) || (0xF900...0xFAFF).contains(scalar)
    }

    // MARK: Languages

    /// Short labels ("設定", "Menu") can't be judged alone, so they take the language that most
    /// of the surrounding foreign text is in. Otherwise buttons would be left behind.
    static func assignLanguages(_ blocks: [ScreenTextBlock], forced: String?, target: String) -> [ScreenTextBlock] {
        var blocks = blocks
        if let forced {
            for i in blocks.indices { blocks[i].language = forced }
            return blocks
        }
        var weight: [String: Int] = [:]
        var unsure: [Int] = []
        for i in blocks.indices {
            let (language, confident) = guess(blocks[i].text)
            if confident, let language {
                blocks[i].language = language
                if !same(language, target) { weight[language, default: 0] += blocks[i].text.count }
            } else {
                blocks[i].language = language
                unsure.append(i)
            }
        }
        let main = weight.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
        for i in unsure {
            if let own = blocks[i].language, same(own, target) { continue }
            blocks[i].language = main ?? (blocks[i].text.contains(where: { isCJK($0) }) ? blocks[i].language : nil)
        }
        return blocks
    }

    private static func guess(_ text: String) -> (String?, Bool) {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return (nil, false) }
        let onlyIdeographs = !text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
            && text.contains(where: { isCJK($0) })
        // Characters shared by Japanese and Chinese say little in a short label.
        if onlyIdeographs && text.count < 12 { return (language.rawValue, false) }
        let sure = text.count >= 12 || (recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0) >= 0.6
        return (language.rawValue, sure)
    }

    static func same(_ a: String, _ b: String) -> Bool {
        Locale.Language(identifier: a).languageCode == Locale.Language(identifier: b).languageCode
    }
}
