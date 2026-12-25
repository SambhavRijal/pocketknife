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
    /// A time or "(edited)" behind the words: a picture that goes along with their end, exactly as it was.
    var isTail = false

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
        /// What the page is in, once that is certain. It is given back with the next area.
        var main: String?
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
            let x = min(max(0, Int(rect.minX)), frame.width - 1)
            func hasInk(_ y: Int) -> Bool {
                let at = (y * frame.width + x) * 4
                return frame.bgra.withUnsafeBufferPointer { p in
                    lt_row_share(p.baseAddress, Int32(frame.width * 4), Int32(y), Int32(x), Int32(min(CGFloat(frame.width), rect.maxX)), [p[at], p[at + 1], p[at + 2]], 60) < 100
                }
            }
            guard hasInk(row) else { return false }
            // With nothing in between, what is at the edge belongs to the line beyond this one.
            let between = CGFloat(row) > rect.midY ? Int(rect.maxY)..<max(Int(rect.maxY), row) : row..<max(row, Int(rect.minY))
            return between.allSatisfy(hasInk)
        }
        var cut: CGFloat?, readFrom: Int?, half: [CGRect] = []
        var found: [ReadLine] = [], cutOff: [Range<Int>] = []
        let (read, main) = try sourceLanguage == "auto" ? readAutomatically(frame, area, target: target, known: main) : (StripReader.read(frame, area: area, language: sourceLanguage), main)
        for line in read {
            // Vision only answers 0.3, 0.5 or 1; a line with an emoji in it is always a 0.3.
            guard line.confidence > 0.25, !Self.isIcons(line) else { continue }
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
                half.append(rect)
                continue
            }
            found.append(isCount(line) ? line.part(line.text.index(after: line.text.startIndex)..<line.text.endIndex) : line)
        }
        found.removeAll { $0.isTwoRows(frame) }
        found = found.flatMap { $0.alone(frame).divided(frame) }.filter { line in line.text.contains(where: \.isLetter) }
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
        let even = UnevenGround.evened(frame, found.map(\.rect))
        frame.evened = even === frame ? nil : even
        nonisolated(unsafe) let plain = even.withoutLines(around: found.map(\.rect))
        plain.grounds = even.grounds
        _ = plain.luma // made once, before many threads want it
        parts.withUnsafeMutableBufferPointer { parts in
            nonisolated(unsafe) let parts = parts
            let found = found
            // The longest first, or the last one keeps all others waiting.
            let order = found.indices.sorted { found[$0].rect.width > found[$1].rect.width }
            DispatchQueue.concurrentPerform(iterations: found.count) { k in
                let i = order[k]
                var own = [found[i]]
                if let better = found[i].second?.wait() {
                    own = better.alone(frame).divided(frame)
                    for k in own.indices { own[k].starts = found[i].starts }
                }
                parts[i] = own.flatMap { line in letters(of: line, plain).filter { !hasLostNumber($0, line) } }
            }
        }
        let lines = joinTails(joinRows(parts.flatMap { $0 }.filter { !isInitial($0, frame) }), read, plain)
        var blocks = groupIntoBlocks(lines, frame, readFrom: area.minY)
        // More of this paragraph may follow below: read it in one go next time. While scrolling only a
        // low band is read, and a headline of three lines nearly fills it.
        if area.maxY < CGFloat(frame.height) {
            blocks.removeAll { block in
                let goesOn = half.contains { $0.minY - block.rect.maxY < block.lineHeight * 0.65 && abs($0.minX - block.rect.minX) < block.lineHeight }
                guard goesOn || block.rect.maxY + block.lineHeight * 1.2 > area.maxY, block.rect.minY > area.minY + (area.height < CGFloat(frame.height) * 0.3 ? 8 : area.height * 0.4) else { return false }
                cut = min(cut ?? block.rect.minY, block.rect.minY)
                return true
            }
        }
        blocks = assignLanguages(blocks, forced: sourceLanguage == "auto" ? nil : sourceLanguage, target: target, main: main)
        // "iPhone" on a Japanese page: nothing to translate, so not a pixel of it changes.
        blocks.removeAll { isCJKLanguage($0.language) && $0.texts.isEmpty }
        return Reading(blocks: blocks, cutOff: cutOff, unreadFrom: cut.map { Int($0) - 6 }, readFrom: readFrom, main: main)
    }

    /// What a line is made of. A button that says "購入する" must not end up as "する", so when a
    /// letter is taken for an icon, the line is looked at once more in other boxes.
    static func letters(of line: ReadLine, _ frame: CapturedFrame) -> [StyledLine] {
        func count(_ lines: [StyledLine]) -> Int { lines.flatMap(\.pieces).compactMap(\.words).joined().filter(\.isLetter).count }
        let plain = { LineAnalyser(frame: frame, line: line).lines() }
        let wanted = line.text.filter(\.isLetter).count, isSure = line.confidence > 0.4
        guard line.text.contains(where: isCJK) else { return plain() }
        // One word, such as a tag: with a letter missing or in several parts it was seen wrong.
        let isWord = wanted > 1 && wanted < 14 && !line.isShortened && line.text.allSatisfy { isCJK($0) && $0.isLetter }
        func parts(_ lines: [StyledLine]) -> Int { lines.flatMap(\.pieces).compactMap(\.words).count }
        func isWhole(_ lines: [StyledLine]) -> Bool { count(lines) == wanted && (!isWord || lines.count == 1 && parts(lines) == 1) }
        // Where recognition was hardly sure, an icon is likely.
        var best = isSure ? LineAnalyser(frame: frame, line: line.aligned(frame)).lines() : plain()
        if isWhole(best), parts(best) == 1 { return best }
        let other = isSure ? plain() : best
        if count(other) > count(best) || isWhole(other) && (!isWhole(best) || best.count == other.count && parts(best) > parts(other)) { best = other }
        // What follows was cut off well: the colours around a small tag only look as if more had to go.
        if line.isShortened, wanted > 1, count(best) < wanted, line.text.allSatisfy({ isCJK($0) && $0.isLetter }) {
            for inset in [0, 0.06, -0.06, 0.12, -0.12] {
                var next = line
                next.rect = line.rect.insetBy(dx: 0, dy: line.rect.height * inset)
                next.isShortened = false
                let lines = LineAnalyser(frame: frame, line: next.aligned(frame)).lines()
                if count(lines) == wanted, lines.count == 1, parts(lines) == 1 { return lines }
            }
        }
        guard isWord, !isWhole(best), best.count < 2 else { return best }
        for isInFront in [true, false] {
            guard let next = line.withoutPicture(frame, inFront: isInFront) else { continue }
            let lines = LineAnalyser(frame: frame, line: next.aligned(frame)).lines()
            if isWhole(lines) { return lines }
        }
        for inset in isSure ? [0.08, -0.08, 0.16, -0.16] : [] {
            var next = line
            next.rect = line.rect.insetBy(dx: 0, dy: line.rect.height * inset)
            let lines = LineAnalyser(frame: frame, line: next.aligned(frame)).lines()
            if isWhole(lines) { return lines }
        }
        if count(best) == wanted { return best }
        // Where it is certainly one word, half of it is worse than none.
        return line.confidence > 0.9 && wanted < 9 ? [] : best
    }

    /// The picture of someone without one: the first letter of a name in a coloured square, and something beside it.
    private static func isInitial(_ line: StyledLine, _ frame: CapturedFrame) -> Bool {
        guard line.pieces.count == 1, line.pieces[0].words?.count == 1 else { return false }
        let box = tag(line) ?? line.limits
        guard box.height > line.rect.height * 1.3, abs(box.width - box.height) < box.height * 0.25 else { return false }
        let from = Int(box.maxX) + 4, to = min(frame.width, Int(box.maxX + box.width)), y0 = max(0, Int(box.minY)), y1 = min(frame.height, Int(box.maxY))
        guard from < to, y0 < y1 else { return false }
        let page = Int(frame.luma[y0 * frame.width + from]), y = Int(line.rect.midY), own = Int(frame.luma[y * frame.width + Int(box.minX) + 4])
        guard abs(page - own) > 12 else { return false }
        return stride(from: y0, to: y1, by: 2).contains { y in (from..<to).contains { abs(Int(frame.luma[y * frame.width + $0]) - page) > 40 } }
    }

    /// "万件" of "6.9万件": without its number it says something else.
    private static func hasLostNumber(_ line: StyledLine, _ read: ReadLine) -> Bool {
        guard line.pieces.count == 1, let text = line.pieces[0].words, let first = text.first, "万千億件円".contains(first),
              let at = read.text.range(of: text)?.lowerBound, at > read.text.startIndex else { return false }
        return read.text[..<at].last { !$0.isWhitespace }?.isNumber == true
    }

    /// The page or speech bubble in front of a count is easily read as one more digit: "02.6万件".
    static func isCount(_ line: ReadLine) -> Bool {
        let text = line.text.filter { !$0.isWhitespace }
        guard text.first.map({ "0•●・◎○".contains($0) }) == true, text.dropFirst().first?.isNumber == true else { return false }
        let rest = text.dropFirst().drop { $0.isNumber || ".,".contains($0) }
        return ["件", "万", "千", "億", "人", "回", "円", "いいね"].contains { rest.hasPrefix($0) }
    }

    // MARK: Paragraphs

    /// Joins the lines of one paragraph, so it's translated as whole sentences. Rows of a list
    /// or menu stay separate: a line only continues when the one before it was full.
    static func groupIntoBlocks(_ input: [StyledLine], _ frame: CapturedFrame, readFrom top: CGFloat = 0) -> [ScreenTextBlock] {
        var blocks: [ScreenTextBlock] = []
        let all = joinTags(input).sorted(by: { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) })
        for line in all {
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
                // So do brackets, though the letters between them are as wide as before.
                let isSameLetter = line.em > 0 && block.em > 0 && abs(line.em - block.em) < block.em * 0.07 && gap < height * 0.5 && width > height * 8
                let isSameSize = abs(r.height - height) < height * (isSameLetter || width > height * 15 && r.width > height * 15 ? 0.5 : 0.3)
                if isTag || block.pieces.last?.isTail == true { return false }
                // A picture in front starts something new, such as the author under a title.
                if line.limits.minX > line.start + height * 0.5 { return false }
                // A title and the smaller line under it are two texts.
                if line.em > 0, block.em > 0, max(line.em, block.em) > min(line.em, block.em) * 1.25 { return false }
                if line.em > 0, block.em > 0, abs(line.em - block.em) > max(line.em, block.em) * 0.13, (line.em < block.em) == (r.height < height), abs(r.height - height) > height * 0.08 { return false }
                return isSameSize && gap > -height * 0.4 && gap < height * 0.65
                    && (sameLeft || sameCentre) && wasFull
                    && block.limits.maxX > r.maxX && continues(block, line) && !endsHere(block, line, all, frame, top, room: min(block.limits.maxX, line.limits.maxX) - last.maxX) && !isDivided(last, r, line.background, frame)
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

    /// Someone pressed Return after this line, as in a chat: the first word of the next one would have
    /// fitted, going by how far the lines around it reach, or there is more space than between others.
    private static func endsHere(_ block: ScreenTextBlock, _ next: StyledLine, _ all: [StyledLine], _ frame: CapturedFrame, _ top: CGFloat, room: CGFloat) -> Bool {
        let last = block.lines[block.lines.count - 1], height = last.height, start = last.minX
        var near = all.filter { abs($0.rect.minX - start) < height * 0.6 && abs($0.rect.height - height) < height * 0.35 && abs($0.rect.midY - last.midY) < height * 14 }.map(\.rect)
        let pitch = next.rect.midY - last.midY
        let em = next.em > 0 ? next.em : height * 0.85
        // It reaches the end of its column, so there the page wrapped it, whatever a footnote does to the boxes.
        let isFull = room < em * 3.2
        let steps = zip(near, near.dropFirst()).map { $1.midY - $0.midY }.filter { $0 > height * 0.9 }.sorted()
        let usual = steps.isEmpty ? pitch : steps[isFull ? steps.count / 2 : steps.count / 6]
        if pitch > usual * (isFull ? 1.35 : 1.22), pitch - usual > 3 { return true }
        guard !isFull, let text = next.pieces.first(where: { $0.words != nil })?.words else { return false }
        // Only a part of the page is read at a time; the lines above it still show how far they go.
        if last.minY - top < height * 14 { near += rows(above: min(top, last.minY), start, height, next.background, frame) }
        near.sort { $0.minY < $1.minY }
        // Lines that wrap end at about the same place, also where a picture beside them makes them shorter.
        let isAligned = near.filter { $0 != last && abs($0.midY - last.midY) < height * 4.6 && abs($0.maxX - last.maxX) < em * 1.3 }.count > 1
        let reach = near.map(\.maxX).max() ?? last.maxX
        if room > em * 12, !splitsWord(block.text, text) {
            // By far the longest of many, with a lot of room beside it: it didn't end there for want of space.
            // Forty characters and more are typed without Return, so then the page has wrapped them.
            let others = near.filter { $0 != last }
            if !isAligned, last.width < em * 42, others.count > 4, others.allSatisfy({ $0.maxX < last.maxX - em * 3 }) { return true }
            // Half of the lines around it, without more space between any of them, end early: nothing wraps here.
            let step = min(usual, pitch) * 1.22
            var from = near.firstIndex(of: last) ?? 0, to = from
            while from > 0, near[from].midY - near[from - 1].midY < step { from -= 1 }
            while to + 1 < near.count, near[to + 1].midY - near[to].midY < step { to += 1 }
            let row = near[from..<to], end = near[from...to].map(\.maxX).max()!
            if row.count > 2, row.filter({ $0.maxX < end - em * 3 }).count * 2 >= row.count { return true }
        }
        guard !isAligned else { return false }
        let word = text.prefix { !isCJK($0) && !$0.isWhitespace }.count
        return reach - last.maxX > em * (word > 0 ? CGFloat(word) * 0.6 : 1) + em * 3
    }

    /// A word that goes on in the next line, "ございま" and "せん": nobody presses Return there.
    private static func splitsWord(_ a: String, _ b: String) -> Bool {
        let a = String(a.suffix(12)), text = a + b.prefix(8), edge = text.index(text.startIndex, offsetBy: a.count)
        guard edge > text.startIndex, edge < text.endIndex else { return false }
        let words = NLTokenizer(unit: .word)
        words.string = text
        return words.tokenRange(at: edge).lowerBound < edge
    }

    /// Lines of text higher up that start at the same place, going by their pixels alone.
    private static func rows(above y: CGFloat, _ start: CGFloat, _ height: CGFloat, _ background: PixelColor, _ frame: CapturedFrame) -> [CGRect] {
        let x0 = max(0, Int(start - height * 0.2)), x1 = min(frame.width, Int(start + height * 2)), top = max(0, Int(y - height * 14)), bottom = min(frame.height, Int(y) - 2)
        guard x1 > x0, bottom > top else { return [] }
        let ground = Int(background.luma)
        func hasInk(_ x: Int, _ y: Int) -> Bool { abs(Int(frame.luma[y * frame.width + x]) - ground) > 40 }
        var result: [CGRect] = [], from: Int?
        for y in top..<bottom {
            if (x0..<x1).contains(where: { hasInk($0, y) }) { from = from ?? y; if y < bottom - 1 { continue } }
            guard let first = from else { continue }
            from = nil
            guard first > top, CGFloat(y - first) > height * 0.5, CGFloat(y - first) < height * 1.3,
                  !(max(0, x0 - Int(height * 0.8))..<x0).contains(where: { x in (first..<y).contains { hasInk(x, $0) } }) else { continue }
            var end = x0, x = x0
            while x < frame.width, CGFloat(x - end) < height * 1.3 {
                if stride(from: first, to: y, by: 2).contains(where: { hasInk(x, $0) }) { end = x }
                x += 1
            }
            result.append(CGRect(x: start, y: CGFloat(first), width: CGFloat(end + 1) - start, height: CGFloat(y - first)))
        }
        return result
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

    /// A time or "(edited)" behind the words can be read as a line of its own. It goes along with them all the same.
    private static func joinTails(_ input: [StyledLine], _ read: [ReadLine], _ frame: CapturedFrame) -> [StyledLine] {
        var result = input
        for own in read {
            let text = own.text.filter { !$0.isWhitespace }, r = own.rect
            let isTime = text.range(of: "^[0-9]{1,2}[:：][0-9]{2}([AaPp][\\p{Latin}\\p{Cyrillic}]{0,2})?$", options: .regularExpression) != nil
            guard isTime || text.range(of: "^[(（]?edited[)）]?$", options: [.regularExpression, .caseInsensitive]) != nil else { continue }
            func size(_ line: StyledLine) -> CGFloat { line.em > 0 ? line.em : line.rect.height * 0.85 }
            guard let i = result.indices.filter({ i in
                let line = result[i], shared = min(line.rect.maxY, r.maxY) - max(line.rect.minY, r.minY)
                guard line.pieces.last?.isTail != true, case .words(let words, let style, _)? = line.pieces.last(where: { $0.words != nil })?.content, style.highlight == nil, words.contains(where: { isCJK($0) && $0.isLetter }) else { return false }
                return shared > min(line.rect.height, r.height) * 0.6 && r.maxX > line.rect.maxX + size(line) && r.midX > line.rect.maxX && r.minX - line.rect.maxX < size(line) * 3.4
            }).max(by: { result[$0].rect.maxX < result[$1].rect.maxX }) else { continue }
            let line = result[i], em = size(line)
            /// Going left from there: where it starts, and where the thing before it ends, such as an emoji that wasn't read.
            func hasInk(_ x: CGFloat) -> Bool {
                frame.bgra.withUnsafeBufferPointer { lt_column_is($0.baseAddress, Int32(frame.width * 4), Int32(x), Int32(line.rect.minY), Int32(line.rect.maxY), line.background.bytes, 24) == 0 }
            }
            var from = r.midX.rounded(), before = line.rect.maxX, x = from
            while x > line.rect.maxX {
                if hasInk(x) { from = x } else if from - x > em * 0.3 { break }
                x -= 1
            }
            while x > line.rect.maxX, !hasInk(x) { x -= 1 }
            before = max(before, x)
            guard from - before < em * 1.5 else { continue }
            guard let area = LineAnalyser.tail(CGRect(x: from, y: line.rect.minY, width: r.maxX + 2 - from, height: line.rect.height), line.background, em, isTime: isTime,
                                               end: line.limits.maxX > r.maxX ? line.limits.maxX : nil, frame) else { continue }
            result[i].pieces.append(TextPiece(content: .picture(area), gap: max(1, area.minX - line.rect.maxX), isTail: true))
            result[i].rect.size.width = area.maxX - line.rect.minX
            result[i].limits.size.width = max(line.limits.maxX, area.maxX) - line.limits.minX
            result.removeAll { $0.rect.minX > line.rect.maxX && area.insetBy(dx: -4, dy: -4).contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) && !$0.pieces.contains { $0.words?.contains(where: isCJK) == true } }
        }
        // The small print beside a name isn't always read. Paler, lower than the name and alone behind it, it is its time.
        for i in result.indices {
            let line = result[i], em = line.em > 0 ? line.em : line.rect.height * 0.85
            guard line.pieces.count == 1, case .words(let words, let style, let spans)? = line.pieces.first?.content, spans.isEmpty, style.highlight == nil, words.count < 12, words.allSatisfy({ isCJK($0) && $0.isLetter }),
                  case let place = CGRect(x: line.rect.maxX + 3, y: line.rect.minY, width: em * 6, height: line.rect.height), place.maxX < min(line.limits.maxX, CGFloat(frame.width)),
                  !read.contains(where: { $0.rect.minX > line.rect.minX + em && $0.rect.intersects(place.insetBy(dx: 0, dy: line.rect.height * 0.25)) }) else { continue }
            let parts = frame.bgra.withUnsafeBufferPointer { p -> (from: CGFloat, to: CGFloat)? in
                func isFree(_ x: CGFloat) -> Bool { lt_column_is(p.baseAddress, Int32(frame.width * 4), Int32(x), Int32(place.minY), Int32(place.maxY), line.background.bytes, 24) != 0 }
                guard let from = stride(from: place.minX, to: place.minX + em * 1.5, by: 1).first(where: { !isFree($0) }) else { return nil }
                var end = from
                for x in stride(from: from, to: place.maxX, by: 1) { if !isFree(x) { end = x } else if x - end > em * 0.5 { return (from, end + 1) } }
                return nil
            }
            guard let parts, parts.to - parts.from > em * 1.7, parts.from - line.rect.maxX > em * 0.15,
                  let area = LineAnalyser.tail(CGRect(x: parts.from, y: line.rect.minY, width: parts.to - parts.from, height: line.rect.height), line.background, em, isTime: true, end: nil, frame), area.height < em * 0.85 else { continue }
            let ink = PixelColor(frame.bgra.withUnsafeBufferPointer { lt_cell($0.baseAddress, Int32(frame.width * 4), Int32(area.minX), Int32(area.minY), Int32(area.width), Int32(area.height), line.background.bytes, 0) }.fg)
            guard ink.distance(to: style.color) > 60 else { continue }
            result[i].pieces.append(TextPiece(content: .picture(area), gap: max(1, area.minX - line.rect.maxX), isTail: true))
            result[i].rect.size.width = area.maxX - line.rect.minX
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
        // Rows of a list that end in a number of their own, like how many comments there are.
        if block.pieces.count > 1, let end = block.pieces.last?.words?.trimmingCharacters(in: .whitespaces) {
            let digits = end.drop { !$0.isNumber }
            if digits.count > 1, end.count - digits.count < 2, digits.allSatisfy(\.isNumber) { return false }
        }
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

    /// Without a language to look for, what the page is in is settled first and then kept, so
    /// nothing is translated from one language now and from another a moment later.
    private static func readAutomatically(_ frame: CapturedFrame, _ area: CGRect, target: String, known: String?) throws -> ([ReadLine], String?) {
        // Most people translate the same language every day: begin with the one from last time.
        let key = "screenTranslate.lastLanguage"
        let first = known ?? UserDefaults.standard.string(forKey: key).flatMap { same($0, target) ? nil : $0 } ?? "auto"
        var lines = try StripReader.read(frame, area: area, language: first), language = settle(lines, target, known)
        if first != "auto", !suits(lines, first, language) {
            lines = try StripReader.read(frame, area: area, language: "auto")
            language = settle(lines, target, known)
        }
        guard let language else { return (lines, nil) }
        if language != known {
            UserDefaults.standard.set(language, forKey: key)
            // Finding out the language leaves out short labels, so this once it is read again.
            if isCJKLanguage(language), first == "auto" || !isCJKLanguage(first) { lines = try StripReader.read(frame, area: area, language: language) }
        }
        return (lines, language)
    }

    /// The model for one script reads another as nonsense, and is hardly ever sure of it.
    private static func suits(_ lines: [ReadLine], _ language: String, _ found: String?) -> Bool {
        if let found, !same(found, language), !(isCJKLanguage(found) && isCJKLanguage(language)) { return false }
        guard lines.count > 3 else { return true }
        return lines.filter { $0.confidence < 0.4 }.count * 10 < lines.count * (isCJKLanguage(language) ? 6 : 4)
    }

    /// The language of a page: the one most of its text is in, other than the target. nil as long
    /// as there is too little to be certain.
    private static func settle(_ lines: [ReadLine], _ target: String, _ known: String?) -> String? {
        var amount: [Script: Int] = [:], text: [Script: String] = [:], kana = 0
        for line in lines where line.confidence > 0.25 && !isIcons(line) {
            guard let script = Script(line.text) else { continue }
            let letters = line.text.filter(\.isLetter)
            // Names and buttons in Latin letters are on every page; only sentences tell.
            guard script != .latin || line.text.split(separator: " ").count > 2 else { continue }
            // A toolbar can be read as a few characters between symbols, but never for sure.
            if script == .chinese || script == .japanese {
                guard line.confidence > 0.4, letters.filter({ isCJK($0) }).count > 3, letters.count * 10 > line.text.filter({ !$0.isWhitespace }).count * 7 else { continue }
            }
            amount[script, default: 0] += letters.count
            text[script, default: ""] += line.text + "\n"
            if script == .chinese || script == .japanese { kana += letters.filter(isKana).count }
        }
        let ideographs = (amount[.chinese] ?? 0) + (amount[.japanese] ?? 0)
        var found: [(language: String, weight: Int)] = []
        if ideographs > 7 {
            let isJapanese = kana * 100 > ideographs * (known.map { same($0, "ja") } == true ? 4 : 10)
            if isJapanese { found.append(("ja", ideographs)) } else if let own = guess((text[.chinese] ?? "") + (text[.japanese] ?? ""), ["zh-Hans", "zh-Hant"], 0.6) { found.append((own, ideographs)) }
        }
        for (script, count) in amount where script != .chinese && script != .japanese && count > (script == .latin ? 60 : 12) {
            if let own = script.only ?? guess(text[script]!, script.languages, 0.8) { found.append((own, script == .latin ? count / 3 : count)) }
        }
        found.removeAll { same($0.language, target) }
        guard let best = found.max(by: { ($0.weight, $0.language) < ($1.weight, $1.language) }) else { return known }
        // As long as a good part of the text is still in it, it stays.
        if let known, let own = found.first(where: { same($0.language, known) }), own.weight * 3 > best.weight { return known }
        return best.language
    }

    static func assignLanguages(_ blocks: [ScreenTextBlock], forced: String?, target: String, main: String?) -> [ScreenTextBlock] {
        var blocks = blocks
        for i in blocks.indices { blocks[i].language = language(of: blocks[i].text, forced: forced, target: target, main: main) }
        return blocks
    }

    /// A short label ("設定", "Menu") can't be judged alone, so it is taken to be in the language of
    /// the page, or left alone. Only its letters or a whole sentence say something else.
    private static func language(of text: String, forced: String?, target: String, main: String?) -> String? {
        guard let script = Script(text) else { return forced }
        let count = text.filter(\.isLetter).count
        // Already in the target language, however short, as long as that is certain.
        let hasCJK = text.filter { isCJK($0) && $0.isLetter }.count * 9 > count
        if script == .latin, !hasCJK, count > 11, text.contains(" "), guess(text, [], 0.85).map({ same($0, target) }) == true { return target }
        if let forced { return forced }
        // A short English line that was read badly can pass for Dutch.
        let isSentence = count > 60 && text.split(separator: " ").count > 9
        switch script {
        case .japanese: return main.map { same($0, "zh") } == true && text.filter(isKana).count * 5 < count ? main : text.filter(isKana).count > 1 || main.map { same($0, "ja") } == true ? "ja" : nil
        case .chinese: return isCJKLanguage(main) && main.map({ same($0, "ko") }) != true ? main : count > 11 ? guess(text, ["zh-Hans", "zh-Hant"], 0.6) : nil
        case .latin:
            if hasCJK, isCJKLanguage(main) { return main }
            if isSentence, let own = guess(text, [], 0.95) { return own }
            return Script.latin.holds(main) ? main : nil
        default:
            guard count > 2 || script.holds(main) || script.only.map({ own in main.map { same($0, own) } == true }) == true else { return nil }
            return script.only ?? (script.holds(main) ? main : guess(text, script.languages, count > 20 ? 0.6 : 0.9))
        }
    }

    private static func isKana(_ c: Character) -> Bool { c.unicodeScalars.first.map { (0x3041...0x30FA).contains($0.value) } ?? false }

    private static func guess(_ text: String, _ among: [String], _ least: Double) -> String? {
        let recognizer = NLLanguageRecognizer()
        if !among.isEmpty { recognizer.languageConstraints = among.map { NLLanguage($0) } }
        recognizer.processString(text)
        guard let (language, share) = recognizer.languageHypotheses(withMaximum: 1).first, language != .undetermined, share >= least else { return nil }
        return language.rawValue
    }

    /// What most letters of a text are.
    private enum Script {
        case latin, japanese, chinese, korean, cyrillic, arabic, thai, hindi, greek, hebrew

        init?(_ text: String) {
            var count: [Script: Int] = [:], hasKana = false
            for c in text where c.isLetter {
                guard let u = c.unicodeScalars.first?.value else { continue }
                let script: Script? = switch u {
                case 0x3041...0x30FF, 0xFF66...0xFF9F: .japanese
                case 0x3400...0x9FFF, 0xF900...0xFAFF, 0x3005: .chinese
                case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: .korean
                case 0x41...0x24F, 0x1E00...0x1EFF, 0xFF21...0xFF5A: .latin
                case 0x400...0x52F: .cyrillic
                case 0x600...0x6FF, 0x750...0x77F: .arabic
                case 0xE00...0xE7F: .thai
                case 0x900...0x97F: .hindi
                case 0x370...0x3FF: .greek
                case 0x590...0x5FF: .hebrew
                default: nil
                }
                if script == .japanese { hasKana = true }
                if let script { count[script == .japanese ? .chinese : script, default: 0] += 1 }
            }
            // One Japanese word holds as much as several Latin letters.
            count[.chinese]? *= 3
            count[.korean]? *= 2
            guard let most = count.max(by: { $0.value < $1.value })?.key else { return nil }
            self = most == .chinese && hasKana ? .japanese : most
        }

        /// Languages that share it, when it isn't only one's.
        var languages: [String] { self == .cyrillic ? ["ru", "uk"] : [] }
        var only: String? {
            switch self {
            case .korean: "ko"
            case .thai: "th"
            case .arabic: "ar"
            case .hindi: "hi"
            case .greek: "el"
            case .hebrew: "he"
            default: nil
            }
        }

        func holds(_ language: String?) -> Bool {
            guard let language else { return false }
            let isCyrillic = ["ru", "uk"].contains { ScreenReader.same($0, language) }
            if self == .cyrillic { return isCyrillic }
            return !isCyrillic && !ScreenReader.isCJKLanguage(language) && !["th", "ar", "hi", "el", "he"].contains { ScreenReader.same($0, language) }
        }
    }

    /// A row of icons can be read as a few letters made of boxes and strokes ("口 品 Day 面").
    static func isIcons(_ line: ReadLine) -> Bool {
        let boxes = Set("口ロ品日白目田曲団図画面区四血十一二三ニミ山川凹凸冊甲申由旦井回国困占古吉土士エ工㗊出おくー")
        var letters: [Character] = [], odd = 0, latin = 0, isCounted = false, before: Character = " "
        for c in line.text where !c.isWhitespace {
            if isCJK(c), c.isLetter {
                letters.append(c)
                if before.isNumber, c >= "一" { isCounted = true } // "3日", "10回"
            } else if c.isLetter { latin += 1 } else if !c.isNumber, !"・、。，．,.:：/()（）「」『』[]【】％%¥￥$-ー〜~+＋!?！？&'’…".contains(c) { odd += 1 }
            before = c
        }
        guard !letters.isEmpty, letters.count < 9 else { return false }
        // An arrow beside a number: "3 ↑", "4 →".
        if letters.count == 1, "个一ケヶ↑→".contains(letters[0]), latin == 0, line.text.contains(where: \.isNumber) { return true }
        if letters.allSatisfy(boxes.contains) {
            if isCounted, latin + odd == 0 { return false }
            return latin + odd > 0 || Set(letters).count == 1
        }
        // "人 Day◎": one lonely character, or more symbols than characters, and not certain at all.
        if line.confidence < 0.6, !isCounted, letters.count == 1 && latin > 1 || odd > letters.count { return true }
        return line.confidence < 0.4 && !isCounted && letters.count == 1 && letters[0] != "第" && line.text.contains(where: \.isNumber)
    }

    static func same(_ a: String, _ b: String) -> Bool {
        Locale.Language(identifier: a).languageCode == Locale.Language(identifier: b).languageCode
    }
}
