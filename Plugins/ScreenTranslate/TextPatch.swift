import AppKit
import CoreText

/// One translated piece of text, tied to the original pixels it replaces.
final class TextPatch: @unchecked Sendable {
    var id = 0
    let text: String
    let source: [UInt8]          // original luma, used to find it in each new frame
    let background: UInt8
    let width: Int, height: Int
    private(set) var x: Int
    var y: Int                   // keeps moving while scrolled out of view
    var visibleRows: Range<Int>?
    var missedFrames = 0
    /// The letters are still there, but what is behind them changed.
    var isStale = false
    var isDrawing = false
    /// Patches this one takes the place of once it is drawn.
    var replaces: [Int] = []
    var image: CGImage? { didSet { selectedImage = nil } }
    /// The original is selected, or the mouse is over it: its letters stand on another colour.
    private(set) var selection: TextSelection?
    private var unclearFrames = 0
    private var selectedImage: CGImage?
    /// The rows it was read from, to be read again once this is gone.
    let rowHashes: [UInt64]

    private(set) var block: ScreenTextBlock
    /// Where it was when it was read.
    let originalY: CGFloat, originalX: CGFloat
    private var shift: CGFloat { CGFloat(x) - originalX }
    private let foreground: UInt8
    private let colorSpace: CGColorSpace
    /// The original's text painted over, transparent wherever there was none.
    private let erased: [UInt8]
    /// What stays visible in the patch, like a text that wasn't read: nothing is drawn over it.
    private let kept: [Bool]
    /// Places in the patch that show nothing but the page, and the colour it has there now.
    private let bare: [(x: Int, y: Int)]
    private(set) var ground: PixelColor
    /// The page behind it took on another colour, so it has to be drawn once more.
    var needsColor = false
    private let useDarkLabel: Bool
    private let pictures: [CGImage?]
    private enum Anchor { case left, centre, right }
    private var anchor: Anchor
    private var font: FontMatcher.Match
    private static let brackets = "「『【（〔《〈［"
    /// Where its column starts. An opening bracket has half a letter of space in front.
    private var columnLeft: CGFloat {
        let left = block.lines.dropFirst().map(\.minX).min() ?? .infinity, own = block.lines[0].minX
        return min(left, block.text.first.map(Self.brackets.contains) == true ? own - block.lineHeight * 0.45 : own)
    }
    /// Footnotes and numbers in the line make its letters hard to measure.
    private var isUnsure: Bool { block.text.contains("[") || block.text.contains("［") || block.sample.text.count < 3 }
    /// Narrow letters for a whole column of paragraphs, or for none of it.
    private var isColumnNarrow: Bool?
    /// A time or "(edited)" goes along with its end.
    private var hasTail: Bool { block.pieces.last?.isTail == true }
    private var isOneSize: Bool { spanScales.allSatisfy { $0 == 1 } }
    private var needsNarrow: Bool {
        let all = block.lines.map(\.width).reduce(0, +) * 1.35, room = CGFloat(width) - 2 - inkLeft
        return all > room * CGFloat(block.lines.count) * 0.96
    }
    /// A message in a bubble of its own, which is just large enough for it.
    private var isBubble = false
    /// Part of such a message: a bubble ends right beside it, and right above or below it.
    private var isInBubble = false
    /// The first and last row inside of it, in the patch.
    private var inside: (top: CGFloat, bottom: CGFloat)?
    /// Where the lines of its column start, in the frame: before the margin of the first letter.
    private var columnStart: CGFloat?
    private var startLeft: CGFloat { columnStart.map { $0 - originalX } ?? inkLeft }
    /// From one line to the next.
    private var pitch: CGFloat = 0
    /// Other lines start where it does, though it was taken for the end of a row.
    private var startsColumn = false
    /// One paragraph that was read in parts. They are measured as copies, so that none waits for another.
    private final class Paragraph { let parts: [TextPatch]; init(_ parts: [TextPatch]) { self.parts = parts } }
    private var paragraph: Paragraph?
    /// This patch without the words of the others it waits for.
    private var drawn: TextPatch?
    /// The step it needed when it was drawn or measured.
    private var needed = 0
    /// A line that was read in two parts around an emoji: the second goes on where the first ends now.
    private final class Row { let first, second: TextPatch; var isApart = false; init(_ a: TextPatch, _ b: TextPatch) { first = a; second = b } }
    private var row: (whole: Row, isFirst: Bool)?
    /// The "#" in front of a channel's name: where it starts, and where the name does.
    private let sign: (start: CGFloat, next: CGFloat)?
    /// One size for all rows of the list it is in.
    private var listScale: CGFloat?
    private var isRow: Bool { block.lines.count == 1 && anchor == .left && box == nil && !isBoxed && block.pieces.first?.words != nil && block.pieces[0].highlight == nil }
    private var isCell: Bool { block.lines.count == 1 && (isBoxed || anchor == .centre) && box == nil && block.pieces.first?.words != nil && block.pieces[0].highlight == nil }
    /// A few lines, not a paragraph to read: three wide lines are part of one.
    private var isHeadline: Bool { !isBubble && (2...(block.rect.width < block.lineHeight * 24 ? 4 : 2)).contains(block.lines.count) && anchor == .left && block.rect.width < block.lineHeight * 36 }
    private var spanWeights: [NSFont.Weight] = []
    /// How large every style is beside the main one: a small category after a headline stays small.
    private var spanScales: [CGFloat] = []
    /// How much higher than the main one it stands.
    private var spanLifts: [CGFloat] = []
    /// The line under or through every style, in the same order as the weights.
    private var rules: [RuleBox?] = []
    private let baseline: CGFloat, inkLeft: CGFloat, inkRight: CGFloat   // inside the patch
    /// How much further in the first line starts than the others.
    private let indent: CGFloat
    private let color: PixelColor
    /// It stands inside a button or tag.
    private var isBoxed: Bool
    /// Another text of the same line follows it.
    private let isBeside: Bool
    /// The button it stands in, when that can grow with its words, and the pixels of it.
    private let box: StretchBox?
    private let boxPixels: [UInt8]
    /// How much of each row is outside of the picture it stands on, from the left and from the right.
    private let outside: [(Int, Int)]
    /// Where what is taken out goes on beside it: half a tag or picture would be left over, unless
    /// the new tag covers that. A place in the patch, the one beside it, and its colour there.
    private let torn: [(at: Int, beside: Int?, color: PixelColor)]

    /// Its fullest row, by which the same words are recognised anywhere else.
    let key: (row: Int, hash: UInt64, strip: Int)?

    /// The same words once more, further up or down.
    init(_ o: TextPatch, y: Int) {
        text = o.text; source = o.source; background = o.background; width = o.width; height = o.height
        x = o.x; self.y = y; image = o.image; rowHashes = o.rowHashes; block = o.block
        originalY = o.originalY; originalX = o.originalX; foreground = o.foreground; colorSpace = o.colorSpace
        erased = o.erased; kept = o.kept; bare = o.bare; ground = o.ground; useDarkLabel = o.useDarkLabel; pictures = o.pictures
        anchor = o.anchor; font = o.font; isColumnNarrow = o.isColumnNarrow; listScale = o.listScale; isBubble = o.isBubble; isInBubble = o.isInBubble; inside = o.inside; columnStart = o.columnStart; pitch = o.pitch; startsColumn = o.startsColumn
        paragraph = o.paragraph; drawn = o.drawn; needed = o.needed; row = o.row; sign = o.sign
        spanWeights = o.spanWeights; spanScales = o.spanScales; spanLifts = o.spanLifts; rules = o.rules
        baseline = o.baseline; inkLeft = o.inkLeft; inkRight = o.inkRight; indent = o.indent; color = o.color
        isBoxed = o.isBoxed; isBeside = o.isBeside; box = o.box; boxPixels = o.boxPixels; outside = o.outside; torn = o.torn; key = o.key
    }

    /// A coloured picture or card with text on it can look like a tag that is cut off above or below.
    /// A tag gets wider with its words; this doesn't, so its colour is simply what is behind them.
    private static func withoutCard(_ block: ScreenTextBlock, _ frame: CapturedFrame) -> ScreenTextBlock {
        guard block.lines.count == 1 else { return block }
        var ground: PixelColor?
        for piece in block.pieces {
            guard case .words(_, let style, let spans) = piece.content, let h = style.highlight?.rect, spans.allSatisfy({ $0.style.background.distance(to: style.background) <= 20 }) else { return block }
            let reach = Int(block.lineHeight), sides = [Int(h.minX) + 3, Int(h.maxX) - 4]
            func color(_ x: Int, _ y: Int) -> PixelColor { let i = (y * frame.width + x) * 4; return PixelColor((frame.bgra[i], frame.bgra[i + 1], frame.bgra[i + 2])) }
            guard sides.allSatisfy({ $0 >= 0 && $0 < frame.width }), [Int(h.maxY)..<Int(h.maxY) + reach, Int(h.minY) - reach..<Int(h.minY)].contains(where: { rows in
                rows.lowerBound >= 0 && rows.upperBound < frame.height && rows.allSatisfy { y in sides.allSatisfy { color($0, y).distance(to: style.background) <= 30 } }
            }) else { return block }
            ground = style.background
        }
        guard let ground else { return block }
        var block = block
        block.background = ground
        block.pieces = block.pieces.map { piece in
            guard case .words(let text, var style, var spans) = piece.content else { return piece }
            style.highlight = nil
            for i in spans.indices { spans[i].style.highlight = nil }
            return TextPiece(content: .words(text, style: style, spans: spans), gap: piece.gap)
        }
        return block
    }

    /// The first stroke of a line can reach a little further than its box, like the bar on top of 了.
    private static func withFirstStroke(_ block: ScreenTextBlock, _ frame: CapturedFrame) -> ScreenTextBlock {
        guard block.pieces.first?.words != nil, block.pieces.allSatisfy({ $0.highlight == nil }) else { return block }
        var block = block
        for i in block.lines.indices {
            let line = block.lines[i], over = (line.height * 0.1).rounded(), reach = (line.height * 0.2).rounded()
            let top = Int32(max(0, line.minY - over)), foot = Int32(min(CGFloat(frame.height), line.maxY))
            let free = frame.bgra.withUnsafeBufferPointer { p in
                stride(from: CGFloat(0), through: reach, by: 1).first { d in
                    let x = line.minX - d - 1
                    return x < 0 || lt_column_is(p.baseAddress, Int32(frame.width * 4), Int32(x), top, foot, block.background.bytes, 24) != 0
                }
            }
            guard let free, free > 0, line.minX - free >= block.limits.minX else { continue }
            if block.sample.rect.minX == line.minX, block.sample.rect.minY < line.maxY, block.sample.rect.maxY > line.minY {
                block.sample.rect = CGRect(x: line.minX - free, y: block.sample.rect.minY, width: block.sample.rect.width + free, height: block.sample.rect.height)
            }
            block.lines[i] = CGRect(x: line.minX - free, y: line.minY, width: line.width + free, height: line.height)
        }
        return block
    }

    /// The bubble of a message with an emoji in it: its colour is what is behind both, and it ends where the bubble does.
    private static func withoutBubble(_ block: ScreenTextBlock, _ frame: CapturedFrame) -> ScreenTextBlock {
        let pictures = block.pieces.compactMap { piece -> CGRect? in if case .picture(let rect) = piece.content { return rect }; return nil }
        // Also a sentence alone in a high one, or a word with an emoji behind it that wasn't read. A label isn't one.
        let isAlone = pictures.isEmpty
        guard block.lines.count == 1, !isAlone || block.pieces.count == 1 && (block.pieces[0].highlight?.rect.height ?? 0) > block.lineHeight * 1.6 else { return block }
        let original = block
        var bubble = CGRect.null, ground: PixelColor?
        for piece in block.pieces {
            guard case .words(_, let style, let spans) = piece.content else { continue }
            guard let h = style.highlight?.rect, spans.isEmpty, ground.map({ $0.distance(to: style.background) <= 20 }) ?? true else { return block }
            bubble = bubble.union(h); ground = style.background
        }
        guard let ground, !bubble.isNull else { return block }
        // The same colour goes on right behind the emoji.
        let y = Int(bubble.minY) + 3
        guard y >= 0, y < frame.height, pictures.allSatisfy({ r in
            [Int(r.minX) + 1, Int(r.midX), Int(r.maxX) - 2].allSatisfy { x in
                guard x >= 0, x < frame.width else { return false }
                let i = (y * frame.width + x) * 4
                return PixelColor((frame.bgra[i], frame.bgra[i + 1], frame.bgra[i + 2])).distance(to: ground) <= 30
            }
        }) else { return block }
        var block = block
        block.background = ground
        block.pieces = block.pieces.map { piece in
            guard case .words(let text, var style, let spans) = piece.content else { return piece }
            style.highlight = nil
            return TextPiece(content: .words(text, style: style, spans: spans), gap: piece.gap)
        }
        let inside = Surroundings(block.lines[0], ground, frame)
        if let left = inside.left, let right = inside.right, let top = inside.top, let bottom = inside.bottom {
            block.limits = block.limits.intersection(CGRect(x: left, y: top, width: right - left, height: bottom - top))
        } else if isAlone {
            // Its round ends, from how far its colour goes in a row near the top or the foot of it.
            func isGround(_ x: Int, _ y: Int) -> Bool {
                guard x >= 0, x < frame.width, y >= 0, y < frame.height else { return false }
                let i = (y * frame.width + x) * 4
                return PixelColor((frame.bgra[i], frame.bgra[i + 1], frame.bgra[i + 2])).distance(to: ground) <= 16
            }
            guard let h = original.pieces[0].highlight, h.radius <= h.rect.height * 0.55 else { return original }
            let away = (bubble.height * 0.1).rounded(), radius = min(h.radius, bubble.height / 2), middle = Int(bubble.midX)
            let inset = radius > away ? radius - (radius * radius - (radius - away) * (radius - away)).squareRoot() : 0
            let ends = [Int(bubble.minY + away), Int(bubble.maxY - away) - 1].map { y -> (CGFloat, CGFloat) in
                var a = middle, b = middle
                while isGround(a - 1, y) { a -= 1 }
                while isGround(b + 1, y) { b += 1 }
                return (CGFloat(a) - inset, CGFloat(b + 1) + inset)
            }
            let left = ends.map(\.0).min()!.rounded(), right = ends.map(\.1).max()!.rounded(), y = Int(bubble.midY)
            guard isGround(Int(left) + 3, y), isGround(Int(right) - 4, y), !isGround(Int(left) - 3, y), !isGround(Int(right) + 3, y) else { return original }
            block.limits = block.limits.intersection(CGRect(x: left, y: bubble.minY, width: right - left, height: bubble.height))
        }
        return !isAlone || isSentence(block) || withEmoji(block, frame).pieces.count > 1 ? block : original
    }

    /// Its emoji, whole ones and nothing of the next line, and those behind its end that weren't read.
    private static func withEmoji(_ block: ScreenTextBlock, _ frame: CapturedFrame) -> ScreenTextBlock {
        var block = block
        // What follows is looked for in front of a tail.
        if let tail = block.pieces.last, tail.isTail, case .picture(let rect) = tail.content {
            let last = block.lines.count - 1, limits = block.limits, line = block.lines[last]
            block.pieces.removeLast()
            block.lines[last].size.width = rect.minX - tail.gap - line.minX
            block.limits.size.width = rect.minX - limits.minX
            block = withEmoji(block, frame)
            block.pieces.append(TextPiece(content: tail.content, gap: max(1, rect.minX - block.lines[last].maxX), isTail: true))
            block.lines[last].size.width = line.width
            block.limits = limits
            return block
        }
        let end = block.lines.count - 1, em = block.em > 0 ? block.em : block.lines[end].height * 0.8
        guard em > 8, block.pieces.allSatisfy({ $0.highlight == nil }) else { return block }
        let page = CGRect(x: 0, y: 0, width: frame.width, height: frame.height).intersection(block.limits)
        func pixel(_ x: Int, _ y: Int) -> PixelColor { let i = (y * frame.width + x) * 4; return PixelColor((frame.bgra[i], frame.bgra[i + 1], frame.bgra[i + 2])) }
        func isInk(_ x: Int, _ y: Int) -> Bool { pixel(x, y).distance(to: block.background) > 40 }
        /// From the middle of it up and down to the empty rows that end it. nil: it goes on, so it is part of something larger.
        func whole(_ r: CGRect) -> CGRect? {
            let columns = max(0, Int(r.minX))..<min(frame.width, Int(r.maxX)), middle = Int(r.midY), reach = Int(em * 0.75)
            guard !columns.isEmpty else { return nil }
            func isFree(_ y: Int) -> Bool { y < Int(page.minY) || y >= Int(page.maxY) || !columns.contains { isInk($0, y) } }
            guard let up = (Int(em * 0.35)...reach).first(where: { isFree(middle - $0) }), let down = (Int(em * 0.35)...reach).first(where: { isFree(middle + $0) }) else { return nil }
            return CGRect(x: r.minX, y: CGFloat(middle - up + 1), width: r.width, height: CGFloat(up + down - 1))
        }
        for i in block.pieces.indices {
            if case .picture(let rect) = block.pieces[i].content, rect.height > em * 0.6, rect.height < em * 1.8 { block.pieces[i].content = .picture(whole(rect) ?? rect) }
        }
        /// The next thing in the line: its columns, up to an empty one, or to more of them between the strokes of a letter.
        func next(_ from: CGFloat, _ gap: CGFloat, inner: Int = 1) -> CGRect? {
            let line = block.lines[end], rows = max(0, Int(line.midY - em * 0.45))..<min(frame.height, Int(line.midY + em * 0.45))
            func isFree(_ x: Int) -> Bool { !rows.contains { isInk(x, $0) } }
            let start = Int(from), last = min(Int(page.maxX), start + Int(gap + em * 1.5))
            guard !rows.isEmpty, start < last, let left = (start..<last).first(where: { !isFree($0) }), CGFloat(left) - from <= gap,
                  let right = (left..<last).first(where: { x in (x..<x + inner).allSatisfy { $0 >= frame.width || isFree($0) } }) else { return nil }
            return CGRect(x: CGFloat(left), y: line.midY - em * 0.45, width: CGFloat(right - left), height: em * 0.9)
        }
        func isEmoji(_ rect: CGRect) -> Bool {
            var ink = 0, colourful = 0
            for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) where isInk(x, y) {
                let c = pixel(x, y).bytes
                ink += 1
                if Int(c[0...2].max()!) - Int(c[0...2].min()!) > 70 { colourful += 1 }
            } }
            return rect.height > em * 0.6 && rect.height < em * 1.4 && colourful * 5 > ink * 2 && !isOnlyLetters(rect, rect, block, frame, isInside: true)
        }
        // An emoji at the end can have been read as a letter: the line ends before it.
        if block.pieces.last?.words != nil, block.lines[end].width > em * 2 {
            let line = block.lines[end], rows = max(0, Int(line.midY - em * 0.45))..<min(frame.height, Int(line.midY + em * 0.45))
            func isFree(_ x: Int) -> Bool { !rows.contains { isInk(x, $0) } }
            let from = Int(line.maxX - em * 1.7), to = min(frame.width, Int(line.maxX) + 3)
            if from >= 0, from < to, let last = (from..<to).last(where: { !isFree($0) }), let before = (from..<last).last(where: isFree), let foot = (from..<before).last(where: { !isFree($0) }),
               CGFloat(last - before) > em * 0.6, let rect = whole(CGRect(x: CGFloat(before + 1), y: line.midY - em * 0.45, width: CGFloat(last - before), height: em * 0.9)), isEmoji(rect) {
                block.lines[end].size.width = CGFloat(foot + 1) - line.minX
                if block.sample.rect.maxX > CGFloat(foot + 1), block.sample.text.count > 2, block.sample.rect.minY < line.maxY, block.sample.rect.maxY > line.minY {
                    block.sample = (String(block.sample.text.dropLast()), CGRect(x: block.sample.rect.minX, y: block.sample.rect.minY, width: CGFloat(foot + 1) - block.sample.rect.minX, height: block.sample.rect.height))
                }
            }
        }
        var at = block.lines[end].maxX
        /// A full stop: small, in the lower half, and the last thing there.
        func isStop(_ r: CGRect) -> Bool {
            r.width > em * 0.15 && next(r.maxX, em * 0.6) == nil && !(Int(r.minX)..<Int(r.maxX)).contains { x in (Int(r.minY)..<Int(r.midY)).contains { isInk(x, $0) } }
        }
        // The last letter can stand outside of the box it was read in.
        if block.pieces.last?.words != nil, ScreenReader.isCJKLanguage(block.language),
           let more = [3, 1].lazy.compactMap({ next(at, em * 0.3, inner: $0) }).first(where: { ($0.width > em * 0.6 || isStop($0)) && $0.width < em * 1.15 && isOnlyLetters($0, block.lines[end], block, frame) }) {
            if abs(block.sample.rect.maxX - at) <= 2 { block.sample.rect.size.width = more.maxX - block.sample.rect.minX }
            block.lines[end].size.width = more.maxX - block.lines[end].minX
            at = more.maxX
        }
        for _ in 0..<6 {
            guard let found = next(at, em * 0.55), found.width > em * 0.6, found.width < em * 1.4, let rect = whole(found),
                  [Int(rect.minX) - 1, Int(rect.maxX)].allSatisfy({ x in x >= 0 && x < frame.width && !(Int(rect.minY)..<Int(rect.maxY)).contains { isInk(x, $0) } }) else { break }
            // Colourful, and not in the colour of the letters.
            guard isEmoji(rect) else { break }
            block.pieces.append(TextPiece(content: .picture(rect), gap: rect.minX - at))
            block.lines[end].size.width = rect.maxX - block.lines[end].minX
            at = rect.maxX
        }
        return block
    }

    /// The gap after a "#" is wider than a space, and often it isn't read at all.
    private static func sign(_ block: ScreenTextBlock, _ frame: CapturedFrame) -> (start: CGFloat, next: CGFloat)? {
        guard block.lines.count == 1, let words = block.pieces.first?.words, let mark = words.first, "#＃".contains(mark), words.count > 1 else { return nil }
        let line = block.lines[0], size = block.em > 0 ? block.em : line.height * 0.85
        return frame.bgra.withUnsafeBufferPointer { p in
            func isFree(_ x: Int) -> Bool { lt_column_is(p.baseAddress, Int32(frame.width * 4), Int32(x), Int32(line.minY), Int32(line.maxY), block.background.bytes, 40) != 0 }
            let end = Int(min(line.maxX, line.minX + size * 1.8))
            guard let start = (Int(line.minX)..<end).first(where: { !isFree($0) }), let foot = (start..<end).first(where: isFree), let next = (foot..<end).first(where: { !isFree($0) }),
                  CGFloat(foot - start) > size * 0.3, CGFloat(foot - start) < size * 0.85, CGFloat(next - foot) > size * 0.15 else { return nil }
            return (CGFloat(start), CGFloat(next))
        }
    }

    /// The distance between its lines, from the rows full of letters: the boxes they were read in can be too high.
    private static func pitch(_ block: ScreenTextBlock, _ frame: CapturedFrame) -> CGFloat {
        let lines = block.lines, count = CGFloat(lines.count - 1), boxes = (lines.last!.midY - lines[0].midY) / count
        func middle(_ line: CGRect) -> CGFloat? {
            let rows = max(0, Int(line.minY))..<min(frame.height, Int(line.maxY)), columns = max(0, Int(line.minX))..<min(frame.width, Int(line.maxX))
            guard rows.count > 8, columns.count > 8 else { return nil }
            let ink = rows.map { y in columns.reduce(0) { n, x in
                let i = (y * frame.width + x) * 4
                return n + (PixelColor((frame.bgra[i], frame.bgra[i + 1], frame.bgra[i + 2])).distance(to: block.background) > 90 ? 1 : 0)
            } }
            let most = ink.max()!, full = ink[rows.count / 4..<rows.count * 3 / 4].firstIndex { $0 * 2 > most }
            guard most > 0, var top = full else { return nil }
            var foot = top
            while top > 0, ink[top - 1] * 5 > most { top -= 1 }
            while foot < ink.count - 1, ink[foot + 1] * 5 > most { foot += 1 }
            return CGFloat(rows.lowerBound) + CGFloat(top + foot) / 2
        }
        guard let first = middle(lines[0]), let last = middle(lines.last!) else { return boxes }
        let rows = (last - first) / count
        return abs(rows - boxes) < block.lineHeight * 0.35 ? rows : boxes
    }

    /// Whether what stands in `area`, beside a line, can be more of its letters.
    private static func isOnlyLetters(_ area: CGRect, _ line: CGRect, _ block: ScreenTextBlock, _ frame: CapturedFrame, isInside: Bool = false) -> Bool {
        let own = block.background.bytes.map(Double.init)
        let ways = block.pieces.flatMap { piece -> [PixelColor] in
            guard case .words(_, let style, let spans) = piece.content else { return [] }
            return [style.color] + spans.map(\.style.color)
        }.map { zip($0.bytes, own).map { Double($0) - $1 } }
        let slack = isInside ? 0 : max(2, (line.height * 0.14).rounded()), x0 = max(0, Int(area.minX) + 1), x1 = min(frame.width, Int(area.maxX))
        guard x0 < x1 else { return true }
        var ink = 0, other = 0
        for y in max(0, Int(line.minY - slack))...min(frame.height - 1, Int(line.maxY + slack)) {
            let isBeyond = !isInside && CGFloat(y) <= line.minY - slack || !isInside && CGFloat(y) >= line.maxY + slack - 1
            for x in x0..<x1 {
                let i = (y * frame.width + x) * 4, c = (0..<3).map { Double(frame.bgra[i + $0]) - own[$0] }
                guard abs(c[0]) + abs(c[1]) + abs(c[2]) > 60 else { continue }
                if isBeyond { return false }
                ink += 1
                if !ways.contains(where: { way in
                    let length = way.reduce(0) { $0 + $1 * $1 }, t = length > 0 ? zip(c, way).reduce(0) { $0 + $1.0 * $1.1 } / length : 0
                    return t > 0 && t < 1.3 && zip(c, way).reduce(0) { $0 + abs($1.0 - t * $1.1) } < 60
                }) { other += 1 }
            }
        }
        return other * 100 <= ink * 12
    }

    /// The places where something is taken out and right beside it the same goes on.
    private static func torn(_ mask: [UInt8], _ area: CGRect, _ block: ScreenTextBlock, _ highlights: [CGRect], _ frame: CapturedFrame) -> [(at: Int, beside: Int?, color: PixelColor)] {
        let w = Int(area.width), h = Int(area.height), x = Int(area.minX), y = Int(area.minY), own = block.background
        // In front of a tag's words its icon stays, on the same colour.
        let starts = highlights.map { Int($0.minX) }
        return frame.bgra.withUnsafeBufferPointer { p in mask.withUnsafeBufferPointer { mask in
            func color(_ x: Int, _ y: Int) -> PixelColor { let i = (y * frame.width + x) * 4; return PixelColor((p[i], p[i + 1], p[i + 2])) }
            var found: [(at: Int, beside: Int?, color: PixelColor)] = []
            for row in 0..<h { for col in 0..<w where mask[row * w + col] != 0 {
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let c = col + dx, r = row + dy
                    if c >= 0, c < w, r >= 0, r < h, mask[r * w + c] != 0 { continue }
                    guard x + c >= 0, x + c < frame.width, y + r >= 0, y + r < frame.height, !(dx < 0 && starts.contains { abs($0 - x - col) < 3 }) else { continue }
                    let one = color(x + col, y + row), two = color(x + c, y + r)
                    if one.distance(to: own) > 90, two.distance(to: own) > 90, one.distance(to: two) < 60 {
                        found.append((row * w + col, c >= 0 && c < w && r >= 0 && r < h ? r * w + c : nil, two))
                    }
                }
            } }
            return found
        } }
    }

    init?(block: ScreenTextBlock, frame shown: CapturedFrame, matchColors: Bool) {
        // Measured on one colour where there are really several behind it.
        let grounds = shown.evened?.grounds.filter { $0.rect.intersects(block.rect) } ?? []
        let frame = grounds.isEmpty ? shown : shown.evened!
        var block = Self.withFirstStroke(Self.withEmoji(Self.withoutCard(Self.withoutBubble(block, frame), frame), frame), frame)
        // A button with a gradient is no marked word: only its letters are replaced, or it is stretched.
        if !grounds.isEmpty, block.lines.count == 1, block.pieces.count == 1, case .words(let text, var style, let spans) = block.pieces[0].content, style.highlight != nil {
            style.highlight = nil
            block.background = style.background
            block.pieces[0].content = .words(text, style: style, spans: spans)
        }
        var screen = CGRect(x: 0, y: 0, width: frame.width, height: frame.height).intersection(block.limits).integral
        if block.lines.count > 1, let end = Surroundings(block.lines.last!, block.background, frame).bottom, end >= block.lines.last!.maxY - 2 { screen.size.height = min(screen.height, end - screen.minY) }
        // A highlight reaches further than its letters.
        let highlights = block.pieces.flatMap { piece -> [CGRect] in
            guard case .words(_, let own, let spans) = piece.content else { return [] }
            return ([own] + spans.map(\.style)).compactMap(\.highlight?.rect)
        }
        let tall = block.lines.count == 1 && highlights.isEmpty ? Self.tall(block, frame) : []
        // Half a letter at the edge of a cropped picture goes along with the rest.
        var halves: [CGRect] = []
        if highlights.isEmpty { for line in block.lines {
            let reach = line.height * 2.2
            /// Letters there, a few columns in from the edge. A border or the line around a button is no letter.
            func isCut(_ x: CGFloat, _ inwards: CGFloat) -> Bool {
                let columns = [1, 3].map { CGRect(x: x + inwards * $0, y: line.minY, width: 1, height: line.height) }
                return columns.contains { Surroundings.touches($0, block.background, frame, share: 2) } && !columns.contains { Surroundings.touches($0, block.background, frame, share: 80) }
            }
            /// Nothing but letters there: in their colours, and in their rows. A picture, a face or the outline of a speech bubble isn't.
            func add(_ area: CGRect) {
                guard Self.isOnlyLetters(area, line, block, frame) else { return }
                halves.append(area)
            }
            if screen.maxX < CGFloat(frame.width), screen.maxX > line.maxX, screen.maxX - line.maxX < reach, isCut(screen.maxX, -1) { add(CGRect(x: line.maxX - 1, y: line.minY - 1, width: screen.maxX - line.maxX + 1, height: line.height + 2)) }
            if screen.minX > 0, line.minX > screen.minX, line.minX - screen.minX < reach, isCut(screen.minX, 1) { add(CGRect(x: screen.minX, y: line.minY - 1, width: line.minX - screen.minX + 1, height: line.height + 2)) }
        } }
        let r = highlights.reduce((tall + halves).reduce(block.rect) { $0.union($1) }.insetBy(dx: -4, dy: -3)) { $0.union($1.insetBy(dx: -2, dy: -2)) }.integral.intersection(screen)
        guard r.width > 8, r.height > 8, let style = block.pieces.lazy.compactMap({ piece -> TextStyle? in
            if case .words(_, let style, _) = piece.content { return style }
            return nil
        }).first else { return nil }
        var x = Int(r.minX), y = Int(r.minY), w = Int(r.width), h = Int(r.height)
        let ruled = block.pieces.flatMap { piece -> [Rule?] in
            guard case .words(_, let own, let spans) = piece.content else { return [] }
            return ([own] + spans.map(\.style)).map { Self.rule($0, block, frame) }
        }
        if let lowest = ruled.compactMap({ $0.map { $0.top + $0.thickness } }).max() {
            // Its own line goes along with the words, so it has to be inside.
            h = max(h, min(Int(screen.maxY), Int(block.lines.last!.minY) + lowest + 2) - y)
        }
        let lineH = Int(block.lineHeight), fw = Int32(frame.width), fh = Int32(frame.height), count = block.lines.count
        let blockLeft = block.lines.map(\.minX).min()!

        // Marks above and below Devanagari letters need empty rows, and a longer translation may
        // need another line. Take at most half of the gap, so two neighbours never meet.
        var above: Int32 = 0, below: Int32 = 0
        lt_free_rows(frame.luma, fw, fh, Int32(x), Int32(y), Int32(w), Int32(h), Int32(lineH * 2), &above, &below)
        above = min(above, Int32(lineH * 2 / 3), Int32(CGFloat(y) - screen.minY) * 2)
        below = min(below, Int32(screen.maxY) - Int32(y + h))
        y -= Int(above) / 2; h += Int(above) / 2 + max(0, Int(below) / 2)

        // Which edge stays fixed: left for most text, centre in buttons, right for
        // values at the end of a row. Spare room beside it may hold a longer word.
        var left: Int32 = 0, right: Int32 = 0
        let limit = Int32(max(w, lineH * 12))
        let rows = (Int32(r.midY - r.height / 6), Int32(r.midY + r.height / 6))
        /// The side of a button or card, and not the next word. The edge of the screen counts for a page.
        func isEdge(_ at: Int32, _ inside: Int, _ isPage: Bool) -> Bool {
            guard at > 0, at < fw - 1 else { return isPage }
            let own = Int(rows.0) * frame.width
            if lt_is_border(frame.luma, fw, at, rows.0, rows.1, Int32(frame.luma[own + min(frame.width - 1, max(0, inside))])) != 0 { return true }
            // Or simply another colour from there on, over the whole height.
            let step = Int(at) < inside ? -1 : 1
            return (0..<4).allSatisfy { k in
                let x = Int(at) + k * step
                guard x >= 0, x < frame.width else { return true }
                let first = Int(frame.luma[Int(r.minY) * frame.width + x])
                return Swift.stride(from: Int(r.minY), to: Int(r.maxY), by: 2).allSatisfy { abs(Int(frame.luma[$0 * frame.width + x]) - first) <= 12 }
            }
        }
        // Headings in the middle of a wide page have a lot of room on both sides.
        let isMiddle = count == 1 && highlights.isEmpty && { () -> Bool in
            var l: Int32 = 0, r2: Int32 = 0
            lt_free_space(frame.luma, fw, fh, Int32(x), Int32(block.rect.minY + block.lineHeight * 0.1), Int32(w), Int32(block.lineHeight * 0.8), fw, &l, &r2)
            return l > Int32(lineH * 2) && r2 > Int32(lineH * 2) && abs(l - r2) <= Int32(max(4, lineH / 3)) && isEdge(Int32(x) - 1 - l, x - 1, true) == isEdge(Int32(x + w) + r2, x + w, true)
        }()
        // The text's own rows, without the margin: something close above or below isn't beside it.
        let core = block.rect.insetBy(dx: 0, dy: count == 1 ? block.lineHeight * 0.1 : 0).integral.intersection(screen)
        lt_free_space(frame.luma, fw, fh, Int32(x), Int32(core.minY), Int32(w), Int32(core.height), limit, &left, &right)
        // Where a picture ends, so does the room for its text.
        func room(_ from: Int, _ step: Int, _ most: Int32) -> Int32 {
            let rows = [0.2, 0.5, 0.8].map { Int(core.minY + core.height * $0) }
            for d in 0..<Int(most) {
                let at = from + d * step
                guard at >= 0, at < frame.width else { return Int32(d) }
                if rows.allSatisfy({ y in let i = (min(frame.height - 1, y) * frame.width + at) * 4; return PixelColor((frame.bgra[i], frame.bgra[i + 1], frame.bgra[i + 2])).distance(to: block.background) > 60 }) { return Int32(d) }
            }
            return most
        }
        left = room(x - 1, -1, left); right = room(x + w, 1, right)
        left = max(0, min(left, Int32(x) - Int32(screen.minX))); right = max(0, min(right, Int32(screen.maxX) - Int32(x + w)))
        // A button or tag is only as wide as it is, so most of its inside may be used.
        var isInside = false
        if count == 1, highlights.isEmpty {
            var l: Int32 = 0, r2: Int32 = 0
            lt_free_space(frame.luma, fw, fh, Int32(x), Int32(r.midY - r.height / 6), Int32(w), Int32(r.height / 3), limit, &l, &r2)
            if l > 0, r2 > 0, l < Int32(lineH * 4), r2 < Int32(lineH * 4), abs(l - r2) <= Int32(max(4, lineH / 4)), isEdge(Int32(x) - 1 - l, x - 1, false), isEdge(Int32(x + w) + r2, x + w, false) {
                isInside = true; left = l; right = r2
            }
        }
        isBoxed = isInside
        if highlights.isEmpty, block.limits.minX > 0, block.limits.maxX < CGFloat(frame.width) {
            let first = Surroundings(block.lines[0], block.background, frame), last = Surroundings(block.lines[count - 1], block.background, frame), near = block.lineHeight
            isInBubble = first.left.map { block.rect.minX - $0 < near } ?? false && first.right != nil && (first.top.map { block.rect.minY - $0 < near } ?? false || last.bottom.map { $0 - block.rect.maxY < near } ?? false)
        }
        if count > 1 {
            pitch = Self.pitch(block, frame)
            let first = Surroundings(block.lines[0], block.background, frame), last = Surroundings(block.lines[count - 1], block.background, frame), near = block.lineHeight
            if first.left != nil, first.right != nil, let top = first.top, let bottom = last.bottom, block.lines[0].minY - top < near, bottom - block.lines[count - 1].maxY < near {
                isBubble = true
                // Nothing else stands in it, so all of its height may be used.
                let from = max(0, min(y, Int(top) + 1)), to = min(frame.height, max(y + h, Int(bottom) - 1))
                y = from; h = to - from
                inside = (top - CGFloat(y), bottom - CGFloat(y))
            }
        }
        // The end of the card it stands on is no other text.
        let cardEnd = block.limits.maxX < CGFloat(frame.width) ? Surroundings(block.lines[0], block.background, frame).right : nil
        isBeside = block.limits.maxX < CGFloat(frame.width) && !(cardEnd.map { abs($0 - block.limits.maxX) <= 2 } ?? false)
        // Up to a border or the edge of the screen all of the space is free. Up to other text it's
        // shared, because that may need to grow too.
        let ref = Int32(frame.luma[Int(core.minY) * frame.width + min(frame.width - 1, x + w)])
        // The end of the panel it stands on is as good as a border.
        let isAtEnd = !isBeside && cardEnd.map { CGFloat(x + w) + CGFloat(right) >= $0 - 3 } ?? false
        let isOpen = !isInside && (isAtEnd || right >= limit || lt_is_border(frame.luma, fw, Int32(x + w) + right, Int32(core.minY), Int32(core.maxY), ref) != 0)
        if count > 1 {
            let rest = block.lines.dropFirst()
            let isCentred = rest.contains { abs($0.minX - rest.first!.minX) > block.lineHeight * 0.6 } || abs(block.lines[0].minX - rest.first!.minX) > block.lineHeight * 0.6 && abs(block.lines[0].midX - rest.first!.midX) < block.lineHeight * 0.4
            // Lines that nearly all start at one place are a paragraph, whatever its first and last ones do.
            let starts = block.lines.map(\.minX).sorted(), usualStart = starts[starts.count / 3]
            let ends = block.lines.dropLast().map(\.maxX), spread = starts.last! - starts[0]
            let isEven = count == 3 ? spread < block.lineHeight * 1.2 && spread < (ends.max()! - ends.min()!) * 0.6 : count > 3 && starts.filter { abs($0 - usualStart) <= block.lineHeight * 0.6 }.count * 3 >= count * 2
            anchor = isCentred && !isEven ? .centre : .left
        } else if !highlights.isEmpty && !isInside {
            // A tag stays where it starts, unless it stands at the end of its row.
            anchor = block.pieces.count == 1 && !isBeside && Int(right) < lineH * 3 / 2 && Int(left) > lineH * 4 ? .right : .left
        } else if count == 1, let last = block.pieces.last, last.words == nil, !last.isTail, block.pieces[0].words != nil {
            // An emoji ends a sentence. That starts where it did, and what comes right after it belongs to it.
            anchor = .left
        } else if isInside || isMiddle || !isBeside && left > 2 && left < limit && right < limit && abs(left - right) <= Int32(max(4, lineH / 4)) && isEdge(Int32(x) - 1 - left, x - 1, true) == isEdge(Int32(x + w) + right, x + w, true) {
            anchor = .centre
        } else if Int(right) < lineH && Int(left) > lineH * 3 && w < lineH * 9 {
            anchor = .right
        } else {
            anchor = .left
        }
        if block.pieces.last?.isTail == true, !isInside { anchor = .left }
        box = count == 1 && matchColors && highlights.isEmpty && !block.pieces.contains(where: { $0.words == nil }) ? StretchBox(block.rect, block.background, shown) : nil
        let share: Int = isInside ? 74 : 45
        let growLeft = anchor == .left ? count == 1 && highlights.isEmpty && Self.brackets.contains(block.text.first ?? " ") ? max(0, min(Int(left) - lineH / 4, lineH * 45 / 100)) : 0 : Int(left) * (anchor == .right && isBeside ? 80 : share) / 100
        let growRight = anchor == .right ? 0 : isOpen && anchor == .left ? max(0, Int(right) - lineH / 2) : anchor == .left ? count == 1 && block.pieces.last?.words == nil && block.pieces.last?.isTail == false && !isInside && Int(right) < lineH && !isEdge(Int32(x + w) + right, x + w, true) ? Int(right)
            : max(Int(right) * 54 / 100, Int(right) - lineH * (w > lineH * 12 ? 1 : 6)) : Int(right) * share / 100
        x -= growLeft; w += growLeft + (highlights.isEmpty ? growRight : isOpen ? growRight : max(0, min(Int(right) - lineH * 6 / 10, Int(right) * 9 / 10))) // tags keep their distance
        // An emoji at the end keeps its distance to the round end of a bubble.
        if count == 1, block.pieces.count > 1, block.pieces.last?.words == nil, let end = Surroundings(block.lines[0], block.background, frame).right, end - block.lines[0].maxX < block.lineHeight * 2 {
            w = max(Int(block.lines[0].maxX) - x, min(w, Int(end) - lineH * 4 / 10 - x))
        }
        var strip: [UInt8] = []
        if let box {
            x = Int(box.rect.minX) - box.rim - box.usableLeft; w = Int(box.rect.maxX) + box.rim + box.freeRight - x
            y = box.rows.lowerBound; h = box.rows.count
            for row in box.rows {
                let from = (row * frame.width + Int(box.rect.minX) - box.rim) * 4
                strip += shown.bgra[from..<from + (Int(box.rect.width) + box.rim * 2) * 4]
            }
        }
        boxPixels = strip
        // The space in front of an opening bracket belongs to it, and goes with it.
        let isBracket = Self.brackets.contains(block.text.first ?? " ") && highlights.isEmpty && !(block.pieces.first?.words == nil)
        let lead = anchor != .left ? 0 : count > 1 ? max(0, block.lines[0].minX - blockLeft) : isBracket ? CGFloat(growLeft) : 0
        indent = count > 1 && !(isBracket && lead < block.lineHeight * 0.8) ? lead : 0

        self.block = block; self.text = block.text
        self.x = x; self.y = y; originalY = CGFloat(y); originalX = CGFloat(x); width = w; height = h
        colorSpace = frame.colorSpace
        useDarkLabel = !matchColors
        color = style.color
        background = block.background.luma
        foreground = style.color.luma

        var luma = [UInt8](repeating: 0, count: w * h)
        for row in 0..<h {
            let from = (y + row) * frame.width + x
            luma.replaceSubrange(row * w..<(row + 1) * w, with: shown.luma[from..<from + w])
        }
        source = luma
        rowHashes = frame.rowHashes(x: x, y: y, width: w, height: h)
        key = Self.key(luma, w, h, background, foreground, x, y, shown)

        // Take out the letters, emoji and highlights, and nothing else.
        var mask = [UInt8](repeating: 0, count: w * h), plain = [UInt8](repeating: 0, count: w * h * 4)
        let stride = Int32(frame.width * 4), px = Int32(x), py = Int32(y), pw = Int32(w), ph = Int32(h)
        frame.bgra.withUnsafeBufferPointer { p in
            func mark(_ r: CGRect, _ bg: [UInt8]?) {
                let r = r.offsetBy(dx: -CGFloat(x), dy: -CGFloat(y)).integral
                lt_mark(p.baseAddress, stride, px, py, pw, ph, Int32(r.minX), Int32(r.minY), Int32(r.maxX), Int32(r.maxY), bg, &mask)
            }
            for line in block.lines {
                // Letters can reach out of their line a little, but a tag right above it isn't one of them.
                let reach = max(1, (line.height * 0.1).rounded())
                func isFree(_ y: CGFloat) -> Bool {
                    y < 0 || y >= CGFloat(frame.height) || lt_row_share(p.baseAddress, stride, Int32(y), Int32(line.minX), Int32(line.maxX), block.background.bytes, 24) == 100
                }
                // Its box can be a little lower than its letters: go on to the empty row that ends them.
                let steps = Array(Swift.stride(from: reach, through: max(reach, (line.height * 0.3).rounded()), by: 1))
                let above = steps.first { isFree(line.minY - $0 - 1) } ?? -1, below = steps.first { isFree(line.maxY + $0) } ?? -1
                mark(CGRect(x: line.minX - 2, y: line.minY - above, width: line.width + 4, height: line.height + above + below), matchColors ? block.background.bytes : nil)
            }
            for piece in block.pieces {
                if case .picture(let rect) = piece.content { mark(rect, nil) }
            }
            for rule in ruled.compactMap({ $0 }) { for line in block.lines {
                let reach = line.height * 0.3
                mark(CGRect(x: line.minX - reach, y: line.minY + CGFloat(rule.top) - 1, width: line.width + reach * 2, height: CGFloat(rule.thickness) + 2), block.background.bytes)
            } }
            for h in highlights { mark(h, nil) }
            for half in halves { mark(half, block.background.bytes) }
            for t in tall { mark(t, matchColors ? block.background.bytes : nil) }
            // The border of a table cell or a card isn't a letter: it goes on past the text at both ends.
            if highlights.isEmpty, matchColors {
                let ground = block.background.bytes
                for line in block.lines {
                    let side = max(4, (line.height * 0.45).rounded()), over = (line.height * 0.4).rounded()
                    let left = max(0, line.minX - side), right = min(CGFloat(frame.width), line.maxX + side)
                    let top = max(0, line.minY - over), bottom = min(CGFloat(frame.height), line.maxY + over)
                    guard left < line.minX, right > line.maxX, bottom - top > 8 else { continue }
                    // It is thin. Something as high as letters is what they stand on, measured in the wrong colour: they are always taken out.
                    let thin = max(2, Int(line.height * 0.12))
                    func strokes(_ all: [Int]) -> [Int] {
                        var kept: [Int] = [], run: [Int] = []
                        for i in all + [Int.max] {
                            if let last = run.last, i != last + 1 { if run.count <= thin { kept += run }; run = [] }
                            run.append(i)
                        }
                        return kept
                    }
                    let rows = (Int(top)..<Int(bottom)).filter { lt_row_share(p.baseAddress, stride, Int32($0), Int32(left), Int32(right), ground, 24) <= 2 }
                    for row in strokes(rows) where row >= y && row < y + h {
                        for col in max(0, Int(left) - x)..<min(w, max(0, Int(right) - x)) { mask[(row - y) * w + col] = 0 }
                    }
                    for side in [max(0, Int(left))..<max(0, min(frame.width, Int(line.minX + side))), max(0, Int(line.maxX - side))..<max(0, Int(right))] where !side.isEmpty {
                        let columns = side.filter { col in (Int(top)..<Int(bottom)).allSatisfy { lt_row_share(p.baseAddress, stride, Int32($0), Int32(col), Int32(col + 1), ground, 24) == 0 } }
                        for col in strokes(columns) where col >= x && col < x + w {
                            for row in max(0, Int(top) - y)..<min(h, max(0, Int(bottom) - y)) { mask[row * w + col - x] = 0 }
                        }
                    }
                }
            }
            lt_fill(p.baseAddress, stride, px, py, pw, ph, mask, block.background.bytes, &plain)
        }
        if !matchColors {
            // Settings ▸ "Match the original's colours" off: a dark label with white text.
            for i in 0..<w * h where mask[i] != 0 { plain[i * 4] = 28; plain[i * 4 + 1] = 28; plain[i * 4 + 2] = 28 }
        }
        for g in grounds {
            for row in max(0, g.y - y)..<max(0, g.y - y, min(h, g.y + g.height - y)) {
                for col in max(0, g.x - x)..<max(0, g.x - x, min(w, g.x + g.width - x)) where mask[row * w + col] != 0 && matchColors {
                    let i = ((y + row - g.y) * g.width + x + col - g.x) * 4
                    for k in 0..<3 { plain[(row * w + col) * 4 + k] = g.pixels[i + k] }
                }
            }
        }
        erased = plain
        torn = Self.torn(mask, CGRect(x: x, y: y, width: w, height: h), block, highlights, shown)
        // Round corners, or a round picture: what is outside of them stays free.
        var ends: [(Int, Int)] = [], isRound = false
        if highlights.isEmpty, box == nil, screen.minX > 0 || screen.maxX < CGFloat(frame.width) {
            func color(_ x: Int, _ y: Int) -> PixelColor { let i = (y * frame.width + x) * 4; return PixelColor((shown.bgra[i], shown.bgra[i + 1], shown.bgra[i + 2])) }
            let row = min(frame.height - 1, Int(block.rect.midY)), left = Int(screen.minX) - 4, right = Int(screen.maxX) + 3
            let page = [left, right].map { $0 >= 0 && $0 < frame.width ? color($0, row) : nil }
            for line in y..<y + h {
                var a = 0, b = 0
                if let c = page[0], c.distance(to: block.background) > 24, x <= Int(screen.minX) + 1 { while a < w / 2, color(x + a, line).distance(to: c) <= 16 { a += 1 } }
                if let c = page[1], c.distance(to: block.background) > 24, x + w >= Int(screen.maxX) - 1 { while b < w / 2, color(x + w - 1 - b, line).distance(to: c) <= 16 { b += 1 } }
                ends.append((a, b))
            }
            // A letter that is cut off there can have the colour of the page. A round corner goes on for more rows.
            let far = max(4, lineH / 4), found = ends
            func steady(_ i: Int, _ side: KeyPath<(Int, Int), Int>) -> Int {
                let up = found[max(0, i - far)...i].map { $0[keyPath: side] }.min()!, down = found[i...min(found.count - 1, i + far)].map { $0[keyPath: side] }.min()!
                return max(up, down)
            }
            for i in ends.indices { ends[i] = (steady(i, \.0), steady(i, \.1)) }
            isRound = ends.contains { $0.0 + $0.1 > 0 }
        }
        outside = isRound ? ends : []
        var rest = [Bool](repeating: false, count: w * h), restCount = 0
        let own = block.background, from = (y * frame.width + x) * 4, across = frame.width * 4
        frame.bgra.withUnsafeBufferPointer { p in mask.withUnsafeBufferPointer { mask in rest.withUnsafeMutableBufferPointer { rest in
            for row in 0..<h { for col in 0..<w where mask[row * w + col] == 0 {
                let i = from + row * across + col * 4
                if PixelColor((p[i], p[i + 1], p[i + 2])).distance(to: own) > 110 { rest[row * w + col] = true; restCount += 1 }
            } }
        } } }
        // On a photo or drawing there is something everywhere.
        kept = restCount * 5 < w * h ? rest : []
        ground = block.background
        var places: [(x: Int, y: Int)] = []
        for row in Swift.stride(from: 1, to: h - 1, by: max(1, h / 6)) {
            for col in Swift.stride(from: 1, to: w - 1, by: max(1, w / 12)) where mask[row * w + col] == 0 {
                let i = ((y + row) * frame.width + x + col) * 4
                if PixelColor((frame.bgra[i], frame.bgra[i + 1], frame.bgra[i + 2])).distance(to: block.background) <= 2 { places.append((col, row)) }
            }
        }
        bare = box != nil || !grounds.isEmpty ? [] : places.count <= 12 ? places : (0..<12).map { places[$0 * places.count / 12] }
        pictures = block.pieces.map { piece in
            guard case .picture(let rect) = piece.content else { return nil }
            return (piece.isTail ? shown : frame).cgImage(rect.integral)
        }

        let main = ruled.compactMap { $0 }.first { $0.sample == block.sample.rect }
        sign = highlights.isEmpty ? Self.sign(block, frame) : nil
        var sample = block.sample
        if let sign, sample.rect.minX < sign.next, sample.rect.maxX > sign.next + 8, sample.text.count > 1 {
            sample = (String(sample.text.dropFirst().drop { $0 == " " }), CGRect(x: sign.next - 1, y: sample.rect.minY, width: sample.rect.maxX - sign.next + 1, height: sample.rect.height))
        }
        // An emoji right behind it can have been read as one more letter, which would make the others look small.
        if count == 1, sample.text.count > 3, let next = block.pieces.dropFirst().first, next.words == nil, !next.isTail, sample.text.count == block.pieces[0].words?.count {
            let less = (String(sample.text.dropLast()), sample.rect)
            if Self.match(less, style.background, block.language, frame, main).score > Self.match(sample, style.background, block.language, frame, main).score + 0.03 { sample = less }
        }
        font = Self.match(sample, style.background, block.language, frame, main)
        // One or two letters can look like any size, but not larger than their line.
        if block.sample.text.count < 3 { font.size = min(font.size, max(9, block.lineHeight * 0.92)) }
        // A name with a time behind it is regular or bold. Black on white, bold measures as something between.
        if block.pieces.last?.isTail == true, count == 1, font.weight.rawValue > 0.1, font.weight.rawValue < 0.4 { font.weight = .bold }
        baseline = block.sample.rect.minY - CGFloat(y) + font.baseline
        inkLeft = sign.map { $0.start - CGFloat(x) } ?? (block.lines[0].minX - lead) - CGFloat(x) + (block.sample.rect.minX == block.lines[0].minX ? font.left : 1)
        inkRight = block.lines[0].maxX - CGFloat(x)
        let foot = block.sample.rect.minY + font.baseline - block.lines.min { abs($0.midY - block.sample.rect.midY) < abs($1.midY - block.sample.rect.midY) }!.minY
        for (index, piece) in block.pieces.enumerated() {
            guard case .words(let text, let own, let spans) = piece.content else { continue }
            // Words before and after an emoji are one sentence, set in one size.
            let isAtEmoji = [index - 1, index + 1].contains { i in
                if block.pieces.indices.contains(i), !block.pieces[i].isTail, case .picture(let rect) = block.pieces[i].content { return rect.height > block.lineHeight * 0.55 && rect.height < block.lineHeight * 1.3 }
                return false
            }
            var pieceScale: CGFloat = 1, pieceLift: CGFloat = 0
            for (number, look) in ([own] + spans.map(\.style)).enumerated() {
                // Two letters say little about weight.
                let isEnough = look.sample.text.count > 2 && look.sample.text.contains(where: \.isLetter) && look.sample.rect != block.sample.rect && text.count > 2
                let rule = ruled[spanWeights.count]
                let isOther = look.sample.rect != block.sample.rect && !look.sample.rect.isNull && look.sample.text.count > 1
                let match = isEnough || isOther ? Self.match(look.sample, look.background, block.language, frame, rule) : font
                let share = match.size / font.size
                // Where the size came out wrong, so did the weight.
                let own = isEnough && !(number == 0 && isAtEmoji && (share < 0.82 || share > 1.22 || look.sample.text.count < 5)) ? match.weight : font.weight
                // As above, a little more or less is a measuring error.
                if number == 0, isOther, !isAtEmoji, count == 1, block.text.count < 40, look.highlight == nil, style.highlight == nil, share < 0.82 || share > 1.22 {
                    pieceScale = max(0.55, min(1.8, share))
                    pieceLift = block.sample.rect.minY.rounded(.down) + font.baseline - look.sample.rect.minY.rounded(.down) - match.baseline
                    if abs(pieceLift) > font.size * 0.5 { pieceLift = 0 }
                }
                spanScales.append(pieceScale); spanLifts.append(pieceLift)
                rules.append(rule.map { RuleBox($0, below: CGFloat($0.top) - foot, matchColors ? CGColor(colorSpace: frame.colorSpace, components: [CGFloat($0.color.r) / 255, CGFloat($0.color.g) / 255, CGFloat($0.color.b) / 255, 1])! : CGColor(gray: 1, alpha: 1)) })
                // Bold in the middle of regular text is meant; a shade heavier is a measuring error.
                spanWeights.append(abs(own.rawValue - font.weight.rawValue) >= 0.3 ? own : font.weight)
            }
        }
    }

    /// Where letters stand out of their line: a number in an ad is often larger than the words beside it.
    private static func tall(_ block: ScreenTextBlock, _ frame: CapturedFrame) -> [CGRect] {
        let line = block.lines[0], step = max(3, (line.height * 0.25).rounded()), limit = line.height * 0.7
        guard line.height > 12 else { return [] }
        return frame.bgra.withUnsafeBufferPointer { p in
            func isFree(_ y: CGFloat, _ x: CGFloat, _ end: CGFloat) -> Bool {
                y < 0 || y >= CGFloat(frame.height) || lt_row_share(p.baseAddress, Int32(frame.width * 4), Int32(y), Int32(x), Int32(end), block.background.bytes, 24) == 100
            }
            // Pieces that touch belong together: all of them have to end, or it is a picture.
            var tops: [(x: CGFloat, end: CGFloat, top: CGFloat, bottom: CGFloat)] = [], x = line.minX
            while x < line.maxX - 2 {
                let end = min(x + step, line.maxX)
                var top = line.minY, bottom = line.maxY
                while line.minY - top <= limit, !isFree(top - 1, x, end) { top -= 1 }
                while bottom - line.maxY <= limit, !isFree(bottom, x, end) { bottom += 1 }
                if line.minY - top > limit || bottom - line.maxY > limit { return [] }
                tops.append((x, end, top, bottom))
                x = end
            }
            guard !tops.isEmpty else { return [] }
            // A small label just above or below the end of the line is not part of it.
            for ends in [Array(tops.indices.prefix(2)), Array(tops.indices.suffix(2))] where tops.count > 6 {
                let next = ends.contains(0) ? tops[2] : tops[tops.count - 3]
                let most = ends.map { max(line.minY - tops[$0].top, tops[$0].bottom - line.maxY) }.max()!
                if next.top == line.minY, next.bottom == line.maxY, most < line.height * 0.3 { for i in ends { tops[i].top = line.minY; tops[i].bottom = line.maxY } }
            }
            // A few large digits, that is. When all of it goes on, the line was read a little too low
            // or too high, and what stands under it is the next line.
            if tops.filter({ $0.top < line.minY - 1 || $0.bottom > line.maxY + 1 }).count * 100 > tops.count * 45 {
                func end(_ from: CGFloat, _ step: CGFloat) -> CGFloat? {
                    var y = from
                    while abs(y - from) <= line.height * 0.4 {
                        guard y > 0, y < CGFloat(frame.height) - 1 else { return y }
                        let own = lt_row_share(p.baseAddress, Int32(frame.width * 4), Int32(y), Int32(line.minX), Int32(line.maxX), block.background.bytes, 24)
                        if own == 100 || own < 8 { return y } // empty, or the border around it
                        y += step
                    }
                    return nil
                }
                guard let top = end(line.minY - 1, -1), let bottom = end(line.maxY, 1), top < line.minY - 2 || bottom > line.maxY + 1 else { return [] }
                return tops.indices.compactMap { i in
                    let near = tops[max(0, i - 1)...min(tops.count - 1, i + 1)], high = max(top + 1, near.map(\.top).min()!), low = min(bottom, near.map(\.bottom).max()!)
                    return high < line.minY - 1 || low > line.maxY + 1 ? CGRect(x: tops[i].x, y: high, width: tops[i].end - tops[i].x, height: low - high) : nil
                }
            }
            // The next line can hang into this one with a single letter. Then there is more of it beside that.
            func isLine(_ y0: CGFloat, _ y1: CGFloat, _ isTall: ((x: CGFloat, end: CGFloat, top: CGFloat, bottom: CGFloat)) -> Bool) -> Bool {
                guard y1 - y0 > line.height * 0.25, y0 >= 0, y1 < CGFloat(frame.height), let first = tops.firstIndex(where: isTall), let last = tops.lastIndex(where: isTall) else { return false }
                let low = tops[first].x - step, high = tops[last].end + step
                return [(max(0, low - line.height * 2), low), (high, min(CGFloat(frame.width), high + line.height * 2))].contains { from, to in
                    guard to - from > step else { return false }
                    return Swift.stride(from: y0 + 1, to: y1 - 1, by: 1).filter { !isFree($0, from, to) }.count * 10 > Int(y1 - y0) * 6
                }
            }
            let high = tops.map(\.top).min()!, low = tops.map(\.bottom).max()!
            if isLine(high, line.minY - 1, { $0.top < line.minY - 1 }) { for i in tops.indices { tops[i].top = line.minY } }
            if isLine(line.maxY + 1, low, { $0.bottom > line.maxY + 1 }) { for i in tops.indices { tops[i].bottom = line.maxY } }
            // The bow of a digit can hang over an empty place, so what is beside it counts too.
            return tops.indices.compactMap { i in
                let near = tops[max(0, i - 3)...min(tops.count - 1, i + 3)]
                var top = near.map(\.top).min()!, bottom = near.map(\.bottom).max()!
                // Where more goes on beside it, only the foot of a comma from the line above reached down here.
                if top < line.minY - 1, !isFree(top - 1, near.first!.x, near.last!.end) { top = line.minY }
                if bottom > line.maxY + 1, !isFree(bottom, near.first!.x, near.last!.end) { bottom = line.maxY }
                return top < line.minY - 1 || bottom > line.maxY + 1 ? CGRect(x: tops[i].x, y: top, width: tops[i].end - tops[i].x, height: bottom - top) : nil
            }
        }
    }

    /// A line under words, or through them. Its top is counted from the top of its line of text.
    private struct Rule { var top: Int, thickness: Int, color: PixelColor, sample: CGRect, isApart: Bool }
    private final class RuleBox {
        let rule: Rule, below: CGFloat, color: CGColor
        init(_ r: Rule, below b: CGFloat, _ c: CGColor) { rule = r; below = b; color = c }
    }

    private static func rule(_ style: TextStyle, _ block: ScreenTextBlock, _ frame: CapturedFrame) -> Rule? {
        let r = style.sample.rect, height = r.height, across = Int32(frame.width * 4)
        guard style.highlight == nil, style.sample.text.count > 1, r.width > height * 1.3, let line = block.lines.min(by: { abs($0.midY - r.midY) < abs($1.midY - r.midY) }) else { return nil }
        let x0 = Int(r.minX) + 2, x1 = min(frame.width, Int(r.maxX) - 2), from = max(0, Int(line.minY + line.height * 0.35)), to = min(frame.height, Int(line.maxY + height * 0.75))
        guard x1 - x0 > 8, from < to else { return nil }
        return frame.bgra.withUnsafeBufferPointer { p in
            func color(_ x: Int, _ y: Int) -> PixelColor { let i = (y * frame.width + x) * 4; return PixelColor((p[i], p[i + 1], p[i + 2])) }
            func share(_ y: Int, _ c: PixelColor) -> Int { y < 0 || y >= frame.height ? 0 : Int(lt_row_share(p.baseAddress, across, Int32(y), Int32(x0), Int32(x1), c.bytes, 60)) }
            for y in from..<to {
                // Most of nine places show its colour.
                let seen = (0..<9).map { color(x0 + (x1 - x0 - 1) * $0 / 8, y) }.filter { $0.distance(to: style.background) > 60 }
                guard seen.count >= 7, let c = seen.max(by: { a, b in seen.filter { $0.distance(to: a) < 40 }.count < seen.filter { $0.distance(to: b) < 40 }.count }), share(y, c) >= 86 else { continue }
                var end = y + 1
                while end < frame.height, end - y < 40, share(end, c) >= 86 { end += 1 }
                guard end - y <= max(4, Int(height * 0.2)) else { return nil }
                // Below it is the page again, and not the rest of a tag in the next row. Under a line through the words there are letters too.
                let page = CGFloat(end) < line.maxY - line.height * 0.2 ? 35 : 60
                guard (end + 1...end + 2).allSatisfy({ $0 >= frame.height || share($0, style.background) >= page }) else { return nil }
                // The line between two rows of a list, or under a whole tab, stays where it is.
                let isApart = CGFloat(y) > line.maxY + height * 0.12
                let reach = isApart ? max(4, Int(height * 0.12)) : max(4, Int(height * 0.3))
                let left = Int(line.minX) - reach, right = Int(line.maxX) + reach
                for row in y - 1...min(frame.height - 1, end + 1) where row > 0 {
                    if left >= 0, color(left, row).distance(to: style.background) > 24 { return nil }
                    if right < frame.width, color(right, row).distance(to: style.background) > 24 { return nil }
                }
                return Rule(top: y - Int(line.minY), thickness: end - y, color: c, sample: r, isApart: isApart)
            }
            return nil
        }
    }

    private static func match(_ sample: (text: String, rect: CGRect), _ background: PixelColor, _ language: String?, _ frame: CapturedFrame, _ rule: Rule? = nil) -> FontMatcher.Match {
        // Twenty letters are as telling as a hundred, and quicker.
        let r = sample.rect.integral.intersection(CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        guard !r.isNull, r.width >= 3, r.height >= 3 else {
            return FontMatcher.Match(family: .system, weight: .regular, size: max(8, sample.rect.isNull ? 14 : sample.rect.height * 0.75), left: 2, baseline: sample.rect.isNull ? 12 : sample.rect.height * 0.8)
        }
        let w = Int(r.width), h = Int(r.height)
        let c = frame.bgra.withUnsafeBufferPointer { lt_cell($0.baseAddress, Int32(frame.width * 4), Int32(r.minX), Int32(r.minY), Int32(w), Int32(h), background.bytes, 0) }
        var ink = frame.ink(x: Int(r.minX), y: Int(r.minY), width: w, height: h, background: PixelColor(c.bg), color: PixelColor(c.fg))
        // An underline would make the letters look bolder than they are.
        if let rule { for y in max(0, rule.top - 1)..<max(0, rule.top - 1, min(h, rule.top + rule.thickness + 1)) { for x in 0..<w { ink[y * w + x] = 0 } } }
        // The first rows of the next line can be in its box, after an empty one. They aren't its foot.
        func isEmpty(_ y: Int) -> Bool { !ink[y * w..<(y + 1) * w].contains { $0 > 60 } }
        let few = min(5, h / 6)
        if few > 0 {
            if !isEmpty(h - 1), let gap = (1...few).first(where: { isEmpty(h - 1 - $0) }) { for i in (h - gap) * w..<h * w { ink[i] = 0 } }
            if !isEmpty(0), let gap = (1...few).first(where: isEmpty) { for i in 0..<gap * w { ink[i] = 0 } }
        }
        var match = FontMatcher.match(text: sample.text, language: language, ink: ink, width: w, height: h)
        // An ideograph is as high as its letters are large: a mark that was read as one makes the line
        // wider, not higher.
        if sample.text.contains(where: { ("\u{4E00}"..."\u{9FFF}").contains($0) }) {
            func isInk(_ y: Int) -> Bool { ink[y * w..<(y + 1) * w].contains { $0 > 60 } }
            if let top = (0..<h).first(where: isInk), let foot = (0..<h).last(where: isInk) { match.size = min(match.size, max(8, CGFloat(foot - top + 1) * 1.14)) }
        }
        return match
    }

    /// Labels that belong together (a menu, a sidebar, a list) get one font and
    /// size, so measuring noise never makes one row look different from the next.
    static func harmonise(_ patches: [TextPatch], with shown: [TextPatch]) {
        struct Look: Hashable { var family: FontMatcher.Family, weight: NSFont.Weight, size: CGFloat }
        let all = shown + patches
        let chosen = patches.map { p -> Look? in
            func isBeside(_ q: TextPatch) -> Bool {
                p.block.lines.count == 1 && q.block.lines.count == 1 && abs(q.block.rect.midY - p.block.rect.midY) <= p.block.lineHeight * 0.12 && abs(q.font.weight.rawValue - p.font.weight.rawValue) < 0.45 && abs(q.font.size - p.font.size) <= p.font.size * 0.12 && q.color.distance(to: p.color) < 40
            }
            // The tabs of a menu are one row of the same letters.
            let tabs = all.filter(isBeside)
            let family = tabs.count > 3 ? tabs : all.filter { q in
                abs(q.columnLeft - p.columnLeft) <= max(3, p.block.lineHeight * 0.3)
                    && (abs(q.font.size - p.font.size) <= p.font.size * (p.hasTail && q.hasTail ? 0.16 : 0.1) || p.isUnsure && q.font.size > p.font.size * 0.85 && q.font.size < p.font.size * 1.6 || q.block.em > 0 && p.isOneSize && q.isOneSize && abs(q.block.em - p.block.em) <= p.block.em * 0.05)
                    && (q.font.family != p.font.family && min(q.font.weight.rawValue, p.font.weight.rawValue) < 0 && max(q.font.weight.rawValue, p.font.weight.rawValue) < 0.2 || abs(q.font.weight.rawValue - p.font.weight.rawValue) < (p.block.text.contains("[") || p.block.text.contains("［") ? 0.5 : 0.25))
                    && q.color.distance(to: p.color) < 72
            }
            // Longer texts are measured more exactly, so they count for more.
            var votes: [Look: Int] = [:]
            for q in family { votes[Look(family: q.font.family, weight: q.font.weight, size: q.font.size), default: 0] += q.isUnsure ? 1 : min(20, q.block.sample.text.count) }
            return votes.max { ($0.value, $0.key.size) < ($1.value, $1.key.size) }?.key
        }
        // Cells of a table that start at one place are a list, however well a word fits into its cell.
        for p in patches where p.isCell {
            let others = all.filter { q in q !== p && (q.isCell || q.isRow) && abs(q.block.rect.minX - p.block.rect.minX) <= max(1.5, p.block.lineHeight * 0.12) && abs(q.block.lineHeight - p.block.lineHeight) <= p.block.lineHeight * 0.25 && abs(q.originalY - p.originalY) < p.block.lineHeight * 12 }
            guard others.count > 1, others.contains(where: { abs($0.block.rect.width - p.block.rect.width) > p.block.lineHeight }) else { continue }
            p.anchor = .left; p.isBoxed = false
        }
        // A line that starts where the others do goes on starting there, whatever stands right behind it.
        for p in patches where p.anchor == .right && p.block.lines.count == 1 && p.block.pieces.first?.highlight == nil {
            p.startsColumn = all.filter { q in q !== p && q.anchor == .left && abs(q.block.lines[0].minX - p.block.lines[0].minX) <= max(3, p.block.lineHeight * 0.12) && abs(q.originalY - p.originalY) < p.block.lineHeight * 8 }.count > 1
        }
        // Lines that started at one place still do. Every first letter has its own margin, which says where that was.
        func start(_ q: TextPatch) -> CGFloat? {
            guard q.anchor == .left || q.startsColumn, !q.isBoxed, let words = q.block.pieces.first?.words, q.block.pieces[0].highlight == nil, let first = words.first, !brackets.contains(first) else { return nil }
            let letter: Character = first == "＃" ? "#" : first
            // The first line of a paragraph can be further in.
            guard q.indent < q.font.size * 0.3 else { return nil }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(letter), attributes: [.font: FontMatcher.font(for: q.font, text: String(letter), size: q.font.size)]))
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            return ink.isNull || ink.minX > q.font.size * 0.4 ? nil : q.originalX + q.inkLeft + q.indent - ink.minX
        }
        let starts = all.map { ($0, $0.columnStart ?? start($0)) }
        for p in patches where p.columnStart == nil {
            guard let own = start(p) else { continue }
            let column = starts.compactMap { q, at in at.map { (q, $0) } }.filter { abs($0.1 - own) <= max(2, min(p.font.size, $0.0.font.size) * 0.14) }
            guard column.count > 1 else { continue }
            p.columnStart = column.lazy.compactMap(\.0.columnStart).first ?? column.map(\.1).sorted()[column.count / 2].rounded()
        }
        // The rows of a list keep one size. How long they get isn't known yet, but English takes about
        // a third more than Japanese, so that much is made room for; the few longest get narrow letters.
        for p in patches where p.isRow {
            let rows = all.filter { q in q.isRow && abs(q.columnLeft - p.columnLeft) <= max(3, p.block.lineHeight * 0.3) && abs(q.font.size - p.font.size) <= p.font.size * 0.12 }
            guard rows.count > 2 else { continue }
            if let known = rows.lazy.compactMap(\.listScale).first { p.listScale = known; continue }
            let fits = rows.map { q in (CGFloat(q.width) - 2 - q.inkLeft) / max(1, (q.inkRight - q.inkLeft) * 1.35) }.sorted()
            // One long row alone doesn't make the others small, nor do rows between paragraphs of the same letters.
            let scale = fits[max(1, fits.count / 4)]
            let isText = all.contains { q in q.block.lines.count > 1 && q.anchor == .left && abs(q.columnLeft - p.columnLeft) <= max(3, p.block.lineHeight * 0.3) && abs(q.font.size - p.font.size) <= p.font.size * 0.12 && q.color.distance(to: p.color) < 72 }
            let own: CGFloat = scale >= 0.9 || isText ? 1 : scale >= 0.8 ? 0.94 : 0.88
            for q in rows where patches.contains(where: { $0 === q }) { q.listScale = own }
        }
        // The same for the headlines of a column: all of them get narrow letters, or none.
        for p in patches where p.isHeadline {
            let column = all.filter { q in q.isHeadline && abs(q.columnLeft - p.columnLeft) <= max(3, p.block.lineHeight * 0.3) && abs(q.font.size - p.font.size) <= p.font.size * 0.12 && q.color.distance(to: p.color) < 72 }
            // A short paragraph between long ones is no headline.
            guard column.count > 2, !all.contains(where: { q in q.block.lines.count > 4 && abs(q.columnLeft - p.columnLeft) <= max(3, p.block.lineHeight * 0.3) && q.block.rect.width > q.block.lineHeight * 24 && abs(q.font.size - p.font.size) <= p.font.size * 0.12 }) else { continue }
            let known = column.lazy.compactMap(\.isColumnNarrow).first
            p.isColumnNarrow = known ?? (column.filter(\.needsNarrow).count * 3 >= column.count)
        }
        // One paragraph that was read in parts looks like one.
        func follows(_ a: TextPatch, _ b: TextPatch) -> Bool {
            let gap = b.block.rect.minY - a.block.rect.maxY, h = max(a.block.lineHeight, b.block.lineHeight)
            return gap > -h * 0.4 && gap < h * 0.7 && abs(a.columnLeft - b.columnLeft) <= h * 0.7 && abs(a.font.size - b.font.size) <= a.font.size * 0.15 && a.color.distance(to: b.color) < 72 && a.block.rect.width > h * 11 && b.block.lines.count + a.block.lines.count > 2
        }
        var wholes: [[TextPatch]] = []
        let texts = all.filter { $0.anchor == .left && !$0.isBoxed && $0.block.pieces.first?.highlight == nil }.sorted { $0.block.rect.minY < $1.block.rect.minY }
        for p in patches where p.isColumnNarrow == nil && p.anchor == .left && !p.isBoxed && p.listScale == nil {
            var group = [p], more = true
            while more {
                more = false
                for q in texts where !group.contains(where: { $0 === q }) && group.contains(where: { follows($0, q) || follows(q, $0) }) { group.append(q); more = true }
            }
            guard group.count > 1 else { continue }
            // A few parts are drawn as one, in whatever the longest of them needs.
            if group.count < 7, group.allSatisfy({ $0.isColumnNarrow == nil && $0.listScale == nil && $0.box == nil }) { wholes.append(group); continue }
            let isNarrow = group.lazy.compactMap(\.isColumnNarrow).first ?? group.contains { $0.block.lines.count < 3 && $0.needsNarrow }
            for q in group where q.isColumnNarrow == nil && patches.contains(where: { $0 === q }) { q.isColumnNarrow = isNarrow }
        }
        // The cells of a table are set in one typeface, and so are the points of a list. Small letters are easily taken for the other one, so the whole table tells.
        var faces: [ObjectIdentifier: FontMatcher.Family] = [:]
        // Few letters, or digits between them, don't show their typeface: those are taken for the plain one.
        func isSure(_ q: TextPatch) -> Bool {
            let text = q.block.sample.text, native = text.filter { ScreenReader.isCJK($0) }.count
            return q.font.family != .system || q.font.weight.rawValue >= 0 && native * 10 > text.count * 7 && (native > 12 || q.block.sample.rect.height > 32)
        }
        for p in patches where p.block.lines.count == 1 && faces[ObjectIdentifier(p)] == nil {
            func isAlike(_ a: TextPatch, _ b: TextPatch) -> Bool { b.block.lines.count == 1 && abs(a.font.size - b.font.size) <= a.font.size * 0.12 && a.color.distance(to: b.color) < 140 && a.block.background.distance(to: b.block.background) < 40 }
            func isInRow(_ a: TextPatch, _ b: TextPatch) -> Bool { a !== b && isAlike(a, b) && abs(a.block.rect.midY - b.block.rect.midY) <= a.block.lineHeight * 0.3 }
            func isBelow(_ a: TextPatch, _ b: TextPatch) -> Bool { a !== b && isAlike(a, b) && a.block.rect.minX < b.block.rect.maxX && b.block.rect.minX < a.block.rect.maxX && abs(a.block.rect.midY - b.block.rect.midY) < a.block.lineHeight * 3 }
            var table = [p], next = 0
            while next < table.count, table.count < 200 {
                let a = table[next]; next += 1
                for q in all where (isInRow(a, q) || isBelow(a, q)) && !table.contains(where: { $0 === q }) { table.append(q) }
            }
            let inRows = table.filter { a in table.contains { isInRow(a, $0) } }
            let isTable = inRows.count > 2 && inRows.count * 3 >= table.count * 2
            guard isTable || table.count > 2 && table.count < 12 && inRows.isEmpty else { continue }
            var votes: [FontMatcher.Family: Int] = [:]
            // What is on the screen already isn't drawn again, so the rest follows it.
            let known = table.filter { q in shown.contains { $0 === q } }
            for q in known.isEmpty ? table : known { votes[q.font.family, default: 0] += isSure(q) ? min(20, q.block.sample.text.count) : 1 }
            if known.isEmpty, !table.contains(where: isSure) {
                // Then the text around it tells.
                let h = p.block.lineHeight, top = table.map(\.block.rect.minY).min()! - h * 12, bottom = table.map(\.block.rect.maxY).max()! + h * 12
                for q in all where isSure(q) && q.block.sample.text.count > 12 && q.block.rect.maxY > top && q.block.rect.minY < bottom && abs(q.font.size - p.font.size) <= p.font.size * 0.3 && q.color.distance(to: p.color) < 160 && !table.contains(where: { $0 === q }) {
                    votes[q.font.family, default: 0] += min(20, q.block.sample.text.count)
                }
            }
            guard let most = votes.max(by: { $0.value < $1.value })?.key, isTable || table.filter({ $0.font.family == most }).count * 3 >= table.count else { continue }
            for q in table { faces[ObjectIdentifier(q)] = most }
        }
        for (p, look) in zip(patches, chosen) {
            guard var look else { continue }
            if let face = faces[ObjectIdentifier(p)] {
                // The thinnest weight was only the nearest in the wrong typeface.
                if look.family != face, look.weight.rawValue < 0 { look.weight = .regular }
                look.family = face
            }
            let old = p.font.weight
            p.font.family = look.family; p.font.size = look.size; p.font.weight = look.weight
            p.spanWeights = p.spanWeights.map { $0 == old ? look.weight : $0 }
        }
        for group in wholes {
            // What is on the screen already isn't drawn again, so the rest follows it. Otherwise the longest was measured best.
            let known = group.filter { q in shown.contains { $0 === q } }
            guard let main = (known.isEmpty ? group : known).max(by: { $0.block.sample.text.count + $0.text.count < $1.block.sample.text.count + $1.text.count }) else { continue }
            let own = group.filter { q in patches.contains { $0 === q } }
            for q in own where q !== main {
                let old = q.font.weight
                q.font.family = main.font.family; q.font.size = main.font.size; q.font.weight = main.font.weight
                q.spanWeights = q.spanWeights.map { $0 == old ? main.font.weight : $0 }
            }
            let whole = Paragraph(group.map { q in let copy = TextPatch(q.drawn ?? q, y: q.y); copy.paragraph = nil; return copy })
            // They are drawn when all are translated: only then is it known what the longest needs.
            for q in own where q.paragraph == nil {
                q.paragraph = whole
                q.waits(for: own.filter { $0 !== q }.flatMap { $0.block.pieces.compactMap(\.words) })
            }
        }
        for p in patches where p.row == nil && p.canGoOn {
            guard let q = patches.first(where: { p.goesOn($0) }) else { continue }
            let whole = Row(TextPatch(p.drawn ?? p, y: p.y), TextPatch(q.drawn ?? q, y: q.y))
            p.row = (whole, true); q.row = (whole, false)
            // Both are drawn when both are translated.
            let words = q.block.pieces.compactMap(\.words)
            q.waits(for: p.block.pieces.compactMap(\.words)); p.waits(for: words)
        }
    }

    /// Isn't drawn before these are translated as well. A copy with the block as it was is what gets drawn.
    private func waits(for words: [String]) {
        guard !words.isEmpty, let at = block.pieces.firstIndex(where: { $0.words != nil }), case .words(let text, let style, let spans) = block.pieces[at].content else { return }
        if drawn == nil { drawn = TextPatch(self, y: y) }
        block.pieces[at].content = .words(text, style: style, spans: spans + words.map { TextSpan(text: $0, style: style) })
    }

    private var isPlainLine: Bool { block.lines.count == 1 && anchor == .left && !isBoxed && box == nil && row == nil && block.pieces.allSatisfy { $0.highlight == nil && !$0.isTail } }
    private var canGoOn: Bool { isPlainLine && block.pieces.count > 1 && block.pieces.last?.words == nil }
    /// The next words of the same line, right behind the emoji this one ends with.
    private func goesOn(_ q: TextPatch) -> Bool {
        let gap = q.block.rect.minX - block.rect.maxX
        return q !== self && q.block.pieces.first?.words != nil && gap > -2 && gap < font.size * 0.9 && q.originalX <= originalX + CGFloat(width) + 1 && abs(q.block.rect.midY - block.rect.midY) < block.lineHeight * 0.3
            && abs(q.font.size - font.size) <= font.size * 0.15 && q.color.distance(to: color) < 40 && q.block.background.distance(to: block.background) < 10 && q.isPlainLine
            // A few specks are the edge of the emoji. More is something that wasn't read.
            && !q.kept.contains(true) && CGFloat(kept.indices.reduce(0) { $0 + (kept[$1] && CGFloat($1 % width) < q.originalX - originalX ? 1 : 0) }) < font.size * 2
    }

    /// Both parts of a line one after the other, as large as they fit. nil: each is drawn on its own.
    private func joined(_ answers: [String: String?], _ row: (whole: Row, isFirst: Bool)) -> (own: (CTLine, CGFloat, CGFloat), other: (CTLine, CGFloat, CGFloat), scale: CGFloat)? {
        guard !row.whole.isApart else { return nil }
        let a = row.whole.first, b = row.whole.second
        let steps: [Step] = [(1, 0, 1, .normal), (1, -0.015, 1, .normal), (0.96, -0.015, 1, .normal), (0.92, -0.02, 1, .normal), (0.96, 0, 1, .close), (0.92, 0, 1, .close), (0.92, 0, 1, .narrow), (0.84, 0, 1, .narrow)]
        if (a.block.texts + b.block.texts).allSatisfy({ (answers[$0] ?? nil) != nil }) {
            let gap = max(font.size * 0.27, min(b.block.rect.minX - a.block.rect.maxX, font.size * 0.35)), end = b.originalX + CGFloat(b.width) - 2
            for step in steps {
                let one = CTLineCreateWithAttributedString(a.compose(answers, scale: step.scale, tracking: step.tracking, padding: 1, letters: step.letters))
                let two = CTLineCreateWithAttributedString(b.compose(answers, scale: step.scale, tracking: step.tracking, padding: 1, letters: step.letters))
                let next = a.originalX + a.startLeft + CGFloat(CTLineGetTypographicBounds(one, nil, nil, nil)) + gap * step.scale
                guard next + CGFloat(CTLineGetTypographicBounds(two, nil, nil, nil)) <= end else { continue }
                let base = CGFloat(height) - (a.originalY + a.baseline - originalY - font.size * (1 - step.scale) * 0.36).rounded()
                let first = (one, a.originalX + a.startLeft - originalX, base), second = (two, next - originalX, base)
                return row.isFirst ? (first, second, step.scale) : (second, first, step.scale)
            }
        }
        // The other one must not wait for this one either.
        row.whole.isApart = true
        return nil
    }

    // MARK: Drawing

    private static let pictureKey = NSAttributedString.Key("pocketknife.picture")
    private static let highlightKey = NSAttributedString.Key("pocketknife.highlight")
    private static let ruleKey = NSAttributedString.Key("pocketknife.rule")

    private final class HighlightBox { let value: TextStyle.Highlight, color: CGColor, isTag: Bool; init(_ v: TextStyle.Highlight, _ c: CGColor, _ t: Bool) { value = v; color = c; isTag = t } }
    private final class PictureBox { let width, ascent, descent: CGFloat; init(_ w: CGFloat, _ a: CGFloat, _ d: CGFloat) { width = w; ascent = a; descent = d } }

    private func cgColor(_ c: PixelColor) -> CGColor {
        CGColor(colorSpace: colorSpace, components: [CGFloat(c.r) / 255, CGFloat(c.g) / 255, CGFloat(c.b) / 255, 1])!
    }

    /// The whole translation with the original's colours, highlights and emoji.
    private func compose(_ answers: [String: String?], scale: CGFloat, tracking: CGFloat, padding: CGFloat, letters: FontMatcher.Width) -> NSAttributedString {
        let result = NSMutableAttributedString(), size = font.size * scale
        var weightIndex = 0, lastHighlight: TextStyle.Highlight?
        // Tags in a row stand equally far apart. An edge that was read a little off would let two of them touch.
        let tagGap = block.pieces.indices.dropFirst().filter { block.pieces[$0].highlight != nil && block.pieces[$0 - 1].highlight != nil }.map { block.pieces[$0].gap }.filter { $0 < font.size * 0.5 }.max() ?? 0
        func attributes(_ style: TextStyle, _ text: String, _ weight: NSFont.Weight, _ index: Int, isTag: Bool = false) -> [NSAttributedString.Key: Any] {
            var match = font
            match.weight = weight
            let share = spanScales[index], lift = spanLifts[index] * scale
            var a: [NSAttributedString.Key: Any] = [
                // The dot in front of a point doesn't make it Japanese.
                .font: FontMatcher.font(for: match, text: text.filter { $0 != "・" }, size: size * share, width: letters),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): useDarkLabel ? CGColor(gray: 1, alpha: 1) : cgColor(style.color),
            ]
            if abs(lift) >= 0.5 { a[NSAttributedString.Key(kCTBaselineOffsetAttributeName as String)] = lift }
            if tracking != 0 { a[NSAttributedString.Key(kCTKernAttributeName as String)] = tracking * size }
            if let h = style.highlight, !useDarkLabel { a[Self.highlightKey] = HighlightBox(h, cgColor(style.background), isTag) }
            return a
        }
        for (index, piece) in block.pieces.enumerated() {
            switch piece.content {
            case .words(let words, var style, let spans):
                let weights = spanWeights[weightIndex..<weightIndex + spans.count + 1].map { $0 }, at = weightIndex, lines = rules[weightIndex..<weightIndex + spans.count + 1].map { $0 }
                weightIndex += spans.count + 1
                var text = Self.answer(words, answers) ?? words
                let isSigned = index == 0 && sign != nil && text.first.map { "#＃".contains($0) } == true && text.count > 1
                if isSigned { text = "# " + text.dropFirst().drop { $0 == " " } }
                if scale == 1, padding == 1, spans.isEmpty { style = widened(style, NSAttributedString(string: text, attributes: attributes(style, text, weights[0], at))) }
                if index > 0 {
                    // Keep the space there was, but always at least a word's.
                    let space = NSMutableAttributedString(string: " ", attributes: attributes(style, text, weights[0], at))
                    space.removeAttribute(Self.highlightKey, range: NSRange(location: 0, length: 1))
                    // A tag's own margins count as well.
                    let gap = style.highlight == nil ? piece.gap : max(piece.gap, tagGap) * padding
                    var margins = (style.highlight?.left ?? 0) * padding
                    if case .words = block.pieces[index - 1].content { margins += lastHighlight.map { $0.right * padding } ?? 0 }
                    let room = gap + margins
                    if room > size * 0.7 || room > piece.gap {
                        space.addAttribute(NSAttributedString.Key(kCTKernAttributeName as String), value: max(0, (min(gap, size * 3) + margins) * scale - size * 0.27), range: NSRange(location: 0, length: 1))
                    }
                    result.append(space)
                }
                lastHighlight = spans.last.map(\.style.highlight) ?? style.highlight
                let part = NSMutableAttributedString(string: text, attributes: attributes(style, text, weights[0], at, isTag: true))
                if isSigned, let sign {
                    func ink(_ from: Int, _ count: Int) -> (left: CGFloat, width: CGFloat) {
                        let line = CTLineCreateWithAttributedString(part.attributedSubstring(from: NSRange(location: from, length: count)))
                        return (CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).minX, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
                    }
                    let own = ink(0, 1), name = ink(2, (part.string as NSString).rangeOfComposedCharacterSequence(at: 2).length)
                    let at = (sign.next - sign.start) * scale + own.left - name.left
                    part.addAttribute(NSAttributedString.Key(kCTKernAttributeName as String), value: at - own.width - ink(1, 1).width + tracking * size, range: NSRange(location: 1, length: 1))
                }
                if let line = lines[0] { part.addAttribute(Self.ruleKey, value: line, range: NSRange(location: 0, length: part.length)) }
                var taken: [NSRange] = []
                for (i, span) in spans.enumerated() {
                    guard let range = SpanFinder.find(Self.answer(span.text, answers) ?? span.text, in: text, avoiding: taken) else { continue }
                    taken.append(range)
                    part.addAttributes(attributes(span.style, text, weights[i + 1], at + i + 1), range: range)
                    if span.style.highlight == nil { part.removeAttribute(Self.highlightKey, range: range) }
                    part.removeAttribute(Self.ruleKey, range: range)
                    if let line = lines[i + 1] { part.addAttribute(Self.ruleKey, value: line, range: range) }
                }
                // A space or full stop beside a word in another look goes with that word.
                let order = taken.sorted { $0.location < $1.location }, whole = part.string as NSString
                for (i, range) in order.enumerated() {
                    let from = range.location + range.length, to = i + 1 < order.count ? order[i + 1].location : whole.length
                    func adopt(_ gap: NSRange) {
                        guard gap.length > 0, !whole.substring(with: gap).contains(where: { $0.isLetter || $0.isNumber }) else { return }
                        part.setAttributes(part.attributes(at: range.location, effectiveRange: nil), range: gap)
                    }
                    adopt(NSRange(location: from, length: to - from))
                    if i == 0 { adopt(NSRange(location: 0, length: range.location)) }
                    for at in [range.location - 1, from] where at >= 0 && at < whole.length && whole.character(at: at) == 32 { part.removeAttribute(Self.ruleKey, range: NSRange(location: at, length: 1)) }
                }
                result.append(part)
            case .picture(let rect):
                // Japanese sets an emoji right after a word; a language with spaces needs one.
                var isAfterWord = false
                if index > 0, case .words(let words, _, _) = block.pieces[index - 1].content { isAfterWord = (Self.answer(words, answers) ?? words).last.map { !ScreenReader.isCJK($0) } ?? false }
                // Half of a Japanese full stop is space, which an English one doesn't have.
                let isStop = index > 0 && block.pieces[index - 1].words?.last.map { "。、．，！？）」』".contains($0) } == true
                let gap = piece.isTail ? isStop ? max(min(piece.gap, size * 0.3), piece.gap - size * 0.45) : piece.gap : index > 0 ? (isAfterWord ? min(max(piece.gap, size * 0.22), size * 0.3) : min(max(piece.gap, 1), size)) * scale : 0
                let rise = rise(rect), scale = piece.isTail ? 1 : scale
                let box = PictureBox(rect.width * scale + gap, rise * scale, max(0, rect.height - rise) * scale)
                var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateVersion1, dealloc: { Unmanaged<PictureBox>.fromOpaque($0).release() },
                                                       getAscent: { Unmanaged<PictureBox>.fromOpaque($0).takeUnretainedValue().ascent },
                                                       getDescent: { Unmanaged<PictureBox>.fromOpaque($0).takeUnretainedValue().descent },
                                                       getWidth: { Unmanaged<PictureBox>.fromOpaque($0).takeUnretainedValue().width })
                let delegate = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque())!
                result.append(NSAttributedString(string: "\u{FFFC}", attributes: [
                    .font: FontMatcher.font(for: font, text: "", size: size),
                    NSAttributedString.Key(kCTRunDelegateAttributeName as String): delegate, Self.pictureKey: index,
                ]))
            }
        }
        return result
    }

    /// A sentence in a bubble starts where it did; only a label is in the middle.
    private var isSentence: Bool { Self.isSentence(block) }
    private static func isSentence(_ block: ScreenTextBlock) -> Bool {
        let share = block.lines[0].width / block.lineHeight
        return share > 9 || share > 7 && "。！？!?".contains(block.text.last ?? " ")
    }

    /// How far a picture reaches up from the foot of its line.
    private func rise(_ rect: CGRect) -> CGFloat {
        let line = block.lines.min { abs($0.midY - rect.midY) < abs($1.midY - rect.midY) }!
        let own = line.minY + baseline + originalY - block.lines[0].minY - rect.minY
        // The middle of an emoji is that of a capital. Further off, the line was measured wrong.
        let usual = rect.height / 2 + font.size * 0.36
        return rect.height > font.size * 0.75 && rect.height < font.size * 1.35 && abs(own - usual) > font.size * 0.1 ? usual : own
    }

    /// A button stays as wide as it was, with a shorter word in the middle of it.
    private func widened(_ style: TextStyle, _ text: NSAttributedString) -> TextStyle {
        guard let h = style.highlight else { return style }
        let width = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))
        let extra = (h.rect.width - h.left - h.right - width) / 2
        guard extra > 0 else { return style }
        var style = style
        // Several tags in a row are labels, however long the row is.
        let isSentence = isSentence && block.pieces.count == 1
        if block.pieces.count > 1, abs(h.left - h.right) < block.lineHeight {
            style.highlight?.left = (h.left + h.right) / 2 + extra; style.highlight?.right = (h.left + h.right) / 2 + extra
            return style
        }
        style.highlight?.left += isSentence ? 0 : extra; style.highlight?.right += isSentence ? extra * 2 : extra
        return style
    }

    private static func answer(_ text: String, _ answers: [String: String?]) -> String? { answers[text] ?? nil }

    private typealias Step = (scale: CGFloat, tracking: CGFloat, padding: CGFloat, letters: FontMatcher.Width)

    /// Draws the translation where the original stood: same size, same baselines, same fixed edge.
    /// Text that is too long first uses the free lines and space there are, then gets slightly
    /// tighter and smaller, never squeezed, and only at the very end is it cut with an ellipsis.
    func render(_ answers: [String: String?]) -> CGImage? {
        if row == nil, let drawn { drawn.ground = ground; return drawn.render(answers) }
        guard let row else { return render(answers, isMeasuring: false, row: nil) }
        let part = row.isFirst ? row.whole.first : row.whole.second
        part.ground = ground
        return part.render(answers, isMeasuring: false, row: row)
    }

    private func render(_ answers: [String: String?], isMeasuring: Bool, row: (whole: Row, isFirst: Bool)?) -> CGImage? {
        if !isMeasuring, let box, let image = render(answers, in: box) { return image }
        var answers = answers
        let whole = row.flatMap { joined(answers, $0) }
        let count = block.lines.count
        let blockLeft = block.rect.minX - originalX, blockRight = block.rect.maxX - originalX
        let middle = (blockLeft + blockRight) / 2, end = CGFloat(width) - 2
        var room: CGFloat
        switch anchor {
        case .left: room = end - startLeft
        case .centre: room = 2 * min(middle - 2, end - middle)
        case .right: room = inkRight - 2 - (block.pieces.count == 1 ? block.pieces[0].highlight?.left ?? 0 : 0)
        }
        guard room > 4, compose(answers, scale: 1, tracking: 0, padding: 1, letters: .normal).length > 0 else { return nil }
        // Room for the end of the last tag.
        var lastTag: TextStyle.Highlight?
        if case .words(_, let style, _)? = block.pieces.last?.content, count == 1 { lastTag = style.highlight }
        var firstTag: TextStyle.Highlight?
        if case .words(_, let style, _)? = block.pieces.first?.content, count == 1 { firstTag = style.highlight }
        /// From the top of the first line to the lowest place a letter may reach.
        let top = baseline - font.size * 0.9, depth = CGFloat(height) - top

        /// Whether it may have more lines than the original.
        var mayGrow = true
        struct Layout { var lines: [CTLine]; var pitch: CGFloat; var scale: CGFloat; var padding: CGFloat; var fits: Bool; var losesNumber = false }
        func layout(_ scale: CGFloat, _ tracking: CGFloat, _ padding: CGFloat, _ letters: FontMatcher.Width, last isLast: Bool) -> Layout {
            let string = compose(answers, scale: scale, tracking: tracking, padding: padding, letters: letters)
            let ends = [0, string.length - 1].map { (string.attribute(Self.highlightKey, at: $0, effectiveRange: nil) as? HighlightBox)?.value }
            let end = anchor == .left && lastTag != nil ? (ends[1]?.right ?? 0) * scale * padding - (firstTag?.left ?? 0) + (ends[0]?.left ?? 0) * scale * padding : 0
            let room = room - end
            let setter = CTTypesetterCreateWithAttributedString(string), total = string.length
            let tight = font.size * scale * 1.22
            // English needs less space between lines than Japanese, which can make room for one more.
            var allowed = count, step = pitch
            var ranges = breakLines(setter, total, count == 1 ? 1 : .max, room)
            if ranges.count > count || !fits(setter, ranges, room) {
                ranges = breakLines(setter, total, .max, room)
                // In a bubble all of its height counts, but for its margin. Otherwise from the top of the first line to the foot of the last.
                let size = font.size * scale, high: CGFloat
                if let inside { high = inside.bottom - inside.top - size * 0.92 - font.size * 0.9 }
                else if count > 1 { high = depth - size * 0.93 - 1 }
                else { high = depth - size * 0.25 - font.size * 0.9 }
                let most = max(count, Int(high / (inside != nil ? size * 1.24 : count > 1 ? size * 1.18 : tight)) + 1)
                let isBroken = ranges.dropFirst().contains { range in
                    let around = (string.string as NSString).substring(with: NSRange(location: range.location - 1, length: 2))
                    return around.allSatisfy { $0.isLetter && !ScreenReader.isCJK($0) }
                }
                if mayGrow, ranges.count > count, ranges.count <= most, !isBroken, !isBoxed, lastTag == nil, count > 1 || text.count > 7, count > 1 || block.lineStart == block.lines[0].minX || anchor == .centre {
                    allowed = ranges.count
                    step = min(max(pitch, tight), high / CGFloat(allowed - 1))
                } else if count == 1 {
                    ranges = breakLines(setter, total, 1, room)
                }
            }
            let ok = ranges.count <= allowed && fits(setter, ranges, room)
            var lines = ranges.prefix(allowed).map { CTTypesetterCreateLine(setter, $0) }, losesNumber = false
            if isLast, !ok, let last = ranges.prefix(allowed).last {
                let rest = CTTypesetterCreateLine(setter, CFRange(location: last.location, length: total - last.location))
                var attributes = string.attributes(at: last.location, effectiveRange: nil)
                attributes[Self.pictureKey] = nil
                attributes[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = nil
                // Only the words get shorter, not the time behind them.
                let tail = block.pieces.last?.isTail == true && last.location < total - 1 ? string.attributedSubstring(from: NSRange(location: total - 1, length: 1)) : nil
                let space = tail.map { CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString($0), nil, nil, nil)) } ?? 0
                let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attributes))
                let shown = CTTypesetterSuggestClusterBreak(setter, last.location, Double(room - space - (lines.count == 1 ? indent : 0)) - CTLineGetTypographicBounds(dots, nil, nil, nil))
                losesNumber = (string.string as NSString).substring(from: min(total, last.location + shown)).contains(where: \.isNumber)
                if let tail {
                    let whole = NSMutableAttributedString(attributedString: string.attributedSubstring(from: NSRange(location: last.location, length: min(shown, total - 1 - last.location))))
                    whole.append(NSAttributedString(string: "\u{2026}", attributes: attributes))
                    whole.append(tail)
                    lines[lines.count - 1] = CTLineCreateWithAttributedString(whole)
                } else {
                    lines[lines.count - 1] = CTLineCreateTruncatedLine(rest, Double(room - (lines.count == 1 ? indent : 0)), .end, dots) ?? rest
                }
            }
            return Layout(lines: lines, pitch: step, scale: scale, padding: padding, fits: ok, losesNumber: losesNumber)
        }
        func breakLines(_ setter: CTTypesetter, _ total: Int, _ most: Int, _ room: CGFloat) -> [CFRange] {
            var ranges: [CFRange] = [], at = 0
            while at < total {
                let space = room - (ranges.isEmpty ? indent : 0)
                let n = most == 1 ? total : max(1, CTTypesetterSuggestLineBreak(setter, at, Double(space)))
                ranges.append(CFRange(location: at, length: min(n, total - at)))
                at += n
            }
            return ranges
        }
        func fits(_ setter: CTTypesetter, _ ranges: [CFRange], _ room: CGFloat) -> Bool {
            ranges.enumerated().allSatisfy {
                let line = CTTypesetterCreateLine(setter, $1)
                return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)) <= room - ($0 == 0 ? indent : 0) + 0.5
            }
        }

        // Better a small word in a tag than half of one.
        let highlight = block.pieces.lazy.compactMap { piece -> TextStyle.Highlight? in
            if case .words(_, let style, _) = piece.content { return style.highlight }
            return nil
        }.first
        // A little tighter first, then narrow letters of nearly the same size, and small ones last.
        // A tag gives up some of its inner margin at the same time, so neither is lost.
        // In a chat every bubble has letters of nearly one size, so there they get closer before they get small.
        let isChat = isBubble || isInBubble || count == 1 && block.pieces.count > 1 && block.pieces.last?.words == nil || paragraph?.parts.contains { $0.isBubble || $0.isInBubble } == true
        var steps: [Step] = [(1, 0, 1, .normal)]
        if highlight != nil {
            steps += [(1, -0.01, 0.9, .normal), (0.97, -0.01, 0.85, .normal), (0.94, -0.015, 0.8, .normal), (0.97, 0, 0.85, .close)]
            steps += [(1, 0, 0.85, .narrow), (0.96, 0, 0.8, .narrow), (0.92, 0, 0.8, .narrow), (0.88, 0, 0.75, .narrow), (0.84, 0, 0.75, .narrow), (0.8, -0.01, 0.7, .narrow), (0.75, -0.01, 0.7, .narrow), (0.7, -0.02, 0.7, .narrow)]
        } else {
            steps += isChat ? [(1, -0.015, 1, .normal), (0.97, -0.015, 1, .normal), (0.94, -0.02, 1, .normal), (0.97, 0, 1, .close), (0.94, -0.01, 1, .close), (0.94, -0.022, 1, .close)]
                : [(1, -0.015, 1, .normal), (0.96, -0.015, 1, .normal), (0.92, -0.02, 1, .normal), (0.88, -0.02, 1, .normal), (0.96, 0, 1, .close), (0.92, 0, 1, .close)]
            steps += [(0.96, 0, 1, .narrow), (0.92, 0, 1, .narrow), (0.88, 0, 1, .narrow), (0.84, 0, 1, .narrow), (0.8, -0.01, 1, .narrow), (0.75, -0.01, 1, .narrow), (0.7, -0.02, 1, .narrow)]
        }
        if isBoxed || highlight != nil || count == 1 && text.count < 8 { steps.append((0.62, -0.02, 0.7, .narrow)) }
        // A big number in an ad is still large at half its size.
        if count == 1, text.count < 8, font.size > 40 { steps.append((0.54, -0.02, 0.7, .narrow)); steps.append((0.48, -0.02, 0.7, .narrow)) }
        // One word can't be cut and still be read.
        if count == 1, block.lineHeight > 12, answers.values.compactMap({ $0 }).count > 0, !compose(answers, scale: 1, tracking: 0, padding: 1, letters: .normal).string.trimmingCharacters(in: .whitespaces).contains(" ") {
            steps.append((0.62, -0.02, 0.7, .narrow)); steps.append((0.54, -0.02, 0.7, .narrow))
        } else if count == 1, highlight == nil, block.lineHeight > 12 { steps.append((0.64, -0.02, 1, .narrow)) }
        // Smaller than this nobody likes to read, unless the original was as small.
        let isTight = highlight != nil || isBoxed, isShort = count == 1 && text.count < 8
        let least = min(1, max((isTight || isShort ? 8.2 : 9.2) / font.size, isTight || isShort ? font.size > 40 ? 0.48 : 0.6 : 0.7))
        steps.removeAll { $0.scale < least - 0.02 }
        if isColumnNarrow == true { steps = [(1, 0, 1, .narrow)] + steps.filter { $0.letters == .narrow && $0.scale < 1 } }
        // Among other lines a sentence looks better a little smaller than in other letters.
        if let own = listScale, own >= least || own == 1 {
            steps = [(own, 0, 1, .normal), (own, -0.015, 1, .normal), (own * 0.97, -0.015, 1, .normal)]
            if text.count > 20 { steps += [(own * 0.92, -0.015, 1, .normal), (own * 0.9, -0.02, 1, .normal)] }
            steps += [(own, -0.005, 1, .close), (own * 0.95, -0.01, 1, .close), (own, -0.005, 1, .narrow), (own * 0.95, -0.01, 1, .narrow)]
            if block.pieces.count < 2 { steps.append((own * 0.88, -0.02, 1, .narrow)) }
        }
        // What is too long in a row ends before the tag or number after it, not after that.
        if whole == nil, listScale != nil, block.pieces.count > 1, block.pieces.dropFirst().reduce(0, { $0 + ($1.words?.count ?? 0) }) <= max(8, (block.pieces[0].words?.count ?? 0) / 2), case .words(let first, _, _) = block.pieces[0].content, let whole = answers[first] ?? nil {
            let last = steps[steps.count - 1]
            var words = whole.split(separator: " ")
            while words.count > 2, !layout(last.scale, last.tracking, last.padding, last.letters, last: false).fits {
                words.removeLast()
                answers[first] = words.joined(separator: " ") + "\u{2026}"
            }
            if whole.split(separator: " ").dropFirst(words.count).contains(where: { $0.contains(where: \.isNumber) }) { return nil }
        }
        /// The parts of one paragraph all take what the longest of them needs.
        var first = 0
        if !isMeasuring, let paragraph {
            for part in paragraph.parts where part.block.texts.allSatisfy({ answers[$0] != nil }) {
                _ = part.render(answers, isMeasuring: true, row: nil)
                first = max(first, min(part.needed, steps.count - 1))
            }
        }
        func fitted() -> Layout {
            // A paragraph stays as wide as it was if it can, and only then uses the space beside it.
            needed = 0
            // Slightly tighter letters on the original lines look better than one more line.
            mayGrow = !(count > 1 && first == 0 && listScale == nil)
            if count > 1, anchor == .left, listScale == nil, first == 0 {
                let whole = room
                room = min(whole, blockRight - startLeft + font.size * 1.2)
                let own = layout(1, 0, 1, steps[0].letters, last: false)
                room = whole
                if own.fits { return own }
            }
            if !mayGrow {
                for (i, step) in steps.enumerated() where step.letters == .normal && step.scale >= 0.96 {
                    let own = layout(step.scale, step.tracking, step.padding, step.letters, last: false)
                    if own.fits { needed = i; return own }
                }
                mayGrow = true
            }
            needed = first
            var best = layout(steps[first].scale, steps[first].tracking, steps[first].padding, steps[first].letters, last: first == steps.count - 1)
            for (i, step) in steps.enumerated().dropFirst(first + 1) where !best.fits { best = layout(step.scale, step.tracking, step.padding, step.letters, last: i == steps.count - 1); needed = i }
            // What has to be cut anyway keeps the size of its neighbours.
            if !best.fits, listScale != nil, block.pieces.count == 1, steps.count > 2 { let step = steps[steps.count - 2]; best = layout(step.scale, step.tracking, 1, step.letters, last: true) }
            return best
        }
        var best = fitted()
        if isMeasuring { return nil }
        /// Where every line goes: from the left, and up from the lower edge.
        func place(_ best: Layout) -> [(CTLine, CGFloat, CGFloat)] {
            let isTags = count == 1 && block.pieces.allSatisfy { if case .words(_, let style, _) = $0.content { style.highlight != nil } else { false } }
            var placed: [(CTLine, CGFloat, CGFloat)] = []
            // A smaller tag still starts where the original did.
            for (i, line) in best.lines.enumerated() {
                let first = (CTLineGetGlyphRuns(line) as! [CTRun]).first.flatMap { (CTRunGetAttributes($0) as NSDictionary)[Self.highlightKey] as? HighlightBox }?.value
                let shift = firstTag.map { $0.left - (first ?? $0).left * best.scale * best.padding } ?? 0
                let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
                let start: CGFloat
                switch anchor {
                case .left where columnStart != nil: start = startLeft + (i == 0 && indent > font.size * 0.3 ? indent : 0)
                case .left: start = -shift + inkLeft + (i == 0 ? indent : 0) - (ink.isNull || ink.minX > font.size ? 0 : ink.minX)
                case .centre: start = middle - advance / 2
                // Beside another text it only grows to the left when it has to.
                case .right where firstTag != nil: start = advance < inkRight - inkLeft ? middle - advance / 2 : inkRight - advance
                case .right: start = (isBeside || startsColumn) && advance < inkRight - inkLeft ? startLeft : inkRight - advance
                }
                // Smaller text is centred where the original line was, not left hanging at its foot.
                let lift = best.lines.count == count ? font.size * (1 - best.scale) * 0.36 : 0
                var base = CGFloat(height) - (baseline - lift + CGFloat(i) * best.pitch).rounded()
                if let inside, best.lines.count > count { // all of them in the middle of the bubble
                    let size = font.size * best.scale, high = CGFloat(best.lines.count - 1) * best.pitch + size * 0.92
                    base = CGFloat(height) - (inside.top + (inside.bottom - inside.top - high) / 2 + size * 0.72 + CGFloat(i) * best.pitch).rounded()
                } else if count > 1, best.lines.count > count { // no lower than there is room
                    let foot = baseline + CGFloat(best.lines.count - 1) * best.pitch + font.size * best.scale * 0.21
                    base += max(0, foot - CGFloat(height) + 1).rounded(.up)
                }
                if isTags, let box = highlight?.rect { // capitals in the middle of it
                    let capitals = CTFontGetCapHeight(FontMatcher.font(for: font, text: "A", size: font.size * best.scale) as CTFont)
                    base = (CGFloat(height) - (box.midY - originalY) - capitals / 2).rounded()
                }
                placed.append((line, start, base))
            }
            return placed
        }
        /// The first thing in the way of the new letters.
        func obstacle(_ placed: [(CTLine, CGFloat, CGFloat)], _ scale: CGFloat) -> CGFloat? {
            guard !kept.isEmpty else { return nil }
            var nearest: CGFloat?
            for (line, start, base) in placed {
                let wide = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
                let x0 = max(0, Int(start)), x1 = min(width, Int(start + wide)), foot = height - Int(base)
                let y0 = max(0, foot - Int(font.size * scale * 0.7)), y1 = min(height, foot)
                guard x0 < x1, y0 < y1 else { continue }
                // One column can be a speck.
                if let hit = (x0..<x1).first(where: { x in (y0..<y1).reduce(0) { $0 + (kept[$1 * width + x] ? 1 : 0) } > 2 }) { nearest = min(nearest ?? .infinity, CGFloat(hit)) }
            }
            return nearest
        }
        var placed = place(best), coversRest = false
        if let whole { best = Layout(lines: [whole.own.0], pitch: 0, scale: whole.scale, padding: 1, fits: true); placed = [whole.own] }
        if whole == nil, let hit = obstacle(placed, best.scale) {
            // Once more with less room. If that isn't enough the original stays: better than two texts on top of each other.
            let less = hit - font.size * 0.3 - startLeft
            let whole = room, first = (best, placed)
            var isFree = false
            if anchor == .left, less > (blockRight - blockLeft) * 0.5, less < room {
                room = less
                best = fitted()
                placed = place(best)
                isFree = obstacle(placed, best.scale) == nil
            }
            if !isFree {
                // A whole paragraph isn't given up for a footnote sign that wasn't read. It is covered.
                guard count > 2, kept.lazy.filter({ $0 }).count * 100 < width * height * 2 else { return nil }
                room = whole
                (best, placed) = first
                coversRest = true
            }
        }

        // A number or price never disappears.
        guard !best.losesNumber else { return nil }
        // The smallest print is part of a picture, which wider words would leave.
        if count == 1, !isBoxed, highlight == nil, font.size < 8.6, let line = best.lines.first,
           CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) > (blockRight - blockLeft) * 1.2 { return nil }

        var pixels = erased
        if coversRest {
            let own = block.background.bytes
            for row in 0..<height { for col in 0..<width where kept[row * width + col] {
                for r in max(0, row - 2)...min(height - 1, row + 2) { for c in max(0, col - 2)...min(width - 1, col + 2) {
                    let i = (r * width + c) * 4
                    guard pixels[i + 3] == 0 else { continue }
                    for k in 0..<3 { pixels[i + k] = own[k] }
                    pixels[i + 3] = 255
                } }
            } }
        }
        if ground.distance(to: block.background) > 0, !useDarkLabel {
            let change = zip(ground.bytes, block.background.bytes).map { Int($0) - Int($1) }
            for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] == 255 {
                for k in 0..<3 { pixels[i + k] = UInt8(max(0, min(255, Int(pixels[i + k]) + change[k]))) }
            }
        }
        let w = width, h = height
        return pixels.withUnsafeMutableBytes { p -> CGImage? in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: colorSpace,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            c.setShouldSmoothFonts(true)
            // Where the second part begins, that one draws both.
            if whole != nil, let row, row.isFirst { c.clip(to: CGRect(x: 0, y: 0, width: row.whole.second.originalX - originalX, height: CGFloat(h))) }
            for (i, (line, start, base)) in placed.enumerated() {
                drawHighlights(line, c, start, base, best.scale, best.padding)
                drawRules(line, c, start, base, best.scale, through: false)
                c.textPosition = CGPoint(x: start, y: base)
                CTLineDraw(line, c)
                drawRules(line, c, start, base, best.scale, through: true)
                // In its own row a tail stays as high as it was, however small the words get.
                let tailLift = inside != nil && best.lines.count > count ? nil : (baseline + CGFloat(count - 1) * pitch).rounded() - (baseline + CGFloat(i) * best.pitch).rounded()
                drawPictures(line, c, start, base, best.scale, tailLift)
            }
            if let whole, let row {
                // The rest of the line, as far as it is in here.
                let other = row.isFirst ? row.whole.second : row.whole.first, (line, start, base) = whole.other
                other.ground = ground
                other.drawRules(line, c, start, base, whole.scale, through: false)
                c.textPosition = CGPoint(x: start, y: base)
                CTLineDraw(line, c)
                other.drawPictures(line, c, start, base, whole.scale, nil)
            }
            for (row, end) in outside.enumerated() {
                if end.0 > 0 { memset(p.baseAddress! + row * w * 4, 0, end.0 * 4) }
                if end.1 > 0 { memset(p.baseAddress! + (row * w + w - end.1) * 4, 0, end.1 * 4) }
            }
            // Better the original than half a tag or picture beside the new words.
            if CGFloat(torn.count) >= block.lineHeight * 0.5 * CGFloat(count) {
                func pixel(_ i: Int) -> (PixelColor, UInt8) { (PixelColor((p[i * 4], p[i * 4 + 1], p[i * 4 + 2])), p[i * 4 + 3]) }
                let left = torn.filter { place in
                    if let beside = place.beside, pixel(beside).1 > 200 { return false }
                    return pixel(place.at).0.distance(to: place.color) > 60
                }.count
                guard CGFloat(left) < block.lineHeight * 0.5 * CGFloat(count) else { return nil }
            }
            return c.makeImage()
        }
    }

    /// The words at their full size, in a button that is as much wider as they need. Only when the
    /// page has no room for that they get closer to its ends, and then smaller.
    private func render(_ answers: [String: String?], in box: StretchBox) -> CGImage? {
        let left = Int(box.rect.minX) - box.rim, across = Int(box.rect.width) + box.rim * 2
        let before = box.before - left, after = box.after - left, inner = CGFloat(after - before - 1)
        let margin = CGFloat(min(box.before - Int(box.rect.minX), Int(box.rect.maxX) - box.after))
        var steps: [Step] = [(1, 0, 1, .normal), (1, -0.015, 1, .normal)]
        steps += isSentence ? [(0.97, -0.015, 1, .normal), (0.94, -0.02, 1, .normal), (0.97, 0, 1, .close), (0.94, -0.01, 1, .close), (0.94, -0.022, 1, .close)]
            : [(0.96, -0.015, 1, .normal), (0.92, -0.015, 1, .normal), (0.96, 0, 1, .close), (0.92, 0, 1, .close)]
        steps += [(0.94, 0, 1, .narrow), (0.88, 0, 1, .narrow), (0.82, 0, 1, .narrow), (0.76, 0, 1, .narrow), (0.7, -0.01, 1, .narrow), (0.64, -0.01, 1, .narrow)]
        let least = min(1, max(8.5 / font.size, 0.6))
        var chosen: (line: CTLine, scale: CGFloat, width: CGFloat, extra: Int, toLeft: Int)?
        search: for step in steps where step.scale >= least - 0.02 {
            let line = CTLineCreateWithAttributedString(compose(answers, scale: step.scale, tracking: step.tracking, padding: 1, letters: step.letters))
            let wide = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
            // It stays where it starts if it can.
            for (tight, isFixed) in [(0, true), (0.35, true), (0, false), (0.35, false), (0.55, false)] as [(CGFloat, Bool)] {
                let extra = max(0, Int((wide - inner - margin * tight * 2).rounded(.up)))
                let toLeft: Int
                if extra <= box.freeRight { toLeft = 0 }
                else if isFixed { continue }
                else if extra <= box.usableLeft { toLeft = extra }
                else if extra <= box.freeRight + box.usableLeft { toLeft = extra - box.freeRight }
                else { continue }
                // A message goes on starting where the others do.
                if isSentence, toLeft > 0 { continue }
                chosen = (line, step.scale, wide, extra, toLeft)
                break search
            }
        }
        guard let chosen else { return nil }
        let w = width, h = height, origin = left - x, toRight = chosen.extra - chosen.toLeft
        let from = origin + before - chosen.toLeft, to = origin + after + toRight
        guard from >= 0, to < w, to > from else { return nil }
        // As wide as it was, only its letters change.
        var pixels = chosen.extra == 0 ? erased : [UInt8](repeating: 0, count: w * h * 4)
        if chosen.extra > 0 { for row in 0..<h {
            // Its empty columns, blended from one end to the other, then the ends that moved.
            let own = row * across * 4, out = row * w * 4
            for col in from...to {
                for k in 0..<3 {
                    let a = Int(boxPixels[own + before * 4 + k]), b = Int(boxPixels[own + after * 4 + k])
                    pixels[out + col * 4 + k] = UInt8((a * (to - col) + b * (col - from)) / (to - from))
                }
                pixels[out + col * 4 + 3] = 255
            }
            func move(_ columns: Range<Int>, _ by: Int) {
                guard by != 0 else { return }
                for col in columns where origin + col + by >= 0 && origin + col + by < w {
                    for k in 0..<4 { pixels[out + (origin + col + by) * 4 + k] = k == 3 ? 255 : boxPixels[own + col * 4 + k] }
                }
            }
            move(0..<before, -chosen.toLeft)
            move(after + 1..<across, toRight)
        } }
        return pixels.withUnsafeMutableBytes { p -> CGImage? in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            c.setShouldSmoothFonts(true)
            let start = chosen.extra == 0 && isSentence ? startLeft : CGFloat(from) + CGFloat(to - from + 1) / 2 - chosen.width / 2
            let base = CGFloat(h) - (baseline - font.size * (1 - chosen.scale) * 0.36).rounded()
            drawRules(chosen.line, c, start, base, chosen.scale, through: false)
            c.textPosition = CGPoint(x: start, y: base)
            CTLineDraw(chosen.line, c)
            return c.makeImage()
        }
    }

    private func drawHighlights(_ line: CTLine, _ c: CGContext, _ start: CGFloat, _ base: CGFloat, _ scale: CGFloat, _ padding: CGFloat) {
        var open: (box: HighlightBox, from: CGFloat, to: CGFloat)?
        func close() {
            guard let (box, from, to) = open else { return }
            let h = box.value, height = h.rect.height * scale
            let baselineInBox = baseline + originalY - block.lines[0].minY + h.top  // from its top edge
            let pad = box.isTag ? (h.left * scale * padding, h.right * scale * padding) : (min(h.left, 3 * scale + h.radius / 2), min(h.right, 3 * scale + h.radius / 2))
            var r = CGRect(x: from - pad.0, y: (base + baselineInBox * scale - height).rounded(),
                           width: to - from + pad.0 + pad.1, height: height.rounded())
            if box.isTag, block.lines.count == 1 { // its height stays, however small the words get
                r.origin.y = CGFloat(self.height) - (h.rect.maxY - originalY)
                r.size.height = h.rect.height
            }
            c.setFillColor(box.color)
            c.addPath(CGPath(roundedRect: r, cornerWidth: min(h.radius, r.width / 2, r.height / 2), cornerHeight: min(h.radius, r.width / 2, r.height / 2), transform: nil))
            c.fillPath()
            open = nil
        }
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let box = (CTRunGetAttributes(run) as NSDictionary)[Self.highlightKey] as? HighlightBox
            var at = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &at)
            let from = start + at.x, to = from + CGFloat(CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil))
            if let box, let now = open, now.box === box { open = (box, now.from, to); continue }
            close()
            if let box { open = (box, from, to) }
        }
        close()
    }

    /// The line under a link, as long as the translated words, with room for a "g" or "y" as in a browser.
    private func drawRules(_ line: CTLine, _ c: CGContext, _ start: CGFloat, _ base: CGFloat, _ scale: CGFloat, through: Bool) {
        let end = start + CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
        var parts: [(box: RuleBox, from: CGFloat, to: CGFloat, gaps: [ClosedRange<CGFloat>])] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let info = CTRunGetAttributes(run) as NSDictionary, count = CTRunGetGlyphCount(run)
            guard let box = info[Self.ruleKey] as? RuleBox, (box.below < 0) == through, count > 0 else { continue }
            var at = [CGPoint](repeating: .zero, count: count), glyphs = [CGGlyph](repeating: 0, count: count), sizes = [CGRect](repeating: .zero, count: count)
            CTRunGetPositions(run, CFRange(), &at)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            var gaps: [ClosedRange<CGFloat>] = []
            let away = box.rule.isApart ? box.below : box.below * scale
            if !through, !box.rule.isApart, let font = info[kCTFontAttributeName] {
                CTFontGetBoundingRectsForGlyphs(font as! CTFont, .horizontal, glyphs, &sizes, count)
                let thick = CGFloat(box.rule.thickness)
                for (p, size) in zip(at, sizes) where size.minY < -away - thick * 0.5 { gaps.append(start + p.x + size.minX - thick...start + p.x + size.maxX + thick) }
            }
            let from = start + at[0].x, to = min(from + CGFloat(CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil)), end)
            if let last = parts.last, last.box === box, abs(last.to - from) < 2 { parts[parts.count - 1].to = to; parts[parts.count - 1].gaps += gaps } else { parts.append((box, from, to, gaps)) }
        }
        for part in parts {
            let rule = part.box.rule, away = rule.isApart ? part.box.below : part.box.below * scale
            let y = (base - away).rounded() - CGFloat(rule.thickness)
            c.setFillColor(part.box.color)
            var x = part.from
            for gap in part.gaps.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if gap.lowerBound > x { c.fill(CGRect(x: x, y: y, width: gap.lowerBound - x, height: CGFloat(rule.thickness))) }
                x = max(x, gap.upperBound)
            }
            if part.to > x { c.fill(CGRect(x: x, y: y, width: part.to - x, height: CGFloat(rule.thickness))) }
        }
    }

    private func drawPictures(_ line: CTLine, _ c: CGContext, _ start: CGFloat, _ base: CGFloat, _ scale: CGFloat, _ tailLift: CGFloat?) {
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            guard let index = (CTRunGetAttributes(run) as NSDictionary)[Self.pictureKey] as? Int, let image = pictures[index].map({ onGround($0, block.pieces[index].isTail) }),
                  case .picture(let rect) = block.pieces[index].content else { continue }
            var at = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &at)
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil))
            if block.pieces[index].isTail {
                let y = CGFloat(height) - (rect.maxY - originalY) + (tailLift ?? base - CGFloat(height) + (baseline + CGFloat(block.lines.count - 1) * pitch).rounded())
                c.draw(image, in: CGRect(x: (start + at.x + width - rect.width).rounded(), y: y.rounded(), width: rect.width, height: rect.height))
                continue
            }
            let foot = rect.height - rise(rect)
            // Whole pixels, and only ever scaled evenly, so it stays as sharp as it was.
            c.draw(image, in: CGRect(x: (start + at.x + width - rect.width * scale).rounded(), y: (base - foot * scale).rounded(),
                                     width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded()))
        }
    }

    /// A picture was cut out with the page behind it, which can have another colour by now, as under the mouse.
    private func onGround(_ image: CGImage, _ isTail: Bool) -> CGImage {
        let own = block.background
        guard ground.distance(to: own) > 0, !useDarkLabel, let data = image.dataProvider?.data else { return image }
        var bytes = [UInt8](data as Data)
        let change = zip(ground.bytes, own.bytes).map { Double($0) - Double($1) }
        // The edges of letters are blended with it. How far they go tells how much.
        var far = 60.0
        if isTail { for i in stride(from: 0, to: bytes.count, by: 4) { far = max(far, Double(PixelColor((bytes[i], bytes[i + 1], bytes[i + 2])).distance(to: own))) } }
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let share = 1 - Double(PixelColor((bytes[i], bytes[i + 1], bytes[i + 2])).distance(to: own)) / far
            if share > 0 { for k in 0..<3 { bytes[i + k] = UInt8(max(0, min(255, Double(bytes[i + k]) + change[k] * share))) } }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return image }
        return CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.width * 4, space: colorSpace,
                       bitmapInfo: image.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) ?? image
    }

    /// Follows the content under this patch into a new frame.
    func follow(_ frame: CapturedFrame, _ strips: [LTShift]) {
        var f = lt_follow(strips, source, Int32(width), Int32(height), background, foreground,
                          frame.luma, Int32(frame.width), Int32(frame.height), Int32(x), Int32(y))
        // Nearly the same is another text: the row below in a list, or a number that went up.
        let isSure = f.visible == 0 || f.stale != 0 || isSame(Int(f.first)..<Int(f.last), dy: Int(f.dy), in: frame)
        if !isSure, f.dy != 0 { f.visible = 0 }
        lastShift = Int(f.dy)
        settle(f, in: frame)
        if !isSure, visibleRows != nil, selection == nil { isStale = true }
    }
    /// How far it went with the last frame.
    private(set) var lastShift = 0

    private static func key(_ luma: [UInt8], _ w: Int, _ h: Int, _ background: UInt8, _ foreground: UInt8, _ x: Int, _ y: Int, _ frame: CapturedFrame) -> (row: Int, hash: UInt64, strip: Int)? {
        let n = Int(LT_STRIPS), wide = max(1, frame.width / n), stroke = max(12, abs(Int(foreground) - Int(background)) / 2)
        var best = (row: 0, strip: 0, ink: 0)
        for row in 0..<h {
            var ink = [Int](repeating: 0, count: n)
            for col in 0..<w where abs(Int(luma[row * w + col]) - Int(background)) > stroke { ink[min(n - 1, (x + col) / wide)] += 1 }
            for s in 0..<n where ink[s] > best.ink { best = (row, s, ink[s]) }
        }
        let hash = frame.hashes[(y + best.row) * n + best.strip]
        return best.ink < 12 || hash == 0 ? nil : (best.row, hash, best.strip)
    }

    /// Every place in a frame where it could be now, as a distance.
    func places(in frame: CapturedFrame) -> [Int] {
        var out = [Int32](repeating: 0, count: 24)
        let n = lt_find_row(source, Int32(width), Int32(height), background, foreground, frame.luma, Int32(frame.width), Int32(frame.height), Int32(x), &out, 24)
        return out.prefix(Int(n)).map { Int($0) - y }
    }
    /// It stands that far away with the very same letters. Only a whole one is certain: a line
    /// with another number in it looks nearly the same.
    func isAt(dy: Int, in frame: CapturedFrame) -> Bool {
        isSame(0..<height, dy: dy, in: frame) && lt_match(source, Int32(width), Int32(height), background, foreground, frame.luma, Int32(frame.width), Int32(frame.height), Int32(x), Int32(y + dy)).score >= 0.6
    }

    private func isSame(_ rows: Range<Int>, dy: Int, in frame: CapturedFrame) -> Bool {
        // Beside the text itself something else can have come or gone, such as the buttons under the mouse.
        var area = block.rect
        // The same name can stand there with another time after it.
        if let tail = block.pieces.last, tail.isTail, case .picture(let rect) = tail.content { area = area.union(rect) }
        let text = area.offsetBy(dx: -originalX, dy: -originalY).integral, r0 = max(rows.lowerBound, Int(text.minY)), r1 = min(rows.upperBound, Int(text.maxY))
        return lt_same(source, Int32(width), background, foreground, Int32(r0), Int32(r1), Int32(text.minX), Int32(text.maxX), Int32(max(8, block.lines[0].height)),
                frame.luma, Int32(frame.width), Int32(frame.height), Int32(x), Int32(y + dy)) != 0
    }

    /// It went that far, also when that is off the screen.
    func shift(dy: Int, in frame: CapturedFrame) {
        let m = lt_match(source, Int32(width), Int32(height), background, foreground, frame.luma, Int32(frame.width), Int32(frame.height), Int32(x), Int32(y + dy))
        let isThere = m.score >= 0.12 && isSame(Int(m.first)..<Int(m.last), dy: dy, in: frame)
        lastShift += dy
        settle(LTFollow(dy: Int32(dy), visible: isThere ? 1 : 0, first: m.first, last: m.last, stale: 0), in: frame)
    }

    /// Which window it is in, and where in there.
    var home: (window: CGWindowID, x: CGFloat, y: CGFloat)?

    /// Its window was moved. Stays where it is if it isn't to be seen there.
    func move(dx: Int, dy: Int, in frame: CapturedFrame) -> Bool {
        let m = lt_match(source, Int32(width), Int32(height), background, foreground, frame.luma, Int32(frame.width), Int32(frame.height), Int32(x + dx), Int32(y + dy))
        guard m.score >= 0.6 else { return false }
        x += dx; y += dy
        settle(LTFollow(dy: 0, visible: 1, first: m.first, last: m.last, stale: 0), in: frame)
        return true
    }

    private func settle(_ f: LTFollow, in frame: CapturedFrame) {
        y += Int(f.dy)
        visibleRows = f.visible != 0 ? Int(f.first)..<Int(f.last) : nil
        isStale = f.stale != 0
        let isInside = y >= 0 && y + height <= frame.height, isWhole = !isStale && visibleRows?.count == height
        let now = isInside && isWhole ? frame.colors(at: bare.map { (x + $0.x, y + $0.y) }) : []
        // The same new colour everywhere, not a picture passing behind it.
        let isEven = now.first.map { first in now.allSatisfy { $0.distance(to: first) <= 3 } } ?? true
        let was = selection
        selection = isInside && (!isWhole || !isEven) ? TextSelection(source, width, height, background, foreground, color, frame, x, y) : nil
        // While the mouse is moving one frame can be hard to tell: keep what it was for a moment.
        if selection == nil, was != nil, isInside, !isWhole || !isEven, f.visible != 0, unclearFrames < 5 {
            unclearFrames += 1
            selection = was
        } else {
            unclearFrames = 0
        }
        if selection != was { selectedImage = nil }
        if selection != nil { visibleRows = 0..<height; isStale = false }
        missedFrames = visibleRows != nil ? 0 : missedFrames + 1
        if selection == nil, isWhole, isEven, bare.count > 3, let first = now.first, first.distance(to: ground) > 3 { ground = first; needsColor = true }
    }

    /// What to show now: the translation, selected as far as the original is.
    var shownImage: CGImage? {
        guard let selection, let image else { return image }
        if selectedImage == nil {
            selectedImage = selection.drawn(on: image, ground: ground, color: color, lines: block.lines.map { $0.offsetBy(dx: -originalX, dy: -originalY) })
        }
        return selectedImage ?? image
    }

    /// Only the original text, without the spare room around it.
    var textRect: CGRect { block.rect.offsetBy(dx: shift, dy: CGFloat(y) - originalY) }
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// Finds where part of a sentence ended up in its translation.
enum SpanFinder {
    static func find(_ part: String, in whole: String, avoiding taken: [NSRange]) -> NSRange? {
        let text = whole as NSString
        let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).subtracting(CharacterSet(charactersIn: "@#")))
        guard !trimmed.isEmpty else { return nil }
        func isFree(_ r: NSRange) -> Bool { !taken.contains { NSIntersectionRange($0, r).length > 0 } }
        let exact = text.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive])
        if exact.location != NSNotFound, isFree(exact) { return exact }

        // Translated alone it often comes out slightly different: take the words most like it.
        func stem(_ s: String) -> String { String(s.lowercased().prefix(5)) }
        var words: [(NSRange, String)] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byWords) { word, range, _, _ in
            if let word { words.append((range, stem(word))) }
        }
        var wanted: [String] = []
        (trimmed as NSString).enumerateSubstrings(in: NSRange(location: 0, length: (trimmed as NSString).length), options: .byWords) { word, _, _, _ in
            if let word { wanted.append(stem(word)) }
        }
        guard !wanted.isEmpty, !words.isEmpty else { return nil }
        let small: Set = ["the", "a", "an", "to", "of", "in", "is", "it", "and", "not", "be", "for"]
        func value(_ s: String) -> Double { small.contains(s) ? 0.3 : 1 }
        let need = wanted.map(value).reduce(0, +)
        var best: (Double, NSRange)?
        for from in words.indices {
            for to in from..<min(words.count, from + wanted.count + 2) {
                var left = wanted, hit = 0.0, size = 0.0
                for (_, word) in words[from...to] {
                    size += value(word)
                    if let i = left.firstIndex(of: word) { left.remove(at: i); hit += value(word) }
                }
                let score = 2 * hit / (need + size), range = NSUnionRange(words[from].0, words[to].0)
                if score > (best?.0 ?? 0.55), isFree(range) { best = (score, range) }
            }
        }
        return best?.1
    }
}

private extension TextPiece {
    var highlight: TextStyle.Highlight? { if case .words(_, let style, _) = content { style.highlight } else { nil } }
}
