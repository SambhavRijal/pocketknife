import CoreGraphics
import CoreText
import Foundation
import NaturalLanguage
import Vision

/// A paragraph, heading or label found on screen, in capture pixels with a top-left origin.
struct ScreenTextBlock {
    /// What it is made of, in reading order.
    var pieces: [TextPiece]
    var lines: [CGRect]
    /// The part of the first line that shows its font best: words and nothing else.
    var sample: (text: String, rect: CGRect)
    /// Where whole lines of this paragraph start, also when an icon stands in front of the first one.
    var lineStart: CGFloat
    /// Nothing is drawn outside, for example over an icon in front.
    var limits: CGRect
    var background: PixelColor
    /// How wide its characters are, 0 when it has too few to tell.
    var em: CGFloat = 0
    /// BCP-47 code, nil when it can't be told or there are no letters.
    var language: String?

    /// Every word in it; the same text is the same block.
    var text: String { pieces.compactMap(\.words).joined(separator: "\u{1F}") }
    /// Everything that has to be translated for it, coloured words also on their own so that they
    /// can be found again in the sentence.
    var texts: [String] {
        // In Japanese text, a word in Latin letters is a name or already English.
        let isCJKSource = ScreenReader.isCJKLanguage(language)
        return pieces.flatMap { piece -> [String] in
            guard case .words(let text, _, let spans) = piece.content else { return [] }
            return ([text] + spans.map(\.text)).filter { text in
                let letters = text.filter(\.isLetter)
                // One odd character in a line of English is an icon.
                return !letters.isEmpty && (!isCJKSource || letters.filter { ScreenReader.isCJK($0) }.count * 9 > letters.count)
            }
        }
    }
    var rect: CGRect { lines.dropFirst().reduce(lines[0]) { $0.union($1) } }
    var lineHeight: CGFloat { lines.map(\.height).reduce(0, +) / CGFloat(lines.count) }
}

/// Part of a block: words that are translated together, or a picture (an emoji) between them.
struct TextPiece {
    enum Content {
        case words(String, style: TextStyle, spans: [TextSpan])
        case picture(CGRect)
    }
    var content: Content
    /// Empty pixels in front of it.
    var gap: CGFloat = 0

    var words: String? {
        if case .words(let text, _, _) = content { return text }
        return nil
    }
}

/// Words inside a sentence that look different: a link, a highlight, a warning in red.
struct TextSpan {
    var text: String
    var style: TextStyle
}

struct TextStyle {
    var color: PixelColor
    var background: PixelColor
    var highlight: Highlight?
    var sample: (text: String, rect: CGRect)

    struct Highlight {
        /// How far it reaches past the letters, and how round it is.
        var left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat, radius: CGFloat
        var rect: CGRect
    }

    func looksLike(_ other: TextStyle) -> Bool {
        color.distance(to: other.color) < 110 && background.distance(to: other.background) <= 20
    }
}

/// B, G, R as captured.
struct PixelColor: Equatable {
    var b: UInt8, g: UInt8, r: UInt8

    init(_ c: (UInt8, UInt8, UInt8)) { (b, g, r) = c }

    func distance(to o: PixelColor) -> Int {
        abs(Int(b) - Int(o.b)) + abs(Int(g) - Int(o.g)) + abs(Int(r) - Int(o.r))
    }
    var luma: UInt8 { UInt8((Int(b) * 29 + Int(g) * 150 + Int(r) * 77) >> 8) }
    var bytes: [UInt8] { [b, g, r] }
}

/// Turns a capture into positioned blocks of text, each with its language.
enum ScreenReader {
    struct Reading {
        var blocks: [ScreenTextBlock]
        /// Rows with text that was cut off by the edge of the screen.
        var cutOff: [Range<Int>] = []
        /// Rows from here down still have to be read: a paragraph went on below the area.
        var unreadFrom: Int?
        /// Rows above this still have to be read: a line was cut off by the top of the area.
        var readFrom: Int?
    }

    /// Loads the text recognition models. macOS prepares the one for each script the first time it
    /// meets its letters, which can take half a minute, so show it some before they're needed.
    static func warmUp(sourceLanguage: String) {
        let samples = ["ja": "日本語の文字を読みます", "zh": "阅读中文的文字内容", "ko": "한국어 글자를 읽습니다", "ru": "Читаем русский текст",
                       "ar": "نقرأ النص العربي", "th": "อ่านข้อความภาษาไทย", "hi": "हिन्दी पाठ पढ़ना", "en": "Reading some text"]
        let isAutomatic = sourceLanguage == "auto"
        let code = String(sourceLanguage.prefix { $0 != "-" })
        for text in isAutomatic ? ["en", "ja", "zh", "ko", "ru", "ar", "th", "hi"].compactMap({ samples[$0] }) : [samples[code] ?? samples["en"]!] {
            guard let c = CGContext(data: nil, width: 480, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            c.setFillColor(gray: 1, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: 480, height: 80))
            c.textPosition = CGPoint(x: 20, y: 28)
            let font = CTFontCreateUIFontForLanguage(.system, 28, nil)!
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])), c)
            guard let image = c.makeImage() else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            if isAutomatic {
                request.automaticallyDetectsLanguage = true
                request.usesLanguageCorrection = true
            } else {
                request.recognitionLanguages = [sourceLanguage, "en-US"]
                request.usesLanguageCorrection = false
            }
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            StripReader.warmUp(image, isAutomatic ? "auto" : sourceLanguage)
        }
    }

    /// Reads one area of a frame. A smaller area is read faster.
    static func read(_ frame: CapturedFrame, area: CGRect, sourceLanguage: String, target: String, main: String?) throws -> Reading {
        /// Letters reach the edge, though what was recognised ends a little before it.
        func isCut(_ row: Int, _ rect: CGRect, _ distance: CGFloat) -> Bool {
            guard distance < rect.height * 0.8 else { return false }
            // This close to the edge its lower half may be missing, on a tag even without a trace.
            if distance < rect.height * 0.2 { return true }
            let x = min(max(0, Int(rect.minX)), frame.width - 1), at = (row * frame.width + x) * 4
            return frame.bgra.withUnsafeBufferPointer { p in
                lt_row_share(p.baseAddress, Int32(frame.width * 4), Int32(row), Int32(x), Int32(min(CGFloat(frame.width), rect.maxX)), [p[at], p[at + 1], p[at + 2]], 60) < 100
            }
        }
        var cut: CGFloat?, readFrom: Int?
        var found: [ReadLine] = [], cutOff: [Range<Int>] = []
        for line in try StripReader.read(frame, area: area, language: sourceLanguage) {
            // Vision only answers 0.3, 0.5 or 1; a line with an emoji in it is always a 0.3.
            guard line.confidence > 0.25 else { continue }
            let rect = line.rect
            guard rect.width > 6, rect.height > 6, line.text.contains(where: \.isLetter) else { continue }
            // Text cut off by the edge would be misread; it's read once it's whole.
            let edge: CGFloat = 2
            if rect.minY <= area.minY + edge || isCut(Int(area.minY), rect, rect.minY - area.minY) {
                if area.minY == 0 { cutOff.append(frame.rows(0, Int(rect.maxY))) } else { readFrom = max(readFrom ?? 0, Int(rect.maxY) + 2) }
                continue
            }
            if rect.maxY >= area.maxY - edge || isCut(Int(area.maxY) - 1, rect, area.maxY - rect.maxY) {
                if Int(area.maxY) >= frame.height { cutOff.append(frame.rows(Int(rect.minY), frame.height)) }
                cut = min(cut ?? rect.minY, rect.minY)
                continue
            }
            found.append(line)
        }
        // One line can be read a little into the next one of the same row, such as a badge after a name.
        for i in found.indices {
            let own = found[i].rect
            let next = found.map(\.rect).filter { other in
                other.minX > own.minX + own.height && other.minX < own.maxX && other.maxX > own.maxX
                    && min(own.maxY, other.maxY) - max(own.minY, other.minY) > min(own.height, other.height) * 0.6
            }.map(\.minX).min()
            if let next { found[i].rect.size.width = next - own.minX; found[i].isShortened = true }
            found[i].starts = found.map(\.rect).filter { other in
                let away = abs(other.midY - own.midY)
                return away > own.height * 0.7 && away < own.height * 3.5 && other.minX > own.minX + own.height && other.minX < own.maxX && abs(other.height - own.height) < own.height * 0.4
            }.map(\.minX)
        }
        // Looking at every letter takes longer than reading them, so all lines are done at once.
        var parts = [[StyledLine]](repeating: [], count: found.count)
        nonisolated(unsafe) let plain = frame.withoutLines(around: found.map(\.rect))
        parts.withUnsafeMutableBufferPointer { parts in
            nonisolated(unsafe) let parts = parts
            let found = found
            DispatchQueue.concurrentPerform(iterations: found.count) { i in
                parts[i] = LineAnalyser(frame: plain, line: found[i]).lines()
            }
        }
        let lines = joinRows(parts.flatMap { $0 })
        var blocks = groupIntoBlocks(lines, frame)
        // More of this paragraph may follow below: read it in one go next time.
        if area.maxY < CGFloat(frame.height) {
            blocks.removeAll { block in
                guard block.rect.maxY + block.lineHeight * 1.2 > area.maxY, block.rect.minY > area.minY + area.height * 0.4 else { return false }
                cut = min(cut ?? block.rect.minY, block.rect.minY)
                return true
            }
        }
        blocks = assignLanguages(blocks, forced: sourceLanguage == "auto" ? nil : sourceLanguage, target: target, main: main)
        // "iPhone" on a Japanese page: nothing to translate, so not a pixel of it changes.
        blocks.removeAll { isCJKLanguage($0.language) && $0.texts.isEmpty }
        return Reading(blocks: blocks, cutOff: cutOff, unreadFrom: cut.map { Int($0) - 6 }, readFrom: readFrom)
    }

    // MARK: Paragraphs

    /// Joins the lines of one paragraph, so it's translated as whole sentences. Rows of a list
    /// or menu stay separate: a line only continues when the one before it was full.
    static func groupIntoBlocks(_ input: [StyledLine], _ frame: CapturedFrame) -> [ScreenTextBlock] {
        var blocks: [ScreenTextBlock] = []
        for line in joinTags(input).sorted(by: { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }) {
            let r = line.rect, isTag = tag(line) != nil
            let match = blocks.lastIndex { block in
                let last = block.lines[block.lines.count - 1], height = last.height
                let gap = r.minY - last.maxY
                let sameLeft = abs(line.start - block.lineStart) < height * 0.5
                let sameCentre = abs(r.midX - block.rect.midX) < height * 0.4
                let left = min(last.minX, block.lineStart), width = last.maxX - left
                let whole = max(block.rect.maxX - left, width)
                // A short heading only goes on in a line that is shorter still.
                // So does one that ends where the next column begins.
                let isAtEnd = width > height * 6 && gap < height * 0.5 && block.limits.maxX - last.maxX < height * 1.4
                let wasFull = (width > height * 10 || isAtEnd || width > height * 8.5 && gap < height * 0.25 || width > height * 7 && r.width < width * 0.6 && gap < height * 0.4) && width > whole * 0.8 && width > r.width * 0.8
                // Raised footnote marks make a line look taller.
                let isSameSize = abs(r.height - height) < height * (width > height * 15 && r.width > height * 15 ? 0.5 : 0.3)
                if isTag { return false }
                // A picture in front starts something new, such as the author under a title.
                if line.limits.minX > line.start + height * 0.5 { return false }
                // A title and the smaller line under it are two texts.
                if line.em > 0, block.em > 0, abs(line.em - block.em) > max(line.em, block.em) * 0.13, (line.em < block.em) == (r.height < height), abs(r.height - height) > height * 0.08 { return false }
                return isSameSize && gap > -height * 0.4 && gap < height * 0.65
                    && (sameLeft || sameCentre) && wasFull
                    && block.limits.maxX > r.maxX && continues(block, line) && !isDivided(last, r, line.background, frame)
            }
            if let match {
                blocks[match].pieces = join(blocks[match].pieces, line.pieces)
                blocks[match].lines.append(r)
                // The first line can begin after an icon or a footnote; the paragraph is as wide as all of them.
                let own = blocks[match].limits, x = min(own.minX, line.limits.minX)
                // Something can stand beside only one of its lines.
                let end = max(blocks[match].lines.map(\.maxX).max()!, min(own.maxX, line.limits.maxX))
                blocks[match].limits = CGRect(x: x, y: own.minY, width: end - x, height: own.height)
            } else {
                blocks.append(ScreenTextBlock(pieces: line.pieces, lines: [r], sample: line.sample, lineStart: line.start, limits: line.limits, background: line.background, em: line.em))
            }
        }
        return blocks
    }

    /// Recognition can end a line at a bracket and call the rest of it another one.
    private static func joinRows(_ input: [StyledLine]) -> [StyledLine] {
        var result: [StyledLine] = []
        for line in input.sorted(by: { $0.rect.minX < $1.rect.minX }) {
            // Where lines above or below start as well, it is the next column.
            let isColumn = input.contains { other in
                let away = abs(other.rect.midY - line.rect.midY)
                return away > line.rect.height * 0.7 && away < line.rect.height * 6 && abs(other.rect.minX - line.rect.minX) < line.rect.height * 0.6
            }
            guard !isColumn, tag(line) == nil, let first = line.pieces.first?.words?.first, let before = result.lastIndex(where: { other in
                guard tag(other) == nil, let last = other.pieces.last?.words?.last, other.background.distance(to: line.background) <= 20 else { return false }
                let a = other.rect, b = line.rect, size = max(other.em, line.em), gap = b.minX - a.maxX
                let shared = min(a.maxY, b.maxY) - max(a.minY, b.minY)
                guard size > 0, shared > min(a.height, b.height) * 0.7, abs(a.height - b.height) < max(a.height, b.height) * 0.35,
                      other.em == 0 || line.em == 0 || abs(other.em - line.em) < size * 0.15, gap > -size * 0.3 else { return false }
                let isBracket = "「『【（(".contains(first) || "」』】）)、。".contains(last)
                guard isBracket ? gap < size * 1.4 : gap < size * 0.3 && isCJK(first) && isCJK(last) else { return false }
                if case .words(_, let x, _)? = other.pieces.last?.content, case .words(_, let y, _)? = line.pieces.first?.content { return x.looksLike(y) }
                return false
            }) else { result.append(line); continue }
            let was = result[before]
            result[before].pieces = join(was.pieces, line.pieces)
            result[before].rect = was.rect.union(line.rect)
            result[before].limits = CGRect(x: was.limits.minX, y: was.limits.minY, width: max(was.limits.maxX, line.limits.maxX) - was.limits.minX, height: was.limits.height)
            result[before].em = max(was.em, line.em)
            if line.sample.text.count > was.sample.text.count { result[before].sample = line.sample }
        }
        return result
    }

    /// The outline of a line that is nothing but tags.
    private static func tag(_ line: StyledLine) -> CGRect? {
        var all: CGRect?
        for piece in line.pieces {
            guard case .words(_, let style, let spans) = piece.content, spans.isEmpty, let h = style.highlight else { return nil }
            all = all?.union(h.rect) ?? h.rect
        }
        return all
    }

    /// Tags beside each other are laid out together: one that grows moves the next one along.
    private static func joinTags(_ input: [StyledLine]) -> [StyledLine] {
        var result: [StyledLine] = []
        for line in input.sorted(by: { $0.rect.minX < $1.rect.minX }) {
            guard let own = tag(line) else { result.append(line); continue }
            // Neither does a name or heading in front of it have to be squeezed.
            if let name = result.lastIndex(where: { other in
                guard tag(other) == nil, case .words(_, let style, let spans)? = other.pieces.last?.content, style.highlight == nil, spans.allSatisfy({ $0.style.highlight == nil }) else { return false }
                return abs(other.rect.midY - line.rect.midY) < line.rect.height * 0.2 && abs(other.rect.height - line.rect.height) < line.rect.height * 0.3
                    && own.minX >= other.rect.maxX - 2 && own.minX - other.rect.maxX < own.height * 0.6 && other.background.distance(to: line.background) <= 20
            }), !result.contains(where: { $0.rect.minX > result[name].rect.minX && abs($0.rect.midY - line.rect.midY) < line.rect.height * 0.5 }) {
                let limits = result[name].limits
                // One that is in the reader's letters already stays exactly as it is.
                let isKept = line.pieces.allSatisfy { piece in
                    if case .words(let text, _, _) = piece.content { return !text.contains(where: isCJK) }
                    return true
                }
                if isKept {
                    result[name].limits = CGRect(x: limits.minX, y: limits.minY, width: max(result[name].rect.maxX, min(limits.maxX, own.minX - 4)) - limits.minX, height: limits.height)
                    result.append(line)
                    continue
                }
                var next = line.pieces
                next[0].gap = max(0, own.minX - result[name].rect.maxX)
                result[name].pieces += next
                result[name].rect = result[name].rect.union(line.rect)
                result[name].limits = CGRect(x: limits.minX, y: limits.minY, width: max(limits.maxX, line.limits.maxX) - limits.minX, height: limits.height)
                continue
            }
            let before = result.lastIndex { other in
                guard let r = tag(other) else { return false }
                return abs(r.midY - own.midY) < own.height * 0.15 && abs(r.height - own.height) < own.height * 0.45
                    && own.minX >= r.maxX && own.minX - r.maxX < own.height * 1.2 && other.background.distance(to: line.background) <= 20
            }
            guard let before, let r = tag(result[before]) else { result.append(line); continue }
            var next = line.pieces
            next[0].gap = own.minX - r.maxX
            result[before].pieces += next
            result[before].rect = result[before].rect.union(line.rect)
            let limits = result[before].limits
            result[before].limits = CGRect(x: limits.minX, y: limits.minY, width: max(limits.maxX, line.limits.maxX) - limits.minX, height: limits.height)
            if line.sample.text.count > result[before].sample.text.count { result[before].sample = line.sample }
        }
        return result
    }

    /// A thin line between two rows makes them a list.
    private static func isDivided(_ a: CGRect, _ b: CGRect, _ background: PixelColor, _ frame: CapturedFrame) -> Bool {
        let x0 = Int32(max(a.minX, b.minX)), x1 = Int32(min(a.maxX, b.maxX))
        guard x1 - x0 > 10, b.minY - a.maxY > 4 else { return false }
        return frame.bgra.withUnsafeBufferPointer { p in
            func share(_ y: Int) -> Int32 { lt_row_share(p.baseAddress, Int32(frame.width * 4), Int32(y), x0, x1, background.bytes, 12) }
            // Letters that reach out of their line fill a little of a row; a divider half of it or more.
            return (Int(a.maxY) + 2..<max(Int(a.maxY) + 3, Int(b.minY) - 1)).contains { y in
                share(y) < 70 && [y - 3, y - 2].contains { share($0) > 94 } && [y + 2, y + 3].contains { share($0) > 94 }
            }
        }
    }

    /// A line that looks different from the end of the one before is something new.
    private static func continues(_ block: ScreenTextBlock, _ line: StyledLine) -> Bool {
        guard case .words(_, let style, let spans)? = block.pieces.last(where: { $0.words != nil })?.content,
              case .words(let text, let next, let nextSpans)? = line.pieces.first(where: { $0.words != nil })?.content else { return true }
        if let first = text.first, "#＃・•●■◆▶※".contains(first) { return false }
        return ([style] + spans.map(\.style)).contains { a in ([next] + nextSpans.map(\.style)).contains { a.looksLike($0) } }
    }

    /// The last words of one line and the first of the next belong to the same sentence.
    private static func join(_ a: [TextPiece], _ b: [TextPiece]) -> [TextPiece] {
        guard let last = a.last, let first = b.first,
              case .words(let left, let leftStyle, let leftSpans) = last.content,
              case .words(let right, let rightStyle, let rightSpans) = first.content else { return a + b }
        // The longer part decides what is normal; the other becomes a span of it.
        var style = leftStyle, spans = leftSpans + rightSpans
        if !leftStyle.looksLike(rightStyle) {
            if right.count > left.count {
                style = rightStyle
                spans = leftSpans + [TextSpan(text: left, style: leftStyle)] + rightSpans
            } else {
                spans = leftSpans + [TextSpan(text: right, style: rightStyle)] + rightSpans
            }
            spans.removeAll { $0.style.looksLike(style) }
        }
        let text = join(left, right)
        return a.dropLast() + [TextPiece(content: .words(text, style: style, spans: spans), gap: last.gap)] + b.dropFirst()
    }

    static func join(_ a: String, _ b: String) -> String {
        if a.hasSuffix("-"), let first = b.first, first.isLowercase { return String(a.dropLast()) + b }
        return isCJK(a.last) || isCJK(b.first) ? a + b : a + " " + b
    }

    static func isCJKLanguage(_ code: String?) -> Bool { code.map { ["ja", "zh", "ko", "yue"].contains($0.prefix(while: { $0 != "-" })) } ?? false }

    static func isCJK(_ c: Character?) -> Bool {
        guard let scalar = c?.unicodeScalars.first?.value else { return false }
        return (0x3000...0x9FFF).contains(scalar) || (0xAC00...0xD7AF).contains(scalar) || (0xF900...0xFAFF).contains(scalar)
            || (0xFF00...0xFFEF).contains(scalar)
    }

    // MARK: Languages

    /// Short labels ("設定", "Menu") can't be judged alone, so they take the language that most
    /// of the surrounding foreign text is in. Otherwise buttons would be left behind.
    static func assignLanguages(_ blocks: [ScreenTextBlock], forced: String?, target: String, main known: String?) -> [ScreenTextBlock] {
        var blocks = blocks
        if let forced {
            for i in blocks.indices { blocks[i].language = forced }
            return blocks
        }
        var weight: [String: Int] = [:]
        var unsure: [Int] = []
        for i in blocks.indices {
            let (language, confident) = guess(blocks[i].text)
            if let language, !isCJKLanguage(language), blocks[i].text.contains(where: { isCJK($0) && $0.isLetter }) {
                // "yutotuy 4日前" isn't Turkish: a name in front of it says nothing.
                unsure.append(i)
            } else if confident, let language {
                blocks[i].language = language
                if !same(language, target) { weight[language, default: 0] += blocks[i].text.count }
            } else {
                blocks[i].language = language
                unsure.append(i)
            }
        }
        let main = weight.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? known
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
