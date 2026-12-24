import AppKit
import CoreText

/// One translated piece of text, tied to the original pixels it replaces.
final class TextPatch: @unchecked Sendable {
    var id = 0
    let text: String
    let source: [UInt8]          // original luma, used to find it in each new frame
    let background: UInt8
    let width: Int, height: Int
    let x: Int
    var y: Int                   // keeps moving while scrolled out of view
    var visibleRows: Range<Int>?
    var missedFrames = 0
    /// The letters are still there, but what is behind them changed.
    var isStale = false
    var isDrawing = false
    /// Patches this one takes the place of once it is drawn.
    var replaces: [Int] = []
    var image: CGImage?
    /// The rows it was read from, to be read again once this is gone.
    let rowHashes: [UInt64]

    let block: ScreenTextBlock
    /// Where it was when it was read.
    let originalY: CGFloat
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
    private let anchor: Anchor
    private var font: FontMatcher.Match
    private var spanWeights: [NSFont.Weight] = []
    /// The line under or through every style, in the same order as the weights.
    private var rules: [RuleBox?] = []
    private let baseline: CGFloat, inkLeft: CGFloat, inkRight: CGFloat   // inside the patch
    /// How much further in the first line starts than the others.
    private let indent: CGFloat
    private let color: PixelColor
    /// It stands inside a button or tag.
    private let isBoxed: Bool
    /// Another text of the same line follows it.
    private let isBeside: Bool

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

    init?(block: ScreenTextBlock, frame: CapturedFrame, matchColors: Bool) {
        let block = Self.withoutCard(block, frame)
        let screen = CGRect(x: 0, y: 0, width: frame.width, height: frame.height).intersection(block.limits).integral
        // A highlight reaches further than its letters.
        let highlights = block.pieces.flatMap { piece -> [CGRect] in
            guard case .words(_, let own, let spans) = piece.content else { return [] }
            return ([own] + spans.map(\.style)).compactMap(\.highlight?.rect)
        }
        let tall = block.lines.count == 1 && highlights.isEmpty ? Self.tall(block, frame) : []
        let r = highlights.reduce(tall.reduce(block.rect) { $0.union($1) }.insetBy(dx: -4, dy: -3)) { $0.union($1.insetBy(dx: -2, dy: -2)) }.integral.intersection(screen)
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
        isBeside = block.limits.maxX < CGFloat(frame.width)
        // Up to a border or the edge of the screen all of the space is free. Up to other text it's
        // shared, because that may need to grow too.
        let ref = Int32(frame.luma[Int(core.minY) * frame.width + min(frame.width - 1, x + w)])
        let isOpen = !isInside && (right >= limit || lt_is_border(frame.luma, fw, Int32(x + w) + right, Int32(core.minY), Int32(core.maxY), ref) != 0)
        if count > 1 {
            let rest = block.lines.dropFirst()
            let isCentred = rest.contains { abs($0.minX - rest.first!.minX) > block.lineHeight * 0.6 } || abs(block.lines[0].minX - rest.first!.minX) > block.lineHeight * 0.6 && abs(block.lines[0].midX - rest.first!.midX) < block.lineHeight * 0.4
            anchor = isCentred ? .centre : .left
        } else if !highlights.isEmpty && !isInside {
            anchor = .left // a tag stays where it starts
        } else if isInside || isMiddle || !isBeside && left > 2 && left < limit && right < limit && abs(left - right) <= Int32(max(4, lineH / 4)) && isEdge(Int32(x) - 1 - left, x - 1, true) == isEdge(Int32(x + w) + right, x + w, true) {
            anchor = .centre
        } else if Int(right) < lineH && Int(left) > lineH * 3 && w < lineH * 9 {
            anchor = .right
        } else {
            anchor = .left
        }
        let share: Int = isInside ? 74 : 45
        let growLeft = anchor == .left ? 0 : Int(left) * (anchor == .right && isBeside ? 80 : share) / 100
        let growRight = anchor == .right ? 0 : isOpen && anchor == .left ? max(0, Int(right) - lineH / 2) : Int(right) * (anchor == .left ? max(54, share) : share) / 100
        x -= growLeft; w += growLeft + (highlights.isEmpty ? growRight : isOpen ? growRight : max(0, min(Int(right) - lineH * 6 / 10, Int(right) * 9 / 10))) // tags keep their distance
        indent = count > 1 && anchor == .left ? max(0, block.lines[0].minX - blockLeft) : 0

        self.block = block; self.text = block.text
        self.x = x; self.y = y; originalY = CGFloat(y); width = w; height = h
        colorSpace = frame.colorSpace
        useDarkLabel = !matchColors
        color = style.color
        background = block.background.luma
        foreground = style.color.luma

        var luma = [UInt8](repeating: 0, count: w * h)
        for row in 0..<h {
            let from = (y + row) * frame.width + x
            luma.replaceSubrange(row * w..<(row + 1) * w, with: frame.luma[from..<from + w])
        }
        source = luma
        rowHashes = frame.rowHashes(x: x, y: y, width: w, height: h)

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
                let above = isFree(line.minY - reach - 1) ? reach : -1, below = isFree(line.maxY + reach) ? reach : -1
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
            for t in tall { mark(t, matchColors ? block.background.bytes : nil) }
            lt_fill(p.baseAddress, stride, px, py, pw, ph, mask, block.background.bytes, &plain)
        }
        if !matchColors {
            // Settings ▸ "Match the original's colours" off: a dark label with white text.
            for i in 0..<w * h where mask[i] != 0 { plain[i * 4] = 28; plain[i * 4 + 1] = 28; plain[i * 4 + 2] = 28 }
        }
        erased = plain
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
        bare = places.count <= 12 ? places : (0..<12).map { places[$0 * places.count / 12] }
        pictures = block.pieces.map { piece in
            guard case .picture(let rect) = piece.content else { return nil }
            return frame.cgImage(rect.integral)
        }

        let main = ruled.compactMap { $0 }.first { $0.sample == block.sample.rect }
        font = Self.match(block.sample, style.background, block.language, frame, main)
        baseline = block.sample.rect.minY - CGFloat(y) + font.baseline
        inkLeft = (block.lines[0].minX - indent) - CGFloat(x) + (block.sample.rect.minX == block.lines[0].minX ? font.left : 1)
        inkRight = block.lines[0].maxX - CGFloat(x)
        let foot = block.sample.rect.minY + font.baseline - block.lines.min { abs($0.midY - block.sample.rect.midY) < abs($1.midY - block.sample.rect.midY) }!.minY
        for piece in block.pieces {
            guard case .words(let text, let own, let spans) = piece.content else { continue }
            for look in [own] + spans.map(\.style) {
                // Two letters say little about weight.
                let isEnough = look.sample.text.count > 2 && look.sample.rect != block.sample.rect && text.count > 2
                let rule = ruled[spanWeights.count]
                let own = isEnough ? Self.match(look.sample, look.background, block.language, frame, rule).weight : font.weight
                rules.append(rule.map { RuleBox($0, below: CGFloat($0.top) - foot, matchColors ? CGColor(colorSpace: frame.colorSpace, components: [CGFloat($0.color.r) / 255, CGFloat($0.color.g) / 255, CGFloat($0.color.b) / 255, 1])! : CGColor(gray: 1, alpha: 1)) })
                // Bold in the middle of regular text is meant; a shade heavier is a measuring error.
                spanWeights.append(abs(own.rawValue - font.weight.rawValue) >= 0.3 ? own : font.weight)
            }
        }
    }

    /// Where letters stand out of their line: a number in an ad is often larger than the words beside it.
    private static func tall(_ block: ScreenTextBlock, _ frame: CapturedFrame) -> [CGRect] {
        let line = block.lines[0], step = max(4, (line.height * 0.25).rounded()), limit = line.height * 0.7
        guard line.height > 24 else { return [] }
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
            // The bow of a digit can hang over an empty place, so what is beside it counts too.
            return tops.indices.compactMap { i in
                let near = tops[max(0, i - 3)...min(tops.count - 1, i + 3)], top = near.map(\.top).min()!, bottom = near.map(\.bottom).max()!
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
        return FontMatcher.match(text: sample.text, language: language, ink: ink, width: w, height: h)
    }

    /// Labels that belong together (a menu, a sidebar, a list) get one font and
    /// size, so measuring noise never makes one row look different from the next.
    static func harmonise(_ patches: [TextPatch], with shown: [TextPatch]) {
        struct Look: Hashable { var family: FontMatcher.Family, weight: NSFont.Weight, size: CGFloat }
        let all = shown + patches
        let chosen = patches.map { p -> Look? in
            let family = all.filter { q in
                abs(q.inkLeft + CGFloat(q.x) - p.inkLeft - CGFloat(p.x)) <= 4
                    && abs(q.font.size - p.font.size) <= max(1.5, p.font.size * 0.07)
                    && abs(q.font.weight.rawValue - p.font.weight.rawValue) < 0.2
                    && q.color.distance(to: p.color) < 72
            }
            // Longer texts are measured more exactly, so they count for more.
            var votes: [Look: Int] = [:]
            for q in family { votes[Look(family: q.font.family, weight: q.font.weight, size: q.font.size), default: 0] += min(20, q.block.sample.text.count) }
            return votes.max { ($0.value, $0.key.size) < ($1.value, $1.key.size) }?.key
        }
        for (p, look) in zip(patches, chosen) {
            guard let look else { continue }
            let old = p.font.weight
            p.font.family = look.family; p.font.size = look.size; p.font.weight = look.weight
            p.spanWeights = p.spanWeights.map { $0 == old ? look.weight : $0 }
        }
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
    private func compose(_ answers: [String: String?], scale: CGFloat, tracking: CGFloat, padding: CGFloat, isNarrow: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString(), size = font.size * scale
        var weightIndex = 0, lastHighlight: TextStyle.Highlight?
        func attributes(_ style: TextStyle, _ text: String, _ weight: NSFont.Weight, isTag: Bool = false) -> [NSAttributedString.Key: Any] {
            var match = font
            match.weight = weight
            var a: [NSAttributedString.Key: Any] = [
                .font: FontMatcher.font(for: match, text: text, size: size, isNarrow: isNarrow),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): useDarkLabel ? CGColor(gray: 1, alpha: 1) : cgColor(style.color),
            ]
            if tracking != 0 { a[NSAttributedString.Key(kCTKernAttributeName as String)] = tracking * size }
            if let h = style.highlight, !useDarkLabel { a[Self.highlightKey] = HighlightBox(h, cgColor(style.background), isTag) }
            return a
        }
        for (index, piece) in block.pieces.enumerated() {
            switch piece.content {
            case .words(let words, var style, let spans):
                let weights = spanWeights[weightIndex..<weightIndex + spans.count + 1].map { $0 }, lines = rules[weightIndex..<weightIndex + spans.count + 1].map { $0 }
                weightIndex += spans.count + 1
                let text = Self.answer(words, answers) ?? words
                if scale == 1, padding == 1, spans.isEmpty { style = widened(style, NSAttributedString(string: text, attributes: attributes(style, text, weights[0]))) }
                if index > 0 {
                    // Keep the space there was, but always at least a word's.
                    let space = NSMutableAttributedString(string: " ", attributes: attributes(style, text, weights[0]))
                    space.removeAttribute(Self.highlightKey, range: NSRange(location: 0, length: 1))
                    // A tag's own margins count as well.
                    let gap = style.highlight == nil ? piece.gap : piece.gap * padding
                    var room = gap + (style.highlight?.left ?? 0) * padding
                    if case .words = block.pieces[index - 1].content { room += lastHighlight.map { $0.right * padding } ?? 0 }
                    if room > size * 0.7 || room > piece.gap {
                        space.addAttribute(NSAttributedString.Key(kCTKernAttributeName as String), value: max(0, min(room, size * 3) * scale - size * 0.27), range: NSRange(location: 0, length: 1))
                    }
                    result.append(space)
                }
                lastHighlight = spans.last.map(\.style.highlight) ?? style.highlight
                let part = NSMutableAttributedString(string: text, attributes: attributes(style, text, weights[0], isTag: true))
                if let line = lines[0] { part.addAttribute(Self.ruleKey, value: line, range: NSRange(location: 0, length: part.length)) }
                var taken: [NSRange] = []
                for (i, span) in spans.enumerated() {
                    guard let range = SpanFinder.find(Self.answer(span.text, answers) ?? span.text, in: text, avoiding: taken) else { continue }
                    taken.append(range)
                    part.addAttributes(attributes(span.style, text, weights[i + 1]), range: range)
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
                let gap = index > 0 ? min(max(piece.gap, isAfterWord ? size * 0.22 : 1), size) * scale : 0
                let line = block.lines.min { abs($0.midY - rect.midY) < abs($1.midY - rect.midY) }!
                let lineBase = line.minY + (baseline + originalY - block.lines[0].minY)
                let box = PictureBox(rect.width * scale + gap, (lineBase - rect.minY) * scale, max(0, rect.maxY - lineBase) * scale)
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

    /// A button stays as wide as it was, with a shorter word in the middle of it.
    private func widened(_ style: TextStyle, _ text: NSAttributedString) -> TextStyle {
        guard let h = style.highlight else { return style }
        let width = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))
        let extra = (h.rect.width - h.left - h.right - width) / 2
        guard extra > 0 else { return style }
        var style = style
        style.highlight?.left += extra; style.highlight?.right += extra
        return style
    }

    private static func answer(_ text: String, _ answers: [String: String?]) -> String? { answers[text] ?? nil }

    /// Draws the translation where the original stood: same size, same baselines, same fixed edge.
    /// Text that is too long first uses the free lines and space there are, then gets slightly
    /// tighter and smaller, never squeezed, and only at the very end is it cut with an ellipsis.
    func render(_ answers: [String: String?]) -> CGImage? {
        let count = block.lines.count
        let blockLeft = block.rect.minX - CGFloat(x), blockRight = block.rect.maxX - CGFloat(x)
        let middle = (blockLeft + blockRight) / 2, end = CGFloat(width) - 2
        var room: CGFloat
        switch anchor {
        case .left: room = end - inkLeft
        case .centre: room = 2 * min(middle - 2, end - middle)
        case .right: room = inkRight - 2
        }
        guard room > 4 else { return nil }
        // Room for the end of the last tag.
        var lastTag: TextStyle.Highlight?
        if case .words(_, let style, _)? = block.pieces.last?.content, count == 1 { lastTag = style.highlight }
        var firstTag: TextStyle.Highlight?
        if case .words(_, let style, _)? = block.pieces.first?.content, count == 1 { firstTag = style.highlight }
        let pitch = count > 1 ? (block.lines[count - 1].midY - block.lines[0].midY) / CGFloat(count - 1) : 0
        /// From the top of the first line to the lowest place a letter may reach.
        let top = baseline - font.size * 0.9, depth = CGFloat(height) - top

        struct Layout { var lines: [CTLine]; var pitch: CGFloat; var scale: CGFloat; var padding: CGFloat; var fits: Bool }
        func layout(_ scale: CGFloat, _ tracking: CGFloat, _ padding: CGFloat, _ isNarrow: Bool, last isLast: Bool) -> Layout {
            let string = compose(answers, scale: scale, tracking: tracking, padding: padding, isNarrow: isNarrow)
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
                let most = max(count, Int((depth - font.size * scale * 0.25 - font.size * 0.9) / tight) + 1)
                let isBroken = ranges.dropFirst().contains { range in
                    let around = (string.string as NSString).substring(with: NSRange(location: range.location - 1, length: 2))
                    return around.allSatisfy { $0.isLetter && !ScreenReader.isCJK($0) }
                }
                if ranges.count > count, ranges.count <= most, !isBroken, !isBoxed, lastTag == nil, count > 1 || block.lineStart == block.lines[0].minX || anchor == .centre {
                    allowed = ranges.count
                    step = min(max(pitch, tight), (depth - font.size * 0.9 - font.size * scale * 0.25) / CGFloat(allowed - 1))
                } else if count == 1 {
                    ranges = breakLines(setter, total, 1, room)
                }
            }
            let ok = ranges.count <= allowed && fits(setter, ranges, room)
            var lines = ranges.prefix(allowed).map { CTTypesetterCreateLine(setter, $0) }
            if isLast, !ok, let last = ranges.prefix(allowed).last {
                let rest = CTTypesetterCreateLine(setter, CFRange(location: last.location, length: total - last.location))
                var attributes = string.attributes(at: last.location, effectiveRange: nil)
                attributes[Self.pictureKey] = nil
                attributes[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = nil
                let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attributes))
                lines[lines.count - 1] = CTLineCreateTruncatedLine(rest, Double(room - (lines.count == 1 ? indent : 0)), .end, dots) ?? rest
            }
            return Layout(lines: lines, pitch: step, scale: scale, padding: padding, fits: ok)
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
        var steps: [(scale: CGFloat, tracking: CGFloat, padding: CGFloat, isNarrow: Bool)] = highlight != nil
            ? [(1, 0, 1, false), (1, -0.01, 0.9, false), (0.97, -0.01, 0.85, false), (0.94, -0.015, 0.8, false),
               (1, 0, 0.85, true), (0.96, 0, 0.8, true), (0.92, 0, 0.8, true), (0.88, 0, 0.75, true), (0.84, 0, 0.75, true), (0.8, -0.01, 0.7, true), (0.75, -0.01, 0.7, true), (0.7, -0.02, 0.7, true)]
            : [(1, 0, 1, false), (1, -0.015, 1, false), (0.96, -0.015, 1, false), (0.92, -0.02, 1, false), (0.88, -0.02, 1, false),
               (0.96, 0, 1, true), (0.92, 0, 1, true), (0.88, 0, 1, true), (0.84, 0, 1, true), (0.8, -0.01, 1, true), (0.75, -0.01, 1, true), (0.7, -0.02, 1, true)]
        if isBoxed || highlight != nil || count == 1 && text.count < 8 { steps.append((0.62, -0.02, 0.7, true)) }
        // One word can't be cut and still be read.
        if count == 1, block.lineHeight > 24, answers.values.compactMap({ $0 }).count > 0, !compose(answers, scale: 1, tracking: 0, padding: 1, isNarrow: false).string.trimmingCharacters(in: .whitespaces).contains(" ") {
            steps.append((0.62, -0.02, 0.7, true)); steps.append((0.54, -0.02, 0.7, true))
        } else if count == 1, highlight == nil, block.lineHeight > 24 { steps.append((0.64, -0.02, 1, true)) }
        func fitted() -> Layout {
        // A paragraph stays as wide as it was if it can, and only then uses the space beside it.
        if count > 1, anchor == .left {
            let whole = room
            room = min(whole, blockRight - inkLeft + font.size * 1.2)
            let own = layout(1, 0, 1, false, last: false)
            room = whole
            if own.fits { return own }
        }
        var best = layout(1, 0, 1, false, last: false)
        for (i, step) in steps.enumerated().dropFirst() where !best.fits { best = layout(step.scale, step.tracking, step.padding, step.isNarrow, last: i == steps.count - 1) }
        return best
        }
        var best = fitted()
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
                case .left: start = -shift + inkLeft + (i == 0 ? indent : 0) - (ink.isNull || ink.minX > font.size ? 0 : ink.minX)
                case .centre: start = middle - advance / 2
                // Beside another text it only grows to the left when it has to.
                case .right: start = isBeside && advance < inkRight - inkLeft ? inkLeft : inkRight - advance
                }
                // Smaller text is centred where the original line was, not left hanging at its foot.
                let lift = best.lines.count == count ? font.size * (1 - best.scale) * 0.36 : 0
                var base = CGFloat(height) - (baseline - lift + CGFloat(i) * best.pitch).rounded()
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
        var placed = place(best)
        if let hit = obstacle(placed, best.scale) {
            // Once more with less room. If that isn't enough the original stays: better than two texts on top of each other.
            let less = hit - font.size * 0.3 - inkLeft
            guard anchor == .left, less > (blockRight - blockLeft) * 0.5, less < room else { return nil }
            room = less
            best = fitted()
            placed = place(best)
            if obstacle(placed, best.scale) != nil { return nil }
        }


        var pixels = erased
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
            for (line, start, base) in placed {
                drawHighlights(line, c, start, base, best.scale, best.padding)
                drawRules(line, c, start, base, best.scale, through: false)
                c.textPosition = CGPoint(x: start, y: base)
                CTLineDraw(line, c)
                drawRules(line, c, start, base, best.scale, through: true)
                drawPictures(line, c, start, base, best.scale)
            }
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

    private func drawPictures(_ line: CTLine, _ c: CGContext, _ start: CGFloat, _ base: CGFloat, _ scale: CGFloat) {
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            guard let index = (CTRunGetAttributes(run) as NSDictionary)[Self.pictureKey] as? Int, let image = pictures[index],
                  case .picture(let rect) = block.pieces[index].content else { continue }
            var at = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &at)
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil))
            let own = block.lines.min { abs($0.midY - rect.midY) < abs($1.midY - rect.midY) }!
            let foot = rect.maxY - (own.minY + baseline + originalY - block.lines[0].minY)
            // Whole pixels, and only ever scaled evenly, so it stays as sharp as it was.
            c.draw(image, in: CGRect(x: (start + at.x + width - rect.width * scale).rounded(), y: (base - foot * scale).rounded(),
                                     width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded()))
        }
    }

    /// Follows the content under this patch into a new frame.
    func follow(_ frame: CapturedFrame, _ strips: [LTShift]) {
        let f = lt_follow(strips, source, Int32(width), Int32(height), background, foreground,
                          frame.luma, Int32(frame.width), Int32(frame.height), Int32(x), Int32(y))
        y += Int(f.dy)
        visibleRows = f.visible != 0 ? Int(f.first)..<Int(f.last) : nil
        isStale = f.stale != 0
        missedFrames = f.visible != 0 ? 0 : missedFrames + 1
        guard let rows = visibleRows, rows.count == height, bare.count > 3, y >= 0, y + height <= frame.height else { return }
        let now = frame.colors(at: bare.map { (x + $0.x, y + $0.y) })
        // The same new colour everywhere, not a picture passing behind it.
        if let first = now.first, now.allSatisfy({ $0.distance(to: first) <= 3 }), first.distance(to: ground) > 3 { ground = first; needsColor = true }
    }

    /// Only the original text, without the spare room around it.
    var textRect: CGRect { block.rect.offsetBy(dx: 0, dy: CGFloat(y) - originalY) }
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
