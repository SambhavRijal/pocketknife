import CoreGraphics
import Foundation
import Vision

/// One line of text, with the look of every word in it.
struct StyledLine {
    var pieces: [TextPiece]
    var rect: CGRect
    /// Where the whole line starts.
    var start: CGFloat
    var limits: CGRect
    var background: PixelColor
    var sample: (text: String, rect: CGRect)
    /// How wide its characters are, when it has enough of them to tell.
    var em: CGFloat = 0
}

/// Looks at the pixels behind every recognised character. Text recognition only gives letters: it
/// reads an emoji as some odd character and says nothing about colours.
struct LineAnalyser {
    private struct Cell {
        var character: Character
        var x0: CGFloat, x1: CGFloat
        var colors: LTCell
        var isPicture = false
        /// A line between two texts, such as "Home | News".
        var isBar = false
        var background: PixelColor { PixelColor(colors.bg) }
        var color: PixelColor { PixelColor(colors.fg) }
        /// Dots and dashes hold too few pixels to judge their colour.
        var isFaint: Bool { colors.ink * 100 < colors.area * 5 || !character.isLetter && !character.isNumber && !"@#＃＠".contains(character) }
    }
    private struct Run {
        var text: String
        var x0: CGFloat, x1: CGFloat
        var style: TextStyle?          // nil: a picture
        var picture = CGRect.zero
        /// For an icon on a tag: the colour of the tag.
        var ground: PixelColor?
        var gap: CGFloat = 0
        /// The start of something new, not more of the same sentence.
        var startsAnew = false
        /// A border or divider: what stands on its two sides has nothing to do with each other.
        var isBarrier = false
        /// With so much space in front that it is a text of its own, like the next entry of a menu.
        var isApart = false
        /// A time or "(edited)" beside the words: it stays as it is.
        var isOwn = false
        /// The same with nothing behind it: it goes along with the end of the words.
        var isTail = false
    }

    private let frame: CapturedFrame
    private let starts: [CGFloat]
    private let end: CGFloat
    private var rect: CGRect
    private var cells: [Cell] = []
    private var em: CGFloat = 0
    private let across: Int32
    /// Where the letters end: above the line under a link, if there is one.
    private var foot: CGFloat = 0
    private var isCJK = false
    /// Some of it is Chinese, Japanese or Korean, like a name in front of an "@handle".
    private var hasCJK = false
    private var base: PixelColor
    /// The line is the label of a tag or button, whose round ends cut into its box.
    private var isTag: Bool
    /// Where the picture or card ends that it stands on.
    private var around = Surroundings()
    /// Too little of its letters is left inside of a cropped picture.
    private var isCutOff = false
    /// Its first cell is a bullet, which isn't drawn anew.
    private var hasBullet = false

    init(frame: CapturedFrame, line: ReadLine) {
        self.frame = frame
        starts = line.starts; end = line.end
        across = Int32(frame.width * 4)
        self.rect = Self.withoutBorder(line.rect.integral.intersection(CGRect(x: 0, y: 0, width: frame.width, height: frame.height)), frame)
        // Between lines there is only background, so look a little further than the letters.
        let bytes = frame.bgra, own = self.rect, across = across
        let y0 = max(0, Int(own.minY) - 3), y1 = min(frame.height, Int(own.maxY) + 3)
        base = PixelColor(bytes.withUnsafeBufferPointer {
            lt_cell($0.baseAddress, across, Int32(own.minX), Int32(y0), Int32(own.width), Int32(y1 - y0), nil, 0)
        }.bg)
        // Heavy letters can cover more than what is behind them. Right above and below there are none.
        let edges = bytes.withUnsafeBufferPointer { p in
            [y0, y1 - 2].map { PixelColor(lt_cell(p.baseAddress, across, Int32(own.minX), Int32($0), Int32(own.width), 2, nil, 0).bg) }
        }
        if edges[0].distance(to: base) > 60, edges[1].distance(to: edges[0]) < 20, bytes.withUnsafeBufferPointer({ p in
            [y0, y1 - 1].allSatisfy { lt_row_share(p.baseAddress, across, Int32($0), Int32(own.minX), Int32(own.maxX), edges[0].bytes, 24) > 85 }
        }) { base = edges[0] }
        var color = base.bytes
        // Another row of tags can follow after a small gap, so look for the gap.
        let away = stride(from: 0.2, through: 0.6, by: 0.05).map { Int(own.height * $0) }
        isTag = bytes.withUnsafeBufferPointer { p in
            [away.map { Int(own.minY) - $0 }, away.map { Int(own.maxY) + $0 }].allSatisfy { rows in
                rows.contains { $0 < 0 || $0 >= frame.height || lt_row_share(p.baseAddress, across, Int32($0), Int32(own.minX), Int32(own.maxX), color, 24) < 20 }
            }
        }
        var isMarked = false
        if isTag, !frame.grounds.contains(where: { $0.rect.intersects(own) }), let around = Self.colorAround(frame, own, color) {
            isMarked = true
            // A small tag may grow with its text, like any highlight; a button keeps its size.
            color = around.bytes
            base = around
            isTag = false
        }
        // White letters on a tag look like the white page around it.
        if !isMarked { stayInside() }
        foot = self.rect.maxY
        let under = Int(own.maxY - own.height * 0.3)..<Int(own.maxY)
        if own.width > own.height * 2, let row = bytes.withUnsafeBufferPointer({ p in
            under.first { y in
                guard y > 0, y < frame.height, own.minX + own.height < own.maxX else { return false }
                let at = (y * frame.width + Int(own.midX)) * 4, c = [p[at], p[at + 1], p[at + 2]]
                return PixelColor((c[0], c[1], c[2])).distance(to: base) > 90 && lt_row_share(p.baseAddress, across, Int32(y), Int32(own.minX + own.height * 0.3), Int32(own.maxX - own.height * 0.3), c, 30) > 96
            }
        }) { foot = CGFloat(row - 1) }
        let text = line.text
        var index = text.startIndex
        while index < text.endIndex, !isCutOff {
            let next = text.index(after: index)
            if !text[index].isWhitespace, let r = line.box(index..<next), r.width > 0 {
                let x0 = max(self.rect.minX, r.minX.rounded()), x1 = min(self.rect.maxX, r.maxX.rounded())
                // 一 ("one") and ー (a long vowel) look the same, but a vowel never follows a Chinese character.
                // At the end of a name neither is it a dash.
                let isOne = (text[index] == "ー" || "—–-".contains(text[index]) && r.width > self.rect.height * 0.6 && (next == text.endIndex || text[next].isWhitespace)) && cells.last.map { (0x4E00...0x9FFF).contains($0.character.unicodeScalars.first!.value) } == true
                if x1 > x0 { cells.append(Cell(character: isOne ? "一" : text[index], x0: x0, x1: x1, colors: look(x0, x1))) }
            }
            index = next
        }
        // The icon of a badge that follows is no part of this line.
        if line.isShortened, let first = cells.first, first.background.distance(to: base) <= 20 {
            var end = cells.count
            let usual = cells[cells.count / 2].color
            while end > 1, cells[end - 1].background.distance(to: base) > 40 || cells[end - 1].color.distance(to: usual) > 110 { end -= 1 }
            if end < cells.count {
                cells.removeLast(cells.count - end)
                self.rect.size.width = cells[end - 1].x1 - self.rect.minX
            }
        }
        endBeforeBadge()
        let wide = cells.filter { ScreenReader.isCJK($0.character) }.map { $0.x1 - $0.x0 }.sorted()
        isCJK = wide.count * 2 > cells.count
        hasCJK = wide.count * 4 > cells.count
        em = hasCJK ? wide[wide.count / 2] : rect.height * 0.8
        dropHalfLetters()
        leaveIcon()
        leaveBullet()
        fetchBack()
        levelOut()
    }

    /// A picture in a chat is often cropped, and recognition reads a little past its edge.
    private mutating func stayInside() {
        around = Surroundings(rect, base, frame)
        let own = rect
        if let x = around.right, x < own.maxX, x > own.minX + own.height { rect.size.width = x - rect.minX }
        if let x = around.left, x > own.minX, x < own.maxX - own.height { rect.size.width = rect.maxX - x; rect.origin.x = x }
        // With its upper or lower part missing it can't be read, only guessed.
        func isCut(_ y: CGFloat) -> Bool { Surroundings.touches(CGRect(x: own.minX, y: y, width: own.width, height: 1), base, frame) }
        if let y = around.bottom, y < own.maxY + own.height * 0.12, isCut(y - 2) || isCut(y - 1) { isCutOff = true }
        if let y = around.top, y > own.minY - own.height * 0.12, isCut(y) || isCut(y + 1) { isCutOff = true }
        if let y = around.bottom, y < rect.maxY, y > rect.midY { rect.size.height = y - rect.minY }
        if let y = around.top, y > rect.minY, y < rect.midY { rect.size.height = rect.maxY - y; rect.origin.y = y }
    }

    /// The letter at the edge of a cropped picture is only partly there. It goes along with the
    /// rest, but isn't read.
    private mutating func dropHalfLetters() {
        guard hasCJK, cells.count > 4 else { return }
        if let x = around.right, let last = cells.last, last.x1 > x - em * 0.3, last.x1 - last.x0 < em * 0.8 || likeness(last) < 0.5,
           Surroundings.touches(CGRect(x: x - 1, y: rect.minY, width: 1, height: rect.height), base, frame) { cells.removeLast() }
        if let x = around.left, let first = cells.first, first.x0 < x + em * 0.3, first.x1 - first.x0 < em * 0.8 || likeness(first) < 0.5,
           Surroundings.touches(CGRect(x: x, y: rect.minY, width: 1, height: rect.height), base, frame) { cells.removeFirst() }
    }

    /// Its box can begin inside of the round picture or icon in front: then the picture goes on to the left
    /// of it, and there is a gap before the first letter.
    private mutating func leaveIcon() {
        guard hasCJK, cells.count > 2, let first = cells.first, first.background.distance(to: base) <= 20, first.x0 > 6,
              (0...4).allSatisfy({ !isBlank(first.x0 - CGFloat($0)) }) else { return }
        var x = first.x0, from: CGFloat?
        while x < first.x1 + em * 0.3 {
            if isBlank(x) { from = from ?? x } else if let start = from {
                if x - start >= em * 0.2 {
                    guard x < first.x1 - 2 else { return }
                    cells[0].x0 = x; cells[0].colors = look(x, first.x1)
                    rect = CGRect(x: x, y: rect.minY, width: rect.maxX - x, height: rect.height)
                    return
                }
                from = nil
            }
            x += 1
        }
    }

    /// One to three letters in the middle of a disc are somebody's picture, or a logo.
    private var isInCircle: Bool { Self.isInCircle(cells[...], rect, frame) }

    /// The same in front of a name. Where the line only touches its upper or lower half, the disc looks
    /// like letters in its colour on the page, with that colour on both sides of them.
    private func circleInFront(_ cells: [Cell]) -> Int? {
        guard hasCJK || cells.first.map({ ScreenReader.isCJK($0.character) }) == true, cells.count > 3 else { return nil }
        return (1...3).first { n in
            guard cells.count > n + 1, cells[n].x0 - cells[n - 1].x1 > em * 0.3 else { return false }
            let own = cells[..<n]
            if own[0].background.distance(to: base) > 20 { return Self.isInCircle(own, rect, frame) }
            let y = Int(rect.midY), left = Int(own[0].x0) - 2, right = Int(own[n - 1].x1) + 2
            guard left >= 0, right < frame.width else { return false }
            let sides = [left, right].map { x in PixelColor((frame.bgra[(y * frame.width + x) * 4], frame.bgra[(y * frame.width + x) * 4 + 1], frame.bgra[(y * frame.width + x) * 4 + 2])) }
            return sides[0].distance(to: sides[1]) < 30 && sides[0].distance(to: base) > 90
        }
    }

    private static func isInCircle(_ cells: ArraySlice<Cell>, _ rect: CGRect, _ frame: CapturedFrame) -> Bool {
        guard cells.count < 4, let first = cells.first, let last = cells.last, rect.height > 6 else { return false }
        let color = first.background, limit = Int(rect.height * 2.5)
        func isIn(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, y >= 0, x < frame.width, y < frame.height else { return false }
            let at = (y * frame.width + x) * 4
            return PixelColor((frame.bgra[at], frame.bgra[at + 1], frame.bgra[at + 2])).distance(to: color) < 60
        }
        func reach(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int) -> Int? { (0...limit).first { !isIn(x + dx * $0, y + dy * $0) } }
        let y = Int(rect.midY), x = Int((first.x0 + last.x1) / 2), left = Int(first.x0) - 2, right = Int(last.x1) + 2, above = Int(rect.minY) - 2, below = Int(rect.maxY) + 2
        guard let l = reach(left, y, -1, 0), let r = reach(right, y, 1, 0), let t = reach(x, above, 0, -1), let b = reach(x, below, 0, 1), l > 0, r > 0, t > 0, b > 0 else { return false }
        let x0 = left - l, x1 = right + r, y0 = above - t, y1 = below + b, size = (x1 - x0 + y1 - y0) / 2
        guard size > 14, abs((x1 - x0) - (y1 - y0)) * 7 <= size else { return false }
        // Its corners are missing, further in than those of a round button.
        let inset = size / 9
        return [(x0 + inset, y0 + inset), (x1 - inset, y0 + inset), (x0 + inset, y1 - inset), (x1 - inset, y1 - inset)].allSatisfy { !isIn($0.0, $0.1) }
    }

    /// The bullet in front of an entry stays as it is. A faint one can be left of the line's box: then what was
    /// read as the bullet holds the first strokes of the text.
    private mutating func leaveBullet() {
        guard hasCJK, cells.count > 3, let first = cells.first, "・･·•●■◆▶".contains(first.character), first.background.distance(to: base) <= 20 else { return }
        let end = cells[1].x1
        var x = first.x0
        while x < end, isBlank(x) { x += 1 }
        var stop = x
        while stop < end, !isBlank(stop) { stop += 1 }
        var next = stop
        while next < end, isBlank(next) { next += 1 }
        guard x < stop, next < end else { return }
        var box: [Int32] = [0, 0, 0, 0]
        let found = frame.bgra.withUnsafeBufferPointer {
            lt_bounds($0.baseAddress, across, Int32(x), Int32(rect.minY), Int32(stop), Int32(rect.maxY), base.bytes, &box)
        }
        guard found != 0 else { return }
        if CGFloat(box[3] - box[1]) < em * 0.6, stop - x < em * 0.6 {
            // A gap follows it, or it is part of the first letter.
            guard next - stop >= em * 0.2 else { return }
            cells[0].x0 = x; cells[0].x1 = stop; cells[0].colors = look(x, stop)
            cells[1].x0 = next; cells[1].colors = look(next, cells[1].x1)
            hasBullet = true
        } else if CGFloat(box[3] - box[1]) > em * 0.6, x < first.x1 {
            cells.removeFirst()
            cells[0].x0 = x; cells[0].colors = look(x, cells[0].x1)
            rect = CGRect(x: x, y: rect.minY, width: rect.maxX - x, height: rect.height)
        }
    }

    /// On a photo only the part of a line on even ground may have been read. When the letters go on right
    /// beside it, half of the words would be left over: then all of them stay.
    private var isPartInPhoto: Bool {
        guard let first = cells.first, let last = cells.last, rect.height > 6 else { return false }
        let ink = cells[cells.count / 2].color
        guard ink.distance(to: base) > 90 else { return false }
        func shares(_ area: CGRect) -> (ink: Double, base: Double) {
            let a = area.intersection(CGRect(x: 0, y: 0, width: frame.width, height: frame.height)).integral
            guard a.width >= 1, a.height >= 1 else { return (0, 1) }
            var i = 0, b = 0, all = 0
            for y in Int(a.minY)..<min(frame.height, Int(a.maxY)) { for x in Int(a.minX)..<min(frame.width, Int(a.maxX)) {
                let at = (y * frame.width + x) * 4, c = PixelColor((frame.bgra[at], frame.bgra[at + 1], frame.bgra[at + 2]))
                all += 1
                if c.distance(to: ink) < 60 { i += 1 } else if c.distance(to: base) < 40 { b += 1 }
            } }
            return (Double(i) / Double(max(1, all)), Double(b) / Double(max(1, all)))
        }
        let wide = em * 0.7
        guard [CGRect(x: last.x1 + 1, y: rect.minY, width: wide, height: rect.height), CGRect(x: first.x0 - wide - 1, y: rect.minY, width: wide, height: rect.height)].contains(where: { (0.07...0.6).contains(shares($0).ink) }) else { return false }
        let around = shares(rect.insetBy(dx: -em * 3, dy: -rect.height))
        return 1 - around.ink - around.base > 0.15
    }

    /// The last letter of a tag can be given a place on the edge of the next one: it is where its strokes are.
    private mutating func fetchBack() {
        // Or the last letter of a word reaches as far as the next column: it ends at the gap.
        let size = min(em, rect.height)
        for i in cells.indices where hasCJK && cells[i].x1 - cells[i].x0 > size * 2 && ScreenReader.isCJK(cells[i].character) {
            var x = cells[i].x0, gap = 0, hasInk = false
            while x < cells[i].x1, isBlank(x) { x += 1 }
            let start = x
            while x < cells[i].x1, CGFloat(gap) < size * 0.8 {
                if isBlank(x) { gap += 1 } else { gap = 0; hasInk = true }
                x += 1
            }
            guard hasInk, CGFloat(gap) >= size * 0.8, x - CGFloat(gap) - start < size * 1.3, x - CGFloat(gap) - start > size * 0.4 else { continue }
            let end = x - CGFloat(gap) + 1
            while x < cells[i].x1, isBlank(x) { x += 1 }
            if i + 1 < cells.count, x < cells[i].x1, x < cells[i + 1].x1, cells[i].x1 - x < size * 0.5 { cells[i + 1].x0 = x; cells[i + 1].colors = look(x, cells[i + 1].x1) }
            cells[i].x1 = end; cells[i].colors = look(cells[i].x0, end)
        }
        for i in cells.indices.dropFirst() where cells[i].x0 - cells[i - 1].x1 > 4 && !ScreenReader.isCJK(cells[i].character) && cells[i - 1].background.distance(to: base) > 12 {
            let ink = cells[i - 1].color, rows = Int(rect.minY + rect.height * 0.25)..<Int(rect.maxY - rect.height * 0.25)
            func hasInk(_ x: Int) -> Bool {
                x >= 0 && x < frame.width && rows.filter { y in
                    let at = (y * frame.width + x) * 4
                    return PixelColor((frame.bgra[at], frame.bgra[at + 1], frame.bgra[at + 2])).distance(to: ink) < 60
                }.count * 2 > rows.count
            }
            guard !(Int(cells[i].x0)..<Int(cells[i].x1)).contains(where: hasInk) else { continue }
            let strokes = (Int(cells[i - 1].x1)..<Int(cells[i].x0)).filter(hasInk)
            guard let from = strokes.first, let to = strokes.last else { continue }
            cells[i].x0 = CGFloat(max(from - 1, Int(cells[i - 1].x1))); cells[i].x1 = CGFloat(to + 2)
            cells[i].colors = look(cells[i].x0, cells[i].x1)
        }
    }

    /// The edge of a badge can be taken for the last letter of the name in front of it. Unlike a
    /// letter it is filled over the height of the line, and wider than a stroke. Round corners
    /// leave its first columns empty at the top and foot.
    private mutating func endBeforeBadge() {
        guard cells.count > 2, cells.allSatisfy({ $0.background.distance(to: base) <= 20 }) else { return }
        let from = Int(cells[cells.count - 1].x0) - Int(rect.height * 0.5), to = min(frame.width - 1, Int(rect.maxX + rect.height * 0.5))
        let y0 = Int32(rect.minY + rect.height * 0.2), y1 = Int32(rect.maxY - rect.height * 0.2), wide = max(5, Int(rect.height * 0.18))
        var run = 0
        let lower = max(0, Int(cells[0].x1), from)
        for x in lower..<max(lower, to) {
            let i = (Int(rect.midY) * frame.width + x) * 4, c = [frame.bgra[i], frame.bgra[i + 1], frame.bgra[i + 2]]
            let isFilled = PixelColor((c[0], c[1], c[2])).distance(to: base) > 100 && frame.bgra.withUnsafeBufferPointer { lt_column_is($0.baseAddress, across, Int32(x), y0, y1, c, 24) != 0 }
            run = isFilled ? run + 1 : 0
            guard run == wide else { continue }
            let end = CGFloat(x - wide - 2)
            while cells.count > 1, (cells[cells.count - 1].x0 + cells[cells.count - 1].x1) / 2 > end { cells.removeLast() }
            if cells[cells.count - 1].x1 > end { cells[cells.count - 1].x1 = end; cells[cells.count - 1].colors = look(cells[cells.count - 1].x0, end) }
            rect.size.width = min(rect.width, end - rect.minX)
            return
        }
    }

    /// A footnote or a big number in front makes the box of a line much taller than its letters.
    private mutating func levelOut() {
        let own = cells.filter { ScreenReader.isCJK($0.character) }
        guard own.count > 5, em > 12, rect.height > em * 1.5, rect.height < em * 3 else { return }
        let x0 = Int32(own[own.count / 5].x0), x1 = Int32(own[own.count - 1].x1), tall = Int((em * 1.1).rounded())
        let top = Int(rect.minY), rows = Int(rect.height)
        guard x1 > x0, rows > tall else { return }
        let ink = frame.bgra.withUnsafeBufferPointer { p in
            (top..<top + rows).map { 100 - Int(lt_row_share(p.baseAddress, across, Int32($0), x0, x1, base.bytes, 40)) }
        }
        func sum(_ k: Int) -> Int { ink[k..<k + tall].reduce(0, +) }
        guard let best = (0...rows - tall).max(by: { sum($0) < sum($1) }) else { return }
        var a = best, b = best + tall
        // Up to the next empty row, but never into another line.
        while a > 0, best - a < tall / 6, ink[a] > 0 { a -= 1 }
        while b < rows, b - best - tall < tall / 6, ink[b - 1] > 0 { b += 1 }
        rect = CGRect(x: rect.minX, y: rect.minY + CGFloat(a), width: rect.width, height: CGFloat(b - a))
        foot = min(foot, rect.maxY)
        for i in cells.indices { cells[i].colors = look(cells[i].x0, cells[i].x1) }
    }

    /// The outline of a button can be read along with its label. It isn't part of the text.
    private static func withoutBorder(_ r: CGRect, _ frame: CapturedFrame) -> CGRect {
        let across = Int32(frame.width * 4), h = r.height
        guard h > 16, r.width > h, r.minX > 4, r.minY > 5, r.maxX < CGFloat(frame.width) - 4, r.maxY < CGFloat(frame.height) - 5 else { return r }
        return frame.bgra.withUnsafeBufferPointer { p in
            // The empty row just inside of it tells the colour of the button.
            let base = lt_cell(p.baseAddress, across, Int32(r.minX), Int32(r.minY), Int32(r.width), Int32(h), nil, 0).bg
            let color = [base.0, base.1, base.2]
            func filled(_ y: CGFloat) -> Bool { lt_row_share(p.baseAddress, across, Int32(y), Int32(r.minX + h * 0.4), Int32(r.maxX - h * 0.4), color, 40) < 10 }
            func isEmpty(_ y: CGFloat) -> Bool { lt_row_share(p.baseAddress, across, Int32(y), Int32(r.minX + h * 0.4), Int32(r.maxX - h * 0.4), color, 24) > 98 }
            let reach = (h * 0.25).rounded()
            guard let top = stride(from: r.minY + reach, to: r.minY - 5, by: -1).first(where: filled), let bottom = stride(from: r.maxY - reach, to: r.maxY + 5, by: 1).first(where: filled),
                  isEmpty(top + 3), isEmpty(bottom - 3) else { return r }
            // Only a thin line is an outline. Without one that is simply where the tag ends.
            func pixel(_ y: CGFloat) -> PixelColor { let i = (Int(min(CGFloat(frame.height - 1), max(0, y))) * frame.width + Int(r.midX)) * 4; return PixelColor((p[i], p[i + 1], p[i + 2])) }
            guard pixel(top).distance(to: pixel(top - 8)) > 40, pixel(bottom).distance(to: pixel(bottom + 8)) > 40 else { return r }
            // The upper edge runs from corner to corner, so the sides are further out than its ends.
            func isEdge(_ x: CGFloat) -> Bool { let i = (Int(top) * frame.width + Int(x)) * 4; return PixelColor((p[i], p[i + 1], p[i + 2])).distance(to: pixel(top)) < 60 }
            var low = r.midX, high = r.midX
            while low > max(1, r.minX - h), isEdge(low - 1) { low -= 1 }
            while high < min(CGFloat(frame.width) - 2, r.maxX + h), isEdge(high + 1) { high += 1 }
            func isLine(_ x: CGFloat) -> Bool { (x <= low + 1 || x >= high - 1) && lt_column_is(p.baseAddress, across, Int32(x), Int32(r.midY - h * 0.3), Int32(r.midY + h * 0.3), color, 40) == 0 }
            func isClear(_ x: CGFloat) -> Bool { lt_column_is(p.baseAddress, across, Int32(x), Int32(r.midY - h * 0.3), Int32(r.midY + h * 0.3), color, 24) != 0 }
            var x0 = r.minX, x1 = r.maxX
            if let line = stride(from: x0 - 4, to: x0 + h * 0.3, by: 1).first(where: isLine), let clear = stride(from: line, to: line + 8, by: 1).first(where: isClear) { x0 = max(x0, clear + 1) }
            if let line = stride(from: x1 + 3, to: x1 - h * 0.3, by: -1).first(where: isLine), let clear = stride(from: line, to: line - 8, by: -1).first(where: isClear) { x1 = min(x1, clear) }
            let y0 = max(r.minY, top + 3), y1 = min(r.maxY, bottom - 2)
            return x1 - x0 > h && y1 - y0 > h * 0.5 ? CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) : r
        }
    }

    /// What a tag that is hardly wider than its text stands on.
    private static func colorAround(_ frame: CapturedFrame, _ r: CGRect, _ color: [UInt8]) -> PixelColor? {
        let limit = Int(r.height * 1.5), y = Int(r.midY), across = Int32(frame.width * 4)
        return frame.bgra.withUnsafeBufferPointer { p in
            func isIn(_ x: Int) -> Bool { x >= 0 && x < frame.width && lt_column_is(p.baseAddress, across, Int32(x), Int32(y - 1), Int32(y + 2), color, 24) != 0 }
            func pixel(_ x: Int, _ y: Int) -> PixelColor { let i = (y * frame.width + x) * 4; return PixelColor((p[i], p[i + 1], p[i + 2])) }
            var x0 = Int(r.minX), x1 = Int(r.maxX) - 1
            // Its box may already reach past the end.
            while x0 > 0, Int(r.minX) - x0 <= limit, isIn(x0) { x0 -= 1 }
            while x1 < frame.width - 1, x1 - Int(r.maxX) <= limit, isIn(x1) { x1 += 1 }
            guard Int(r.minX) - x0 < limit, x1 - Int(r.maxX) < limit, x0 > 3, x1 < frame.width - 4 else { return nil }
            let left = pixel(x0 - 3, y), right = pixel(x1 + 3, y)
            // The outline of a button isn't what it stands on: past it comes the colour it has inside.
            let inside = PixelColor((color[0], color[1], color[2]))
            // So it does past the next tag of a row, but not above it.
            let x = Int(r.midX), rim = (0..<Int(r.height * 0.6)).map { Int(r.minY) - $0 }.first { $0 > 15 && pixel(x, $0).distance(to: right) < 24 }
            if let rim, x0 > 16, x1 < frame.width - 17, [8, 11, 14].contains(where: {
                pixel(x0 - $0, y).distance(to: inside) < 24 && pixel(x1 + $0, y).distance(to: inside) < 24 && pixel(x, rim - $0).distance(to: inside) < 24
            }) { return nil }
            func share(_ y: CGFloat) -> Int32 { lt_row_share(p.baseAddress, across, Int32(min(CGFloat(frame.height - 1), max(0, y))), Int32(x0), Int32(x1), right.bytes, 24) }
            let away = stride(from: 0.2, through: 0.6, by: 0.05).map { r.height * $0 }
            let up = away.map { share(r.minY - $0) }.max()!, down = away.map { share(r.maxY + $0) }.max()!
            guard left.distance(to: right) < 20 || up > 80, PixelColor((color[0], color[1], color[2])).distance(to: right) > 24, max(up, down) > 50 else { return nil }
            return right
        }
    }

    private func look(_ x0: CGFloat, _ x1: CGFloat) -> LTCell {
        // The outermost rows can already belong to the lines above and below.
        let edge = Int32(rect.height * 0.1)
        let whole = frame.bgra.withUnsafeBufferPointer {
            lt_cell($0.baseAddress, across, Int32(x0), Int32(rect.minY) + edge, Int32(x1 - x0), Int32(rect.height) - edge * 2, base.bytes, Int32(frame.height))
        }
        guard PixelColor(whole.bg).distance(to: base) > 20, rect.height > 10 else { return whole }
        // The rules of a table above and below aren't a tag, when the page shows between them and the letters.
        if frame.bgra.withUnsafeBufferPointer({ p in
            [Int(rect.minY) - 2...Int(rect.minY) + 1, Int(rect.maxY) - 2...Int(rect.maxY) + 1].allSatisfy { $0.contains { y in
                y >= 0 && y < frame.height && lt_row_share(p.baseAddress, across, Int32(y), Int32(x0), Int32(x1), base.bytes, 24) > 99
            } }
        }) {
            let plain = frame.bgra.withUnsafeBufferPointer {
                lt_cell($0.baseAddress, across, Int32(x0), Int32(rect.minY) + edge, Int32(x1 - x0), Int32(rect.height) - edge * 2, nil, 0)
            }
            if PixelColor(plain.bg).distance(to: base) <= 20 { return plain }
        }
        // The same for a single heavy letter: a highlight would leave no empty column beside it.
        if PixelColor(whole.fg).distance(to: base) < 40, frame.bgra.withUnsafeBufferPointer({ p in
            [Int(x0) - 3...Int(x0) + 2, Int(x1) - 3...Int(x1) + 2].contains { $0.contains { x in
                x >= 0 && x < frame.width && lt_column_is(p.baseAddress, across, Int32(x), Int32(max(0, rect.minY - 1)), Int32(min(CGFloat(frame.height), rect.maxY + 1)), base.bytes, 24) != 0
            } }
        }) {
            var turned = whole
            (turned.bg, turned.fg) = (whole.fg, whole.bg)
            turned.ink = whole.area - whole.ink
            return turned
        }
        // A highlight can be lower than its line. What shows above and below isn't part of it.
        let inset = Int32(rect.height * 0.25)
        var inner = frame.bgra.withUnsafeBufferPointer {
            lt_cell($0.baseAddress, across, Int32(x0), Int32(rect.minY) + inset, Int32(x1 - x0), Int32(rect.height) - inset * 2, nil, 0)
        }
        if PixelColor(inner.bg).distance(to: PixelColor(whole.bg)) > 20 { inner = whole }
        return inner
    }

    /// A cell at the end of a highlight can be half in and half out: it belongs where most of it is.
    private func settleEdges(_ cells: inout [Cell]) {
        // The last one of a tag can reach past its end.
        for i in cells.indices where cells[i].background.distance(to: base) > 20 {
            let y0 = Int32(rect.midY - rect.height * 0.15), y1 = Int32(rect.midY + rect.height * 0.15), old = cells[i]
            func isIn(_ x: CGFloat) -> Bool {
                frame.bgra.withUnsafeBufferPointer { lt_column_is($0.baseAddress, across, Int32(x), y0, y1, old.background.bytes, 24) != 0 }
            }
            func isOut(_ x: CGFloat) -> Bool {
                frame.bgra.withUnsafeBufferPointer { lt_column_is($0.baseAddress, across, Int32(x), y0, y1, base.bytes, 24) != 0 }
            }
            // Beyond the end it is empty; white letters on a tag never are for its whole height.
            if isOut(old.x1 - 1), let end = stride(from: old.x1 - 1, to: old.x0, by: -1).first(where: { !isOut($0) }), end > old.x0 + 3,
               stride(from: end, to: max(old.x0, end - 4), by: -1).contains(where: isIn) { cells[i].x1 = end - 1 }
            if isOut(old.x0), let end = stride(from: old.x0, to: cells[i].x1, by: 1).first(where: { !isOut($0) }), end < cells[i].x1 - 3,
               stride(from: end, to: min(cells[i].x1, end + 4), by: 1).contains(where: isIn) { cells[i].x0 = end + 2 }
            if cells[i].x0 != old.x0 || cells[i].x1 != old.x1 {
                cells[i].colors = frame.bgra.withUnsafeBufferPointer {
                    lt_cell($0.baseAddress, across, Int32(cells[i].x0), Int32(rect.minY + rect.height * 0.25), Int32(cells[i].x1 - cells[i].x0), Int32(rect.height * 0.5), nil, 0)
                }
            }
        }
        for i in cells.indices where cells[i].background.distance(to: base) <= 20 {
            for (n, isLeft) in [(i - 1, true), (i + 1, false)] where cells.indices.contains(n) {
                let color = cells[n].background
                guard color.distance(to: base) > 20 else { continue }
                let y0 = Int32(rect.minY + rect.height * 0.25), y1 = Int32(rect.minY + rect.height * 0.75)
                // Dense letters can hide that they are on one.
                func share(_ of: PixelColor) -> Int { frame.bgra.withUnsafeBufferPointer { p in
                    (y0..<y1).map { Int(lt_row_share(p.baseAddress, across, $0, Int32(cells[i].x0), Int32(cells[i].x1), of.bytes, 24)) }.reduce(0, +) / max(1, Int(y1 - y0))
                } }
                if share(color) > 10, share(base) < 10 {
                    let y = Int32(rect.minY + rect.height * 0.25)
                    cells[i].colors = frame.bgra.withUnsafeBufferPointer {
                        lt_cell($0.baseAddress, across, Int32(cells[i].x0), y, Int32(cells[i].x1 - cells[i].x0), Int32(rect.height * 0.5), nil, 0)
                    }
                    cells[i].colors.bg = cells[n].colors.bg
                    cells[i].colors.fg = cells[n].colors.fg
                    break
                }
                func isOut(_ x: CGFloat) -> Bool {
                    frame.bgra.withUnsafeBufferPointer { lt_column_is($0.baseAddress, across, Int32(x), y0, y1, base.bytes, 16) != 0 }
                }
                var edge = isLeft ? cells[i].x0 : cells[i].x1 - 1
                while edge >= cells[i].x0, edge < cells[i].x1, !isOut(edge) { edge += isLeft ? 1 : -1 }
                let inside = isLeft ? edge - cells[i].x0 : cells[i].x1 - 1 - edge
                guard inside > 1, inside < cells[i].x1 - cells[i].x0 else { continue }
                if inside > (cells[i].x1 - cells[i].x0) * 0.5 {
                    if isLeft { cells[i].x1 = edge } else { cells[i].x0 = edge + 1 }
                    cells[i].colors = frame.bgra.withUnsafeBufferPointer {
                        lt_cell($0.baseAddress, across, Int32(cells[i].x0), y0, Int32(cells[i].x1 - cells[i].x0), y1 - y0, nil, 0)
                    }
                    cells[i].colors.bg = cells[n].colors.bg
                    cells[i].colors.fg = cells[n].colors.fg
                } else {
                    if isLeft { cells[i].x0 = edge } else { cells[i].x1 = edge + 1 }
                    cells[i].colors = look(cells[i].x0, cells[i].x1)
                }
                break
            }
        }
    }

    /// How well the pixels show the character. Its box can be a few pixels off, so also try the
    /// ink between the nearest gaps, and without the sliver of a neighbour.
    private func likeness(_ cell: Cell, isExact: Bool = false) -> Double {
        var boxes = [(cell.x0, cell.x1)]
        var run = Run(text: "", x0: cell.x0, x1: cell.x1, style: TextStyle(color: cell.color, background: cell.background, sample: ("", .zero)))
        tighten(&run, from: 0, to: CGFloat(frame.width))
        boxes.append((run.x0, run.x1))
        if isExact { boxes.removeLast() } else { for (dx0, dx1) in [(-2, 0), (2, 0), (0, -2), (0, 2), (-3, -3), (3, 3)] as [(CGFloat, CGFloat)] {
            let k = max(1, (em / 16).rounded())
            boxes.append((max(0, cell.x0 + dx0 * k), min(CGFloat(frame.width), cell.x1 + dx1 * k)))
        } }
        let h = Int(rect.height)
        return boxes.filter { $0.1 - $0.0 > 2 }.map { x0, x1 in
            let w = Int(x1 - x0)
            let ink = frame.ink(x: Int(x0), y: Int(rect.minY), width: w, height: h, background: cell.background, color: cell.color)
            return FontMatcher.likeness(of: cell.character, language: nil, ink: ink, width: w, height: h)
        }.max() ?? 0
    }

    private func isReally(_ cell: Cell) -> Bool {
        guard cell.x1 - cell.x0 > 2, !"#＃@＠".contains(cell.character), cell.colors.ink * 100 > cell.colors.area * 7 else { return true }
        return likeness(cell) > 0.65
    }

    /// What was recognised as one line can be several texts beside each other, like a row of tabs.
    func lines() -> [StyledLine] {
        guard !cells.isEmpty else { return [] }
        var runs = self.runs()
        guard !runs.isEmpty, isReadable else { return [] }
        measureGaps(&runs)
        keepBadge(&runs)
        keepOwn(&runs)
        keepTail(&runs)
        var groups: [ArraySlice<Run>] = [], start = 0
        for i in runs.indices {
            if runs[i].isBarrier {
                groups.append(runs[start..<i]); start = i + 1
            } else if i > start, runs[i].isApart || runs[i].gap > em * 1.5 {
                groups.append(runs[start..<i]); start = i
            }
        }
        groups.append(runs[start...])
        groups.removeAll(where: \.isEmpty)
        func right(_ run: Run) -> CGFloat { run.style == nil ? run.picture.maxX : run.style?.highlight?.rect.maxX ?? run.x1 }
        func left(_ run: Run) -> CGFloat { run.style == nil ? run.picture.minX : run.style?.highlight?.rect.minX ?? run.x0 }
        return groups.compactMap { group in
            guard isText(group.filter { $0.style != nil }) else { return nil }
            // Never over what stands beside it.
            let isAfterBar = group.startIndex > 0 && runs[group.startIndex - 1].isBarrier
            let isBeforeBar = group.endIndex < runs.count && runs[group.endIndex].isBarrier
            // One of several beside each other stays where it starts.
            let low = isAfterBar ? right(runs[group.startIndex - 1]) + 2 : group.startIndex > 0 && !isBeforeBar ? max(0, left(group.first!) - 4) : 0
            let high = group.endIndex < runs.count ? left(runs[group.endIndex]) - (isBeforeBar ? runs[group.endIndex].ground != nil || runs[group.endIndex].style != nil ? em * (runs[group.endIndex].isOwn ? 0.15 : 0.5) : 2 : em * 0.4) : CGFloat(frame.width)
            return line(Array(group), from: low, to: max(min(high, end), right(group.last!)), isFirst: group.startIndex == 0)
        }
    }

    /// A bright badge at the end that is in the reader's letters already stays as it is.
    private func keepBadge(_ runs: inout [Run]) {
        guard let last = runs.last, runs.count > 1, let style = last.style, style.highlight != nil, style.background.distance(to: base) > 150,
              last.text.filter(\.isLetter).count > 3, !last.text.dropFirst().contains(where: { ScreenReader.isCJK($0) }), runs[0].style?.highlight == nil else { return }
        // Its icon can be read as one odd letter in front.
        if let first = last.text.first, ScreenReader.isCJK(first), let cell = cells.first(where: { $0.character == first && $0.x0 >= last.x0 - em * 0.4 }), likeness(cell) > 0.75 { return }
        runs[runs.count - 1].isBarrier = true
        let n = runs.count - 2
        if runs[n].style == nil, runs[n].ground != nil { runs[n].isBarrier = true }
        // The last letter of the name can reach into the badge.
        guard let i = runs.lastIndex(where: { !$0.isBarrier }), runs[i].style != nil else { return }
        let c = style.background.bytes, y0 = Int32(rect.minY + rect.height * 0.3), y1 = Int32(rect.minY + rect.height * 0.7)
        var edge = Int32(min(runs[i].x1, CGFloat(frame.width)))
        frame.bgra.withUnsafeBufferPointer { p in while CGFloat(edge) > runs[i].x0, lt_column_is(p.baseAddress, across, edge - 1, y0, y1, c, 60) != 0 { edge -= 1 } }
        if CGFloat(edge) < runs[i].x1, CGFloat(edge) - 4 > runs[i].x0 { runs[i].x1 = CGFloat(edge) - 4 }
    }

    /// The time beside a name isn't touched, and nor is anything else at either end that has no
    /// letters to translate, looks different and stands apart.
    private func keepOwn(_ runs: inout [Run]) {
        guard hasCJK, runs.count > 1 else { return }
        func isForeign(_ run: Run) -> Bool { run.text.contains { ScreenReader.isCJK($0) && $0.isLetter } }
        guard runs.contains(where: isForeign) else { return }
        for i in runs.indices where runs[i].isOwn { runs[i].isBarrier = true }
        for (i, gap, beside) in [(0, runs[1].gap, 1), (runs.count - 1, runs[runs.count - 1].gap, runs.count - 2)] {
            guard let own = runs[i].style, let other = runs[beside].style, own.highlight == nil, other.highlight == nil, !isForeign(runs[i]), runs[i].text.filter({ $0.isLetter || $0.isNumber }).count > 1,
                  gap > em * 0.8, own.color.distance(to: other.color) > 110 else { continue }
            runs[i].isBarrier = true
        }
    }

    /// With nothing further right in its row, what stays as it is behind the words moves with their end.
    private func keepTail(_ runs: inout [Run]) {
        var first = runs.count
        while first > 0, runs[first - 1].isBarrier, let style = runs[first - 1].style, style.highlight == nil { first -= 1 }
        guard first > 0, first < runs.count, !runs[first - 1].isBarrier, runs[first].gap <= em * 1.5 else { return }
        // A time at the end of its row, as in a list of mails, is a column of its own.
        let isTime = runs[first...].contains { $0.text.contains(":") || $0.text.contains("：") }
        let place = CGRect(x: runs[first].x0, y: rect.minY, width: runs[runs.count - 1].x1 - runs[first].x0, height: rect.height)
        guard let area = Self.tail(place, base, em, isTime: isTime, end: around.right, frame) else { return }
        let gap = max(1, runs[first].gap - 1)
        runs.removeLast(runs.count - first)
        runs.append(Run(text: "", x0: area.minX, x1: area.maxX, style: nil, picture: area, gap: gap, isTail: true))
    }

    /// The pixels of a tail. nil: something else follows it in its row.
    static func tail(_ place: CGRect, _ base: PixelColor, _ em: CGFloat, isTime: Bool, end: CGFloat?, _ frame: CapturedFrame) -> CGRect? {
        let across = Int32(frame.width * 4), end = min(end ?? .infinity, CGFloat(frame.width))
        return frame.bgra.withUnsafeBufferPointer { p in
            func isFree(_ x: CGFloat) -> Bool { x >= CGFloat(frame.width) || lt_column_is(p.baseAddress, across, Int32(x), Int32(place.minY), Int32(place.maxY), base.bytes, 24) != 0 }
            // Its last letter can be only half in its box.
            let last = stride(from: place.maxX, to: place.maxX + em, by: 1).first(where: isFree) ?? place.maxX
            let r = CGRect(x: place.minX - 1, y: place.minY - 2, width: last - place.minX + 2, height: place.height + 4).intersection(CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
            var box = [Int32](repeating: 0, count: 4)
            guard !r.isNull, lt_bounds(p.baseAddress, across, Int32(r.minX), Int32(r.minY), Int32(r.maxX), Int32(r.maxY), base.bytes, &box) != 0 else { return nil }
            let area = CGRect(x: Int(box[0]) - 1, y: Int(box[1]), width: Int(box[2] - box[0]) + 2, height: Int(box[3] - box[1]))
            let next = stride(from: area.maxX, to: area.maxX + em * 4, by: 1).first { $0 >= CGFloat(frame.width) || !isFree($0) }
            if let next { guard !isTime, next >= end - 3 else { return nil } }
            return area
        }
    }

    /// Where a time or "(edited)" is at the start or end of the line, in another colour or smaller
    /// than the words, or well away from them.
    private func ownParts(_ cells: [Cell]) -> [Range<Int>] {
        guard hasCJK, cells.count > 3 else { return [] }
        var parts: [Range<Int>] = [], rest = 0..<cells.count
        func look(_ range: Range<Int>) -> (color: PixelColor, height: CGFloat) {
            let x0 = cells[range.lowerBound].x0, x1 = cells[range.upperBound - 1].x1
            var box = [Int32](repeating: 0, count: 4)
            let found = frame.bgra.withUnsafeBufferPointer { lt_bounds($0.baseAddress, across, Int32(x0), Int32(rect.minY), Int32(x1), Int32(rect.maxY), base.bytes, &box) }
            return (PixelColor(self.look(x0, x1).fg), found != 0 ? CGFloat(box[3] - box[1]) : rect.height)
        }
        func add(_ range: Range<Int>, isTime: Bool, isBare: Bool = false) -> Bool {
            let others = range.lowerBound == rest.lowerBound ? range.upperBound..<rest.upperBound : rest.lowerBound..<range.lowerBound
            guard !others.isEmpty, cells[others].contains(where: { ScreenReader.isCJK($0.character) && $0.character.isLetter }), !cells[range].contains(where: \.isPicture) else { return false }
            if isTime {
                let own = look(range), words = look(others)
                let gap = range.lowerBound == rest.lowerBound ? blank(between: cells[range.upperBound - 1], cells[range.upperBound]) : blank(between: cells[range.lowerBound - 1], cells[range.lowerBound])
                if isBare, gap < em * 0.7 || own.color.distance(to: words.color) < 60 { return false }
                guard gap > em * 0.9 || gap > em * 0.15 && (own.color.distance(to: words.color) > 60 || own.height < em * 0.62) else { return false }
            }
            parts.append(range); rest = others
            return true
        }
        for _ in 0..<2 {
            let text = String(cells[rest].map(\.character)), first = rest.lowerBound
            func at(_ r: Range<String.Index>) -> Range<Int> { first + text.distance(from: text.startIndex, to: r.lowerBound)..<first + text.distance(from: text.startIndex, to: r.upperBound) }
            if let r = text.range(of: "[(（]?edited[)）]?$", options: [.regularExpression, .caseInsensitive]), add(at(r), isTime: false) { continue }
            if let r = text.range(of: "[0-9]{1,2}[:：][0-9]{2}([AaPp][\\p{Latin}\\p{Cyrillic}]{0,2})?$", options: .regularExpression), add(at(r), isTime: true) { continue }
            if let r = text.range(of: "^[0-9]{1,2}[:：][0-9]{2}([AaPp][Mm])?", options: .regularExpression), add(at(r), isTime: true) { continue }
            // Its colon is small and pale, and easily overlooked.
            if let r = text.range(of: "^[0-9]{3,4}(?![0-9.,])", options: .regularExpression), add(at(r), isTime: true, isBare: true) { continue }
            break
        }
        return parts
    }

    // MARK: Runs of the same look

    /// Emoji are found by their pixels first, then by what recognition makes of them: characters
    /// that are too wide, or in a colour of their own.
    private func findPictures() -> [Cell] {
        var cells = cells
        let isCJK = hasCJK
        if isInCircle { return [] }
        let circle = circleInFront(cells) ?? 0
        settleEdges(&cells)
        settleEdges(&cells) // the second letter of a highlight can depend on the first
        // The round end of a tag can be read as a bracket.
        for i in cells.indices.reversed() where "（([「〔【）)]」〕】".contains(cells[i].character) {
            let isEnd = [i - 1, i + 1].contains { cells.indices.contains($0) && cells[$0].background.distance(to: base) > 20 && cells[$0].background.distance(to: cells[i].color) < 40 }
            if isEnd || cells[i].background.distance(to: base) > 20 && likeness(cells[i]) < 0.6 { cells.remove(at: i) }
        }
        // An "@" on a highlight comes out as a number in a circle.
        for i in cells.indices.dropLast() where cells[i].background.distance(to: base) > 20 && cells[i].colors.odd < 0.1
            && cells[i].character.unicodeScalars.first!.properties.generalCategory == .otherNumber && cells[i].color.distance(to: cells[i + 1].color) < 110 {
            cells[i].character = "@"
        }
        // Letters with a shadow all have some of another colour. One picture among them has far more.
        let odds = cells.filter { ScreenReader.isCJK($0.character) }.map { Double($0.colors.odd) }.sorted()
        let shadow = odds.count > 1 ? odds[odds.count / 2] : 0
        let isShaded = shadow > 0.06 && shadow < 0.3 && cells.allSatisfy { $0.color.distance(to: cells[0].color) < 40 && $0.background.distance(to: cells[0].background) < 20 }
        let oddLimit = isShaded ? max(0.15, shadow * 2) : 0.15
        var letters = cells.filter { $0.character.isLetter && Double($0.colors.odd) <= oddLimit }
        // A logo in Latin letters in front of it doesn't say what its text looks like.
        let native = letters.filter { ScreenReader.isCJK($0.character) }
        if native.count > 1 { letters = native }
        let usual = Dictionary(grouping: letters) { [$0.colors.fg.0 >> 5, $0.colors.fg.1 >> 5, $0.colors.fg.2 >> 5] }.max { $0.value.count < $1.value.count }?.value[0].color
        /// Every colour more than one letter is in: links have their own.
        let palette = Dictionary(grouping: cells.filter { $0.character.isLetter && Double($0.colors.odd) <= oddLimit }) { [$0.colors.fg.0 >> 5, $0.colors.fg.1 >> 5, $0.colors.fg.2 >> 5] }
            .values.filter { $0.count > 1 }.map { $0[0].color }
        func isSymbol(_ c: Character) -> Bool {
            c.unicodeScalars.contains { $0.properties.generalCategory == .otherSymbol || $0.properties.generalCategory == .otherNumber } || "※*◎●○■□◆◇★☆←→↑↓♪".contains(c)
        }
        /// How far a colour is from any blend of the usual one with what is behind it.
        func tint(_ cell: Cell, _ usual: PixelColor) -> Double {
            func parts(_ c: PixelColor) -> [Double] { zip(c.bytes, cell.background.bytes).map { Double($0) - Double($1) } }
            let a = parts(usual), b = parts(cell.color), aa = a.map { $0 * $0 }.reduce(0, +)
            let t = aa > 0 ? zip(a, b).map { $0 * $1 }.reduce(0, +) / aa : 0
            return zip(a, b).map { abs($1 - t * $0) }.reduce(0, +)
        }
        /// Another colour, not just a paler one: thin strokes are blended with what is behind them.
        func isOther(_ cell: Cell, _ usual: PixelColor) -> Bool {
            cell.color.distance(to: usual) > 110 && (tint(cell, usual) > 50 || cell.colors.ink * 100 > cell.colors.area * 22)
        }
        /// Full letters show their colour exactly, also when they are small.
        func isForeign(_ cell: Cell) -> Bool {
            isCJK && cell.background.distance(to: base) <= 20 && cell.colors.ink * 100 > cell.colors.area * 60 && (usual.map { cell.color.distance(to: $0) > 40 } ?? false)
        }
        /// A colour that isn't quite the usual one, or a letter from another script.
        func isSuspicious(_ cell: Cell) -> Bool {
            cell.background.distance(to: base) <= 20
                && ((usual.map { tint(cell, $0) >= 20 || cell.color.distance(to: $0) > 40 && cell.colors.ink * 100 > cell.colors.area * 45 } ?? true) || isCJK && !ScreenReader.isCJK(cell.character))
        }
        // An icon in front of a menu entry or a number, such as a page beside "1,234件".
        if cells.count > 2, ScreenReader.isCJK(cells[0].character), blank(between: cells[0], cells[1]) > em * (cells[1].character.isNumber ? 0.3 : 0.38), likeness(cells[0]) < 0.9 {
            cells[0].isPicture = true
        }
        // The same when it looks like a letter, a speech bubble like 口, or like no letter at all.
        if cells.count > 2, !cells[0].isPicture, cells[0].character.isLetter {
            let first = cells[0], isCount = cells[1].character.isNumber && blank(between: first, cells[1]) > em * 0.2
            if cells[1].character.isNumber && "口ロ回".contains(first.character) && likeness(first) < 0.8 || isCount && ("口ロ回田日目凸".contains(first.character) || hasCJK && !ScreenReader.isCJK(first.character) && likeness(first) < 0.9)
                || ScreenReader.isCJK(first.character) && !"ー一".contains(first.character) && rect.height > 20 && blank(between: first, cells[1]) > em * 0.2 && likeness(first) < 0.42 { cells[0].isPicture = true }
        }
        // A page or tag beside a count such as "8,634件" can be read as one more digit.
        if cells.count > 2, !cells[0].isPicture, cells[0].character.isNumber || cells[0].character.isLetter && !ScreenReader.isCJK(cells[0].character), cells[1].character.isNumber,
           cells.contains(where: { ScreenReader.isCJK($0.character) && $0.character.isLetter }), blank(between: cells[0], cells[1]) > rect.height * 0.2, likeness(cells[0]) < 0.75 { cells[0].isPicture = true }
        // One such letter in front of English is the icon of a badge.
        if cells.count > 4, ScreenReader.isCJK(cells[0].character), !cells.dropFirst().contains(where: { ScreenReader.isCJK($0.character) }), likeness(cells[0]) < 0.75 { cells[0].isPicture = true }
        // Or it is much wider than the letters after it, as on a badge.
        if cells.count > 2, isCJK, !cells[0].isPicture, ScreenReader.isCJK(cells[0].character), inkWidth(cells[0]) > em * 1.3, likeness(cells[0]) < 0.6 { cells[0].isPicture = true }
        // A round profile picture before a name: other colours in it, and no letter's shape, unlike the rest.
        if cells.count > 3, rect.height < 40, isCJK, ScreenReader.isCJK(cells[0].character), cells[0].colors.odd > 0.08, blank(between: cells[0], cells[1]) < em * 0.2, evenness < 90, likeness(cells[0]) < 0.55 {
            let rest = cells.dropFirst().filter { $0.character.isLetter && ScreenReader.isCJK($0.character) }
            if rest.count > 2, rest.map({ Double($0.colors.odd) }).sorted()[rest.count / 2] < 0.04, rest.map({ likeness($0) }).sorted()[rest.count / 2] > 0.6 {
                return [] // Where the name begins can't be told, so it stays as it is.
            }
        }
        // A round logo in front can be read as a letter and a bracket that was never opened.
        if cells.count > 3, isCJK, "）)」】".contains(cells[1].character), !"（(「【".contains(cells[0].character), likeness(cells[0]) < 0.6 {
            cells[0].isPicture = true; cells[1].isPicture = true
        }
        // The usual icon for languages.
        if cells.count > 3, ["文A", "文a", "A文", "あA", "Aあ", "図A", "図a", "XA", "玄A"].contains(String(cells[0...1].map(\.character))) {
            cells[0].isPicture = true; cells[1].isPicture = true
        }
        for i in 0..<min(circle, cells.count) { cells[i].isPicture = true }
        for i in cells.indices where !cells[i].isPicture {
            let cell = cells[i], c = cell.colors, width = cell.x1 - cell.x0
            guard c.ink > 0 else { continue }
            if "|｜│丨".contains(cell.character), inkWidth(cell) < em * 0.3 { cells[i].isPicture = true; cells[i].isBar = true; continue }
            // An arrow beside a menu entry is an icon.
            if hasCJK, cells.count > 1, i == 0 && "<>＜＞〈〉‹›∨∧・•●■◆▶".contains(cell.character) || i == cells.count - 1 && "<>＜＞‹›∨∧".contains(cell.character) { cells[i].isPicture = true; continue }
            let differs = usual.map { isOther(cell, $0) } ?? false, isOnBase = cell.background.distance(to: base) <= 20
            let isAlone = (i == 0 || cells[i - 1].color.distance(to: cell.color) > 110) && (i == cells.count - 1 || cells[i + 1].color.distance(to: cell.color) > 110)
            // Beside a highlight or an emoji a cell can hold a sliver of it, so judge its middle.
            let besideHighlight = isOnBase && [i - 1, i + 1].contains { cells.indices.contains($0) && cells[$0].background.distance(to: base) > 20 }
            let besidePicture = c.odd < 0.4 && [i - 1, i + 1].contains { cells.indices.contains($0) && cells[$0].colors.odd > 0.4 }
            let inner = besideHighlight || besidePicture ? look(cell.x0 + (width * 0.25).rounded(), cell.x1 - (width * 0.25).rounded()) : c
            // Thin marks are mostly blended edges, whose colour means nothing.
            if isOnBase, "、。・，．".contains(cell.character), c.odd < 0.5, c.ink * 100 < c.area * 10 { continue }
            cells[i].isPicture = Double(inner.odd) > (isOnBase ? oddLimit : 0.45) || inner.solid > (isOnBase ? 0.06 : 0.15)
                || isCJK && isOnBase && !besideHighlight && width > em * 1.4 && rect.height < em * 2 && inkWidth(cell) > em * 1.3
                || isCJK && isOnBase && !ScreenReader.isCJK(cell.character) && !"@＠MWmw%&—…-".contains(cell.character) && c.ink * 100 > c.area * 12 && inkWidth(cell) > em * 0.85
                || isCJK && isOnBase && "。、，．・".contains(cell.character) && c.ink * 100 > c.area * 25
                || isSymbol(cell.character) && (isCJK || differs || i == 0 && cells.contains { ScreenReader.isCJK($0.character) })
                || isCJK && isOnBase && differs && isAlone && !"#＃@".contains(cell.character) && !cell.isFaint
                || isCJK && isOnBase && differs && isAlone && cell.isFaint && c.ink * 100 > c.area * 12
        }
        // Some come out as a few Latin letters, but those would have gaps between them.
        var start = 0
        while isCJK, start < cells.count {
            var end = start
            while end < cells.count, !ScreenReader.isCJK(cells[end].character), cells[end].character.isLetter || cells[end].character.isNumber,
                  end == start || cells[end].x0 - cells[end - 1].x1 < max(2, em * 0.12) { end += 1 }
            if end - start >= 2 {
                let x0 = Int(cells[start].x0) + 2, x1 = Int(cells[end - 1].x1) - 2
                if CGFloat(x1 - x0) > em * 0.6, !(x0..<x1).contains(where: { isBlank(CGFloat($0)) }) {
                    for i in start..<end { cells[i].isPicture = true }
                }
            }
            start = max(end, start + 1)
        }
        // Or as a few that look like what is there only here and there.
        for isLast in [true, false] where isCJK {
            let own = Array((isLast ? cells.indices.reversed() : Array(cells.indices)).prefix { !ScreenReader.isCJK(cells[$0].character) && !cells[$0].isPicture })
            guard (1...4).contains(own.count), own.count < cells.count, cells[own[0]].background.distance(to: base) <= 20 else { continue }
            if own.map({ likeness(cells[$0]) }).reduce(0, +) / Double(own.count) < 0.6 { for i in own { cells[i].isPicture = true } }
        }
        // Icons and emoji stand at the ends, or beside each other: there, make sure of every letter.
        for (start, step) in [(0, 1), (cells.count - 1, -1)] {
            var i = start
            while cells.indices.contains(i), cells[i].isPicture || isSuspicious(cells[i]) && !isReally(cells[i]) { cells[i].isPicture = true; i += step }
        }
        for step in [1, -1] {
            for i in step > 0 ? Array(cells.indices) : cells.indices.reversed() {
                let n = i - step
                if !cells[i].isPicture, cells.indices.contains(n), cells[n].isPicture, isForeign(cells[i]) || isSuspicious(cells[i]) && !isReally(cells[i]) { cells[i].isPicture = true }
            }
        }
        // "4" or "Q" right beside an emoji, with nothing it could belong to, is one more of them.
        for i in cells.indices where isCJK && !cells[i].isPicture && !ScreenReader.isCJK(cells[i].character) && (cells[i].character.isLetter || cells[i].character.isNumber) {
            let before = i > 0 ? cells[i - 1] : nil, after = i + 1 < cells.count ? cells[i + 1] : nil
            func isPlain(_ c: Cell?) -> Bool { c.map { $0.isPicture || ScreenReader.isCJK($0.character) } ?? true }
            if isPlain(before), isPlain(after), before?.isPicture == true && cells[i].x0 - before!.x1 < em * 0.2 || after?.isPicture == true && after!.x0 - cells[i].x1 < em * 0.2 {
                cells[i].isPicture = true
            }
        }
        // In the colour of the text around it and shaped like its character, it is just that.
        for i in cells.indices where i >= circle && cells[i].isPicture && !cells[i].isBar && (cells[i].character.isLetter || cells[i].character.isNumber) {
            let cell = cells[i]
            guard cell.colors.odd < 0.3 || likeness(cell) > 0.85, cell.colors.solid < 0.03, palette.isEmpty ? isCJK : palette.contains(where: { let d = cell.color.distance(to: $0); return d < 60 || d < 130 && !cell.character.isNumber && tint(cell, $0) < 25 }) else { continue }
            // With letters on both sides there is hardly a doubt.
            let isInside = i > 0 && i < cells.count - 1 && ScreenReader.isCJK(cell.character) && cell.colors.odd < 0.1
                && [i - 1, i + 1].contains { !cells[$0].isPicture && ScreenReader.isCJK(cells[$0].character) }
            // Nor is there an icon in the middle of an English word.
            let isInWord = i > 0 && i < cells.count - 1 && !ScreenReader.isCJK(cell.character) && cell.colors.odd < 0.1
                && [i - 1, i + 1].allSatisfy { !ScreenReader.isCJK(cells[$0].character) && cells[$0].character.isLetter } && blank(between: cells[i - 1], cell) < em * 0.4 && blank(between: cell, cells[i + 1]) < em * 0.4
            if isInWord || cell.character == "ー" || likeness(cell) > (isInside ? 0.3 : cell.character.isNumber ? 0.45 : 0.68) { cells[i].isPicture = false }
        }
        // One character at the end in a colour nothing else is in is an icon, unless it's a perfect letter.
        var icons: Set<CGFloat> = []
        for i in [0, cells.count - 1] where isCJK && cells.count > 2 && ScreenReader.isCJK(cells[i].character) && cells[i].background.distance(to: base) <= 20 {
            let cell = cells[i]
            if !cell.isFaint, cell.character != "ー", !palette.contains(where: { cell.color.distance(to: $0) < 80 || tint(cell, $0) < 25 }), likeness(cell) < 0.85 { cells[i].isPicture = true; icons.insert(cell.x0) }
        }
        // An icon right after a single letter, such as a crown.
        if cells.count == 2, cells.allSatisfy({ ScreenReader.isCJK($0.character) && $0.background.distance(to: base) <= 20 }), cells[1].color.distance(to: cells[0].color) > 110, likeness(cells[1]) < 0.85 {
            cells[1].isPicture = true; icons.insert(cells[1].x0)
        }
        // Or in front of one.
        if cells.count == 2, cells.allSatisfy({ ScreenReader.isCJK($0.character) && $0.background.distance(to: base) <= 20 }), cells[1].color.distance(to: cells[0].color) > 110, likeness(cells[0]) < 0.7, likeness(cells[1]) > 0.7 {
            cells[0].isPicture = true; cells[1].isPicture = false; icons.insert(cells[0].x0)
        }
        // A logo in front, when part of it was taken for letters.
        let logo = cells.prefix { !ScreenReader.isCJK($0.character) || "！".contains($0.character) }.count
        if (1...9).contains(logo), logo < cells.count, cells.prefix(logo).contains(where: { $0.isPicture && !$0.isBar && $0.character.isLetter }), let text = cells[logo...].first(where: { $0.character.isLetter }),
           cells.prefix(logo).contains(where: { $0.color.distance(to: text.color) > 150 }) {
            for i in 0..<logo { cells[i].isPicture = true }
        }
        // Whatever made it look like one: a cell that shows its own character is that character.
        for i in cells.indices.reversed() where cells[i].isPicture && !icons.contains(cells[i].x0) && ScreenReader.isCJK(cells[i].character) && cells[i].character.isLetter
            && (cells[i].colors.odd < 0.4 || cells[i].x1 - cells[i].x0 > min(em, rect.height) * 1.3) {
            if cells[i].character != "ー", cells[i].colors.solid < (cells[i].colors.odd < 0.05 ? 0.25 : 0.12), cells[i].colors.odd < 0.4, likeness(cells[i]) > 0.8 { cells[i].isPicture = false; continue }
            // Or its box holds the character and part of an emoji beside it.
            let cell = cells[i]
            let gaps = stride(from: cell.x0 + 3, to: cell.x1 - 3, by: 1).filter { isBlank($0) }
            for (gap, isFirst) in gaps.map({ ($0, !(i > 0 && cells[i - 1].isPicture)) }) + (i == 0 ? gaps.reversed().map { ($0, false) } : []) {
                var letter = cell, rest = cell
                if isFirst { letter.x1 = gap; rest.x0 = gap + 1 } else { letter.x0 = gap + 1; rest.x1 = gap }
                guard letter.x1 - letter.x0 > min(em, rect.height) * 0.5, look(letter.x0, letter.x1).odd < 0.2,
                      likeness(letter, isExact: true) > (i == 0 && !isFirst && isBlank(gap - 3) ? 0.5 : cell.colors.odd < 0.4 ? 0.62 : 0.7) else { continue }
                letter.isPicture = false
                letter.colors = look(letter.x0, letter.x1)
                cells[i] = letter
                // What is left can be the round end of a tag.
                let n = isFirst ? i + 1 : i - 1
                let isTagEnd = cells.indices.contains(n) && cells[n].background.distance(to: base) > 20
                if inkWidth(rest) > 2, !isTagEnd { cells.insert(rest, at: isFirst ? i + 1 : i) }
                break
            }
        }
        // A number in an ad is often larger and in a colour of its own, and still part of the sentence.
        if hasCJK { for i in cells.indices where cells[i].isPicture && !cells[i].isBar && cells[i].background.distance(to: base) <= 20 && cells[i].colors.odd < (",.".contains(cells[i].character) ? 0.25 : 0.05) && cells[i].colors.solid < 0.03 {
            let cell = cells[i], isBetween = i > 0 && i < cells.count - 1
            if cell.character.isNumber, isBetween, likeness(cell) > 0.7 { cells[i].isPicture = false }
            if ",.".contains(cell.character), isBetween, cells[i - 1].character.isNumber, cells[i + 1].character.isNumber { cells[i].isPicture = false }
        } }
        // Brush lettering looks like no font, but it has the colour of the letters it touches.
        let sure = cells.filter { !$0.isPicture && $0.character.isLetter && ScreenReader.isCJK($0.character) }.count
        if sure > 2 { for i in cells.indices where cells[i].isPicture && cells[i].character.isLetter && ScreenReader.isCJK(cells[i].character) && !icons.contains(cells[i].x0) {
            let cell = cells[i]
            guard cell.background.distance(to: base) <= 20, cell.colors.odd < 0.15, cell.colors.solid < 0.03, cell.x1 - cell.x0 > em * 0.8, let usual, cell.color.distance(to: usual) < 60, tint(cell, usual) < 25,
                  [i - 1, i + 1].contains(where: { cells.indices.contains($0) && !cells[$0].isPicture && blank(between: cells[min(i, $0)], cells[max(i, $0)]) < em * 0.2 }) else { continue }
            cells[i].isPicture = false
        } }
        // An icon has a colour or a place of its own. What stands as close as any letter, as high and in
        // a colour of the text is one of them, also when it was read as another: half a word is never left.
        if cells.count > 2, evenness >= 90 {
            let known = palette + (usual.map { [$0] } ?? [])
            func isLetter(_ i: Int) -> Bool {
                let cell = cells[i], c = cell.character, isMark = Self.marks.contains(c)
                guard cell.isPicture, !cell.isBar, !icons.contains(cell.x0), c.isLetter || c.isNumber || isMark || "/／".contains(c), !"口ロ回田日目凸図文".contains(c) && (ScreenReader.isCJK(c) || isMark || !isCJK) || i > 0 && i < cells.count - 1 || i > 0 && isMark else { return false }
                return cell.background.distance(to: base) <= 20 && cell.colors.odd < 0.12 && cell.colors.solid < 0.03 && known.contains { cell.color.distance(to: $0) < 130 && tint(cell, $0) < 25 }
                    && (isMark || inkWidth(cell) < em * 1.15) && isInRows(cell)
            }
            var at = 0
            while at < cells.count {
                guard isLetter(at) else { at += 1; continue }
                var end = at + 1
                func isNear(_ a: Int, _ b: Int) -> Bool { blank(between: cells[a], cells[b]) < em * (Self.marks.contains(cells[a].character) || Self.marks.contains(cells[b].character) ? 0.7 : "トノリイミシハドー".contains(cells[a].character) || "トノリイミシハド".contains(cells[b].character) ? 0.45 : 0.24) }
                while end < cells.count, isNear(end - 1, end), isLetter(end) { end += 1 }
                func isSure(_ i: Int) -> Bool { cells.indices.contains(i) && !cells[i].isPicture && (cells[i].character.isLetter || cells[i].character.isNumber) }
                if isSure(at - 1) && isNear(at - 1, at) || isSure(end) && isNear(end - 1, end) { for i in at..<end { cells[i].isPicture = false } }
                at = end
            }
        }
        // A link in the middle of a sentence has a colour of its own, and its cells hold a little of the
        // letters beside them. As long as all of a cell is in the colours of this line, it is a letter.
        if isCJK, evenness >= 90, cells.contains(where: \.isPicture) {
            var known = palette + (usual.map { [$0] } ?? [])
            let plain = cells.filter { $0.colors.odd < 0.05 && $0.colors.solid < 0.01 && $0.background.distance(to: base) <= 20 && ($0.character.isLetter || $0.character.isNumber) }
            for cell in plain where known.count < 6 && !known.contains(where: { $0.distance(to: cell.color) < 40 }) && plain.filter({ $0.color.distance(to: cell.color) < 40 }).count > 1 { known.append(cell.color) }
            let isLong = cells.count >= 10, own = cells
            for i in cells.indices where cells[i].isPicture && !cells[i].isBar {
                let cell = cells[i], c = cell.character, isMark = Self.marks.contains(c) || "［］[]．，・%％".contains(c)
                guard c.isLetter || c.isNumber || isMark, cell.background.distance(to: base) <= 20, cell.colors.solid < 0.03, inkWidth(cell) < em * (isLong && !isMark ? 2.3 : 1.2) else { continue }
                let near = [i - 1, i + 1].map { own.indices.contains($0) && blank(between: own[min(i, $0)], own[max(i, $0)]) < em * (isMark || Self.marks.contains(own[$0].character) ? 0.8 : 0.3) }
                let isAtEnd = i == 0 || i == cells.count - 1
                guard isAtEnd ? (isLong || isMark) && near.contains(true) && (i > 0 || isMark || cells.count > 19 && isInRows(cell, slack: 0.15)) : near[0] && near[1] || isLong && near.contains(true) else { continue }
                if isIn(isMark && likeness(cell) > 0.55 ? known + [cell.color] : known, cell), isInRows(cell, slack: 0.35) { cells[i].isPicture = false }
            }
        }
        // "NEW" on a tag after a Japanese headline: with one letter of it unsure, all of it stays.
        if isCJK {
            var at = 0
            while at < cells.count {
                func isLatin(_ i: Int) -> Bool { let c = cells[i].character; return !ScreenReader.isCJK(c) && c.isLetter || "()（）".contains(c) }
                var end = at
                while end < cells.count, isLatin(end), end == at || blank(between: cells[end - 1], cells[end]) < em * 0.4 { end += 1 }
                if (2...7).contains(end - at), let usual, cells[at..<end].contains(where: { $0.isPicture && $0.character.isLetter || "()（）".contains($0.character) }), cells[at..<end].contains(where: \.character.isLetter), cells[at..<end].filter({ tint($0, usual) > 60 || $0.background.distance(to: base) > 60 }).count * 2 > end - at {
                    for i in at..<end { cells[i].isPicture = true }
                    // Its round ends belong to it, and a letter of it that wasn't read.
                    let from = at > 0 ? cells[at - 1].x1 : max(0, cells[at].x0 - em), to = end < cells.count ? cells[end].x0 : cells[end - 1].x1 + em
                    while cells[at].x0 > from, !isBlank(cells[at].x0 - 1) { cells[at].x0 -= 1 }
                    while cells[end - 1].x1 < to, !isBlank(cells[end - 1].x1) { cells[end - 1].x1 += 1 }
                }
                at = max(end, at + 1)
            }
        }
        // Large lettering on a banner with a letter that couldn't be made sure of: half a word is never left.
        if isCJK, em > 28, cells.count <= 12, cells.indices.contains(where: { i in
            let cell = cells[i]
            guard cell.isPicture, !cell.isBar, !icons.contains(cell.x0), cell.character.isLetter, ScreenReader.isCJK(cell.character), !"口ロ回田日目凸図文".contains(cell.character), cell.colors.odd > 0.1, cell.colors.odd < 0.35,
                  cell.background.distance(to: base) <= 20, let usual, cell.color.distance(to: usual) < 40, inkWidth(cell) < em * 1.15 else { return false }
            return [i - 1, i + 1].contains { cells.indices.contains($0) && !cells[$0].isPicture && ScreenReader.isCJK(cells[$0].character) && blank(between: cells[min(i, $0)], cells[max(i, $0)]) < em * 0.3 }
        }) { return [] }
        // Several letters where there clearly is something else: this line was misread as a whole.
        // In an ad or a photo half a translation is worse than none.
        if evenness < 90, cells.indices.dropFirst().contains(where: { cells[$0].isPicture && !cells[$0].isBar && cells[$0].character.isLetter && ScreenReader.isCJK(cells[$0].character) }) { return [] }
        let wrong = cells.filter { $0.isPicture && $0.character.isLetter && $0.character != "ー" && ScreenReader.isCJK($0.character) && $0.colors.odd < 0.25 && $0.colors.solid < 0.03 }
        if wrong.count > 2, wrong.filter({ likeness($0) < 0.2 }).count > 2 { return [] }
        // No number begins with a nought that stands apart.
        if cells.count > 2, !cells[0].isPicture, "0０OＯ○".contains(cells[0].character), cells[1].character.isNumber, blank(between: cells[0], cells[1]) > rect.height * 0.15,
           !cells.contains(where: { ":：/".contains($0.character) }), cells.contains(where: { ScreenReader.isCJK($0.character) }) { cells[0].isPicture = true; cells[0].character = "■" }
        // Nor does a single letter stand before a number, right after an icon: it is the rest of it.
        if isCJK, cells.count > 4, cells[0].isPicture, !cells[0].isBar, !cells[1].isPicture, cells[1].character.isLetter, !ScreenReader.isCJK(cells[1].character), cells[2].character.isNumber, blank(between: cells[0], cells[1]) < em * 0.3, likeness(cells[1]) < 0.75 { cells[1].isPicture = true }
        // The edge of an icon in front can be read as a bar.
        if cells.count > 3, cells[0].isPicture, !cells[0].isBar, "|｜│丨".contains(cells[1].character), !cells[1].isPicture { cells[1].isPicture = true }
        // Nor is "1億2259万" ever taken apart: its first digits would be left over beside another number.
        var from = 0
        while isCJK, from < cells.count {
            var end = from
            while end < cells.count, cells[end].character.isNumber && !ScreenReader.isCJK(cells[end].character) || "万億兆".contains(cells[end].character) || end > from && ",.".contains(cells[end].character) { end += 1 }
            let run = from..<end
            from = max(end, from + 1)
            guard run.count > 2, run.contains(where: { "万億兆".contains(cells[$0].character) }), run.contains(where: { cells[$0].isPicture }), run.contains(where: { !cells[$0].isPicture }) else { continue }
            guard run.allSatisfy({ !cells[$0].isBar && cells[$0].background.distance(to: base) <= 20 && cells[$0].colors.odd < 0.4 }) else { return [] }
            for i in run { cells[i].isPicture = false }
        }
        // Half a price is worse than none: a label is translated with its whole number or stays as it is.
        var digit = 0
        // Nor is a date like "12/31" ever cut in two by a picture.
        for i in cells.indices.dropFirst().dropLast() where "/／:：".contains(cells[i].character) && cells[i - 1].character.isNumber && cells[i + 1].character.isNumber {
            let isPicture = Set([i - 1, i, i + 1].map { cells[$0].isPicture })
            if isPicture.count > 1 { return [] }
        }
        if let i = cells.indices.dropFirst().last(where: { "/／".contains(cells[$0].character) }), cells[i - 1].character.isNumber, !cells[i].isPicture, i == cells.count - 1 || cells[i + 1].isPicture { return [] }
        if cells.contains(where: { ScreenReader.isCJK($0.character) }), isPartInPhoto { return [] }
        // Two letters read as one, with sure ones beside them: the same.
        if isCJK, cells.count > 2, cells.count <= 6, cells.indices.contains(where: { i in
            let cell = cells[i]
            guard cell.isPicture, !cell.isBar, cell.character.isLetter, ScreenReader.isCJK(cell.character), cell.colors.odd < 0.1, cell.colors.solid < 0.1, inkWidth(cell) > em * 1.3, inkWidth(cell) < em * 2.6,
                  cell.background.distance(to: base) <= 20, let usual, cell.color.distance(to: usual) < 60 else { return false }
            return [i - 1, i + 1].contains { cells.indices.contains($0) && !cells[$0].isPicture && ScreenReader.isCJK(cells[$0].character) && blank(between: cells[min(i, $0)], cells[max(i, $0)]) < em * 0.3 }
        }) { return [] }
        // No digit is as wide as it is high: this one is an icon.
        if cells.count > 3, !cells[0].isPicture, cells[0].character.isNumber, !ScreenReader.isCJK(cells[0].character), ScreenReader.isCJK(cells[1].character), inkWidth(cells[0]) > rect.height * 0.8, likeness(cells[0]) < 0.75 { cells[0].isPicture = true; cells[0].character = "■" }
        // A letter that couldn't be made sure of right in the middle of a few words: all of them stay.
        if isCJK, cells.count <= 14 {
            func isWord(_ i: Int) -> Bool { cells[i].character.isLetter && ScreenReader.isCJK(cells[i].character) }
            var at = 1
            while at < cells.count - 1 {
                guard cells[at].isPicture, !cells[at].isBar, isWord(at) else { at += 1; continue }
                var end = at + 1
                while end < cells.count, cells[end].isPicture, isWord(end), !cells[end].isBar { end += 1 }
                if end < cells.count, end - at < 3, !cells[at - 1].isPicture, isWord(at - 1), !cells[end].isPicture, isWord(end), cells[at..<end].allSatisfy({ ($0.colors.odd < 0.4 || likeness($0) > 0.75) && $0.colors.solid < 0.1 && inkWidth($0) < em * 1.3 }),
                   blank(between: cells[at - 1], cells[at]) < em * 0.45, blank(between: cells[end - 1], cells[end]) < em * 0.45 { return [] }
                at = end
            }
        }
        while cells.count <= 12, digit < cells.count {
            var end = digit
            while end < cells.count, "0123456789".contains(cells[end].character) { end += 1 }
            if end - digit > 1 {
                let number = cells[digit..<end]
                if number.contains(where: \.isPicture), !number.allSatisfy(\.isPicture), cells.contains(where: { $0.background.distance(to: number.first!.background) > 120 }) { return [] }
                if number.contains(where: \.isPicture) { for i in digit..<end { cells[i].isPicture = true } }
            }
            digit = max(end, digit + 1)
        }
        if hasBullet, let first = cells.first, "・･·•●■◆▶".contains(first.character) { cells[0].isPicture = true }
        for i in 0..<min(circle, cells.count) { cells[i].isPicture = true }
        return cells
    }

    /// The widest empty stretch from the middle of one character to that of the next.
    private func blank(between a: Cell, _ b: Cell) -> CGFloat {
        var most: CGFloat = 0, now: CGFloat = 0, x = ((a.x0 + a.x1) / 2).rounded()
        while x < (b.x0 + b.x1) / 2 {
            now = isBlank(x) ? now + 1 : 0
            most = max(most, now)
            x += 1
        }
        return most
    }

    private static let marks = "「」『』【】〈〉《》〔〕（）()、。"
    /// Nothing in it but these colours, or paler ones on their way to the page's.
    private func isIn(_ colors: [PixelColor], _ cell: Cell) -> Bool {
        let from = base.bytes.map(Double.init), ways = colors.map { c in zip(c.bytes, from).map { Double($0) - $1 } }
        var ink = 0, other = 0
        frame.bgra.withUnsafeBufferPointer { p in
            for y in max(0, Int(rect.minY))..<min(frame.height, Int(rect.maxY)) { for x in max(0, Int(cell.x0))..<min(frame.width, Int(cell.x1)) {
                let at = y * Int(across) + x * 4
                let own = (0..<3).map { Double(p[at + $0]) - from[$0] }
                guard abs(own[0]) + abs(own[1]) + abs(own[2]) > 60 else { continue }
                ink += 1
                let isKnown = ways.contains { way in
                    let length = way.map { $0 * $0 }.reduce(0, +)
                    guard length > 0 else { return false }
                    let t = zip(own, way).map { $0 * $1 }.reduce(0, +) / length
                    return t > 0 && t < 1.25 && zip(own, way).map { abs($0 - t * $1) }.reduce(0, +) < 40
                }
                if !isKnown { other += 1 }
            } }
        }
        return ink > 0 && other * 100 <= ink * 6
    }

    /// Icons mostly stand out of their line a little.
    private func isInRows(_ cell: Cell, slack share: CGFloat = 0.06) -> Bool {
        func bounds(_ c: Cell) -> (Int32, Int32)? {
            var box = [Int32](repeating: 0, count: 4)
            let reach = rect.height * 0.15
            let found = frame.bgra.withUnsafeBufferPointer { lt_bounds($0.baseAddress, across, Int32(c.x0), Int32(max(0, rect.minY - reach)), Int32(c.x1), Int32(min(CGFloat(frame.height), rect.maxY + reach)), base.bytes, &box) }
            return found != 0 ? (box[1], box[3]) : nil
        }
        guard let own = bounds(cell) else { return false }
        let others = cells.filter { !$0.isPicture && $0.x0 != cell.x0 && ($0.character.isLetter || $0.character.isNumber) }.compactMap(bounds)
        guard let top = others.map(\.0).min(), let foot = others.map(\.1).max() else { return false }
        let slack = Int32(max(1, em * share))
        return own.0 >= top - slack && own.1 <= foot + slack
    }

    /// Where a new column begins: the space in front of it stays empty through the lines above or
    /// below, which have text on both sides of it. Gives the first letter of each and its place.
    private func columns(_ cells: [Cell]) -> [Int: (end: CGFloat, start: CGFloat)] {
        guard hasCJK, cells.count > 3 else { return [:] }
        var found: [Int: (CGFloat, CGFloat)] = [:]
        var x = cells[0].x1, last = cells[cells.count - 1].x0
        last = min(last, CGFloat(frame.width) - em)
        while x < last {
            guard isBlank(x) else { x += 1; continue }
            let x0 = x
            while x < last, isBlank(x) { x += 1 }
            let x1 = x
            guard x1 - x0 > em * 0.42, x < last, isEmptyBeside(x0, x1),
                  var next = cells.indices.dropFirst().min(by: { abs(cells[$0].x0 - x1) < abs(cells[$1].x0 - x1) }) else { continue }
            // Recognition only knows roughly where the letters are, so see which one stands there.
            func fit(_ i: Int) -> Double {
                guard cells.indices.contains(i), i > 0, cells[i].character.isLetter, ScreenReader.isCJK(cells[i].character) else { return 0 }
                var cell = cells[i]
                cell.x0 = x1 - 1; cell.x1 = min(CGFloat(frame.width), x1 + em)
                return likeness(cell)
            }
            let own = fit(next)
            if own < 0.9, let better = [next - 1, next + 1].map({ ($0, fit($0)) }).max(by: { $0.1 < $1.1 }), better.1 > max(0.6, own + 0.04) { next = better.0 }
            // Kana such as こ and と are narrow, and leave as much room between them inside of a word.
            func isKana(_ c: Character) -> Bool { c.unicodeScalars.first.map { (0x3041...0x30FF).contains($0.value) } ?? false }
            if x1 - x0 < em * 0.7, isKana(cells[next - 1].character), isKana(cells[next].character) { continue }
            // Tags in a row have their own way of staying apart.
            if cells[next].background.distance(to: base) > 20 || cells[next - 1].background.distance(to: base) > 20 { continue }
            // After a full stop or bracket there is always some space.
            let before = cells[next - 1].character, after = cells[next].character
            guard after.isLetter || after.isNumber || "「『【（(\"“".contains(after), !"・･·.…".contains(before) else { continue }
            let isStart = starts.contains { abs($0 - x1) < em * 0.2 }
            if "、。，．！？）」』】".contains(before), x1 - x0 < em * (isStart ? 0.55 : 1.1) { continue }
            // An opening bracket brings half a letter of space along.
            if "「『【（(\"“".contains(after), x1 - x0 < em * ("、。，．！？）」』】".contains(before) ? 1.6 : 0.8) { continue }
            found[next] = (x0, x1)
        }
        return found
    }

    private func isEmptyBeside(_ x0: CGFloat, _ x1: CGFloat) -> Bool {
        guard x0 - em * 2.5 > 0, x1 + em * 2.5 < CGFloat(frame.width) else { return false }
        return frame.bgra.withUnsafeBufferPointer { p in
            [rect.maxY + rect.height * 0.2, rect.minY - rect.height * 1.2].contains { y0 in
                let y1 = y0 + rect.height
                guard y0 >= 0, y1 < CGFloat(frame.height) else { return false }
                func isEmpty(_ from: CGFloat, _ to: CGFloat) -> Bool {
                    stride(from: from, to: to, by: 2).allSatisfy { lt_column_is(p.baseAddress, across, Int32($0), Int32(y0), Int32(y1), base.bytes, 24) != 0 }
                }
                // Its lines don't end at exactly the same place.
                var most: CGFloat = 0, now: CGFloat = 0
                for x in stride(from: x0, to: x1, by: 1) {
                    now = lt_column_is(p.baseAddress, across, Int32(x), Int32(y0), Int32(y1), base.bytes, 24) != 0 ? now + 1 : 0
                    most = max(most, now)
                }
                return most > em * 0.42 && !isEmpty(x0 - em * 2.5, x0) && !isEmpty(x1, x1 + em * 2.5)
            }
        }
    }

    /// Icons and logos come out as characters too, but don't look like them.
    private func isText(_ runs: [Run]) -> Bool {
        guard !runs.isEmpty else { return false }
        // Menu and close buttons look exactly like these.
        if runs.count == 1, runs[0].text.count == 1, runs[0].text.unicodeScalars.allSatisfy({ (0x3040...0x30FF).contains($0.value) }) { return false } // the initial of a profile
        if runs.count == 1, runs[0].text.count == 1, "三二一ニミ口ロエ工回田ノメ〆义米来円山へヘくハ八人入ムレし门凸凹".contains(runs[0].text) { return false }
        let all = runs.map(\.text).joined(), marks = cells.filter { ScreenReader.isCJK($0.character) && $0.character.isLetter && !"ー一".contains($0.character) }
        // English with one odd letter in it is English that was misread.
        let latin = all.filter { $0.isLetter && !ScreenReader.isCJK($0) }.count
        if !marks.isEmpty, marks.count * 12 <= latin, !marks.contains(where: { ("\u{3041}"..."\u{309F}").contains($0.character) }) { return false }
        if latin >= 5, !marks.isEmpty, marks.count * 5 <= latin, !marks.contains(where: { likeness($0) > 0.6 }) { return false }
        // Two texts read as one line: the letters are not where they were said to be.
        let roman = cells.filter { $0.character.isLetter && !ScreenReader.isCJK($0.character) && !$0.isPicture }
        if latin >= 5, !marks.isEmpty, all.first.map({ ScreenReader.isCJK($0) }) == true, roman.count >= 5, roman.map({ likeness($0) }).reduce(0, +) / Double(roman.count) < 0.4 { return false }
        // Words found on every other button need less to be believed.
        if runs.count == 1, marks.count > 1, CommonLabels.answer(all, from: "ja", to: "en") != nil, marks.map({ likeness($0) }).reduce(0, +) / Double(marks.count) > 0.35 { return true }
        var isKnown = false
        for run in runs {
            // A long vowel is only a line, which says nothing.
            let own = cells.filter { $0.x0 >= run.x0 - em * 0.3 && $0.x1 <= run.x1 + em * 0.3 && ScreenReader.isCJK($0.character) && $0.character.isLetter && !"ー一".contains($0.character) }
            if own.count > 8 { return true }
            guard !own.isEmpty else { continue }
            isKnown = true
            // Tiny letters are too blurred to compare well.
            if own.map({ likeness($0) }).reduce(0, +) / Double(own.count) > (own.count == 1 && run.text.count == 1 ? 0.72 : rect.height < 15 ? 0.36 : 0.5) { return true }
        }
        return !isKnown
    }

    /// How even the background is, in percent. A page or button is 100, a photo or video far less.
    private var evenness: Int {
        let h = rect.height, x0 = Int32(rect.minX), x1 = Int32(rect.maxX), n = 9
        let shares = frame.bgra.withUnsafeBufferPointer { p in
            // Right above and below the letters, where nothing else is written: one colour, whichever.
            [rect.minY - h * 0.06, rect.minY + 1, rect.maxY - 2, rect.maxY + h * 0.06].compactMap { y -> Int? in
                guard y >= 0, Int(y) < frame.height else { return nil }
                return (0..<n).map { k in
                    let at = (Int(y) * frame.width + Int(x0) + (Int(x1 - x0) - 1) * k / (n - 1)) * 4
                    return Int(lt_row_share(p.baseAddress, across, Int32(y), x0, x1, [p[at], p[at + 1], p[at + 2]], 20))
                }.max()
            }
        }.sorted()
        return shares.isEmpty ? 100 : shares[shares.count / 2]
    }

    /// Photos, videos and drawings are left alone, unless what is written in them is clear.
    private var isReadable: Bool {
        // Narrow, high lettering is an ad's or a poster's: read only roughly, it stays.
        if isCJK, cells.count > 5, rect.height > em * 1.95, clarity < 0.6 { return false }
        // The tiny lettering of a comic or a preview can't be set again in letters anyone could read.
        if em < 11, rect.height < 17, isInDrawing { return false }
        guard rect.height > 10 else { return true }
        let even = evenness
        if even >= 90 {
            // An icon beside a number, such as a heart and a count, is no text either.
            let own = cells.filter { ScreenReader.isCJK($0.character) && $0.character.isLetter }
            let isCount = own.count == 1 && cells.count > 1 && cells.contains { "0123456789".contains($0.character) }
            if isCount, cells.contains(where: { !$0.character.isNumber && !$0.character.isLetter }) || blank(between: cells[cells.count - 2], cells[cells.count - 1]) > em * 0.5 { return clarity > 0.6 }
            return cells.count <= 8 || clarity > 0.3
        }
        return even >= 45 ? clarity > 0.66 : clarity > 0.78 && rect.height >= 30 && cells.count > 3
    }

    /// Several colours all around it that neither the page nor its letters have.
    private var isInDrawing: Bool {
        let area = rect.insetBy(dx: -rect.height * 4, dy: -rect.height * 4).intersection(CGRect(x: 0, y: 0, width: frame.width, height: frame.height)).integral
        var seen: [Int: Int] = [:], all = 0
        for y in stride(from: Int(area.minY), to: Int(area.maxY), by: 2) {
            for x in stride(from: Int(area.minX), to: Int(area.maxX), by: 2) {
                let i = (y * frame.width + x) * 4, c = (0..<3).map { Int(frame.bgra[i + $0]) }
                all += 1
                if c.max()! - c.min()! > 14 { seen[c[0] / 64 * 16 + c[1] / 64 * 4 + c[2] / 64, default: 0] += 1 }
            }
        }
        return seen.values.filter { $0 * 100 > all }.count > 1 && seen.values.reduce(0, +) * 100 > all * 8
    }

    /// How well the letters show what was recognised, from the first few of them.
    private var clarity: Double {
        let own = cells.filter { !$0.isPicture && $0.character.isLetter && ScreenReader.isCJK($0.character) && !"ー一".contains($0.character) }
        let some = own.count <= 8 ? own : stride(from: 0, to: own.count, by: max(1, own.count / 8)).map { own[$0] }
        return some.isEmpty ? 1 : some.map { likeness($0) }.reduce(0, +) / Double(some.count)
    }

    private func inkWidth(_ cell: Cell) -> CGFloat {
        var box = [Int32](repeating: 0, count: 4)
        let found = frame.bgra.withUnsafeBufferPointer {
            lt_bounds($0.baseAddress, across, Int32(cell.x0), Int32(rect.minY), Int32(cell.x1), Int32(rect.maxY), base.bytes, &box)
        }
        return found != 0 ? CGFloat(box[2] - box[0]) : 0
    }

    /// Recognition is a few pixels off at the ends of a run; its letters aren't.
    /// False when there is no gap between it and what is beside it.
    @discardableResult
    private func tighten(_ run: inout Run, from low: CGFloat, to high: CGFloat) -> Bool {
        guard let bg = run.style?.background else { return true }
        func blank(_ x: CGFloat) -> Bool {
            frame.bgra.withUnsafeBufferPointer { lt_column_is($0.baseAddress, across, Int32(x), Int32(y0), Int32(y1), bg.bytes, 40) != 0 }
        }
        let reach = (em * 0.3).rounded(), inset = rect.height * (isTag || bg.distance(to: base) > 20 ? 0.22 : 0.14)
        let y0 = rect.minY + inset, y1 = rect.maxY - inset
        var isClean = true
        if isTag || bg.distance(to: base) > 20 {
            // Its box can reach past the end of the tag. The end is round, so skip a little more.
            func isOutside(_ x: CGFloat) -> Bool {
                frame.bgra.withUnsafeBufferPointer { lt_column_is($0.baseAddress, across, Int32(x), Int32(rect.midY - rect.height * 0.1), Int32(rect.midY + rect.height * 0.1), bg.bytes, 60) == 0
                    && lt_column_is($0.baseAddress, across, Int32(x), Int32(y0), Int32(y1), $0[(Int(rect.midY) * frame.width + Int(x)) * 4..<(Int(rect.midY) * frame.width + Int(x)) * 4 + 3].map { $0 }, 24) != 0 }
            }
            let curve = (rect.height * 0.15).rounded(.up)
            for isLeft in [true, false] {
                var x = isLeft ? run.x0 : run.x1 - 1
                let step: CGFloat = isLeft ? 1 : -1, from = x
                while x > run.x0 - 1, x < run.x1, isOutside(x) { x += step }
                if x == from, !isOutside(from - step), !isOutside(from - step * 2) { continue }
                if let k = (0...Int(curve)).first(where: { let c = x + CGFloat($0) * step; return c > run.x0 && c < run.x1 - 1 && blank(c) }) { x += CGFloat(k) * step } else { continue }
                if isLeft { run.x0 = x } else { run.x1 = x + 1 }
            }
        }
        var x = run.x0
        while x > max(low, run.x0 - reach), !blank(x - 1) { x -= 1 }
        if x > max(low, run.x0 - reach) || x == low { run.x0 = x } else { isClean = false }
        while run.x0 < run.x1 - 1, blank(run.x0) { run.x0 += 1 }
        x = run.x1
        while x < min(high, run.x1 + reach), !blank(x) { x += 1 }
        if x < min(high, run.x1 + reach) || x == high { run.x1 = x } else { isClean = false }
        while run.x1 > run.x0 + 1, blank(run.x1 - 1) { run.x1 -= 1 }
        return isClean
    }

    private func isBlank(_ x: CGFloat) -> Bool {
        guard x >= 0, x < CGFloat(frame.width) else { return true }
        return frame.bgra.withUnsafeBufferPointer { lt_column_is($0.baseAddress, across, Int32(x), Int32(rect.minY), Int32(foot), base.bytes, 24) != 0 }
    }

    private func runs() -> [Run] {
        var runs: [Run] = [], cells = findPictures(), pictures: [Run] = []
        for cell in cells where cell.isPicture {
            if let last = pictures.last, cell.x0 - last.x1 < em * 0.3, !cell.isBar, !last.isBarrier { pictures[pictures.count - 1].x1 = cell.x1 } else {
                pictures.append(Run(text: "", x0: cell.x0, x1: cell.x1, style: nil, isBarrier: cell.isBar))
                // The letters beside it tell, not the icon, which can fill its box.
                if !cell.isBar, let beside = cells.first(where: { !$0.isPicture && ($0.x0 >= cell.x1 - 1 && $0.x0 < cell.x1 + em || $0.x1 <= cell.x0 + 1 && $0.x1 > cell.x0 - em) }),
                   beside.background.distance(to: base) > 20, beside.background.distance(to: cell.background) < 20 { pictures[pictures.count - 1].ground = beside.background }
            }
        }
        for i in pictures.indices {
            let (area, goesOn) = picture(pictures[i])
            pictures[i].picture = area
            if goesOn { pictures[i].isBarrier = true }
            pictures[i].x0 = pictures[i].picture.minX; pictures[i].x1 = pictures[i].picture.maxX
            // What was read into the picture itself isn't text.
            let p = pictures[i]
            // Of a label with only a few letters none may be lost to the icon beside it.
            if cells.count < 6, cells.contains(where: { !$0.isPicture && ScreenReader.isCJK($0.character) && ($0.x0 + $0.x1) / 2 > p.x0 - 1 && ($0.x0 + $0.x1) / 2 < p.x1 + 1 && likeness($0) > 0.4 }) { return [] }
            cells.removeAll { !$0.isPicture && ($0.x0 + $0.x1) / 2 > p.x0 - 1 && ($0.x0 + $0.x1) / 2 < p.x1 + 1 }
        }
        cells.removeAll(where: \.isPicture)
        // Two that touch are one picture.
        for i in pictures.indices.dropFirst().reversed() where pictures[i].x0 - pictures[i - 1].x1 < em * 0.25 && !pictures[i].isBarrier && !pictures[i - 1].isBarrier {
            pictures[i - 1].picture = pictures[i - 1].picture.union(pictures[i].picture)
            pictures[i - 1].x0 = pictures[i - 1].picture.minX; pictures[i - 1].x1 = pictures[i - 1].picture.maxX
            pictures.remove(at: i)
        }
        var next = 0, previous: Cell?
        // In running text a wide space only starts a new sentence.
        var isProse = cells.count > 26 || cells.count > 11 && cells.contains { "、。「」『』！？".contains($0.character) }
        // So does a single one no wider than a character, in a line as long as a headline.
        if !isProse, cells.count > 15 {
            let wide = cells.indices.dropFirst().filter { blank(between: cells[$0 - 1], cells[$0]) > em * 0.9 }
            isProse = wide.count == 1 && blank(between: cells[wide[0] - 1], cells[wide[0]]) < em * 1.75 && wide[0] > 3 && cells.count - wide[0] > 3
        }
        let columns = columns(cells), owns = ownParts(cells)
        for (index, original) in cells.enumerated() {
            var cell = original
            if let column = columns[index] {
                cell.x0 = column.start; cell.x1 = max(cell.x1, min(CGFloat(frame.width), column.start + em * 0.9))
                if let last = runs.last, last.style != nil, last.x1 > column.end + 1 { runs[runs.count - 1].x1 = max(last.x0 + 2, column.end + 1) }
            }
            while next < pictures.count, pictures[next].x0 < cell.x0 {
                runs.append(pictures[next])
                next += 1
            }
            // Recognition is a few pixels off beside an emoji: start where the ink does.
            if let last = runs.last, last.style == nil, cell.background.distance(to: base) <= 20 {
                var x = last.x1
                while x < cell.x1 - 1, isBlank(x) { x += 1 }
                // What ends well before the letter is the last stroke of the icon.
                while x < cell.x0 - em * 0.2 {
                    var end = x
                    while end < cell.x0, !isBlank(end) { end += 1 }
                    guard end < cell.x0 - em * 0.15 else { break }
                    x = end
                    while x < cell.x1 - 1, isBlank(x) { x += 1 }
                }
                cell.x0 = x
            }
            let isHash = cell.character == "#" || cell.character == "＃"
            let own = owns.first { $0.contains(index) }
            if let own, own.lowerBound < index, runs.last?.isOwn == true {
                runs[runs.count - 1].text += String(cell.character); runs[runs.count - 1].x1 = max(runs[runs.count - 1].x1, cell.x1)
                previous = cell
                continue
            }
            let isApart = previous.map { hasCJK && !isProse && !"、。，．！？）」』】…・:：".contains($0.character) && !"・･·…".contains($0.character) && blank(between: $0, cell) > em * (isCJK ? 0.95 : 1.4) || columns[index] != nil } ?? false
            let before = previous
            previous = cell
            // Two tags of one colour, with a little of the page between them.
            let isNextTag = before.map { b in
                cell.background.distance(to: base) > 20 && b.background.distance(to: base) > 20
                    && stride(from: ((b.x0 + b.x1) / 2).rounded(), to: (cell.x0 + cell.x1) / 2, by: 1).contains { isBlank($0) && isPage(above: $0) }
            } ?? false
            if let last = runs.last, let style = last.style, own == nil, !last.isOwn, !(isHash && last.text.count > 1), !isApart, !isNextTag {
                let sameBack = style.background.distance(to: cell.background) <= 20
                let sameInk = cell.isFaint || last.text.count == 1 && !last.text.contains(where: \.isLetter)
                    || style.color.distance(to: cell.color) < 110
                if sameBack && sameInk {
                    // "8,634" is one number, however wide its comma stands.
                    let isOneNumber = cell.character.isNumber && ",.".contains(last.text.last ?? " ") && last.text.dropLast().last?.isNumber == true && cell.x0 - last.x1 < em * 0.45
                    let spaced = !isOneNumber && !isCJK && cell.x0 - last.x1 > em * 0.15 || isCJK && !ScreenReader.isCJK(cell.character) && cell.x0 - last.x1 > em * 0.25 && blank(between: before ?? cell, cell) > em * 0.2
                    runs[runs.count - 1].text += (spaced ? " " : "") + String(cell.character)
                    runs[runs.count - 1].x1 = max(last.x1, cell.x1)
                    if !cell.isFaint, last.text.count < 4 { // settle on a colour from the first real letters
                        runs[runs.count - 1].style?.color = strongest(style, last.text.count == 1 && !last.text.contains(where: \.isLetter), cell)
                    }
                    continue
                }
            }
            let style = TextStyle(color: cell.color, background: cell.background, sample: ("", .zero))
            runs.append(Run(text: String(cell.character), x0: cell.x0, x1: max(cell.x1, cell.x0 + 2), style: style, startsAnew: isHash || isApart || isNextTag || own != nil || runs.last?.isOwn == true, isApart: isApart, isOwn: own != nil))
        }
        runs += pictures[next...]
        // A date or price that goes on in a picture was only half read, so all of it stays.
        for i in runs.indices.dropFirst() where runs[i].style == nil {
            guard let last = runs[i - 1].text.last, last.isNumber || "/／:：".contains(last), runs[i].x0 - runs[i - 1].x1 < em * 1.1 else { continue }
            if !last.isNumber || i + 1 < runs.count && runs[i + 1].text.first?.isNumber == true && runs[i + 1].x0 - runs[i].x1 < em * 0.2 && runs[i].x0 - runs[i - 1].x1 < em * 0.2 { return [] }
        }
        // There is no picture in the middle of a word such as Blu-ray.
        for i in runs.indices.dropFirst().dropLast() where runs[i].style == nil && !runs[i].isBarrier {
            if let a = runs[i - 1].text.last, let b = runs[i + 1].text.first, a.isLetter, b.isLetter, !ScreenReader.isCJK(a), !ScreenReader.isCJK(b),
               runs[i].x0 - runs[i - 1].x1 < em * 0.2, runs[i + 1].x0 - runs[i].x1 < em * 0.2 { return [] }
        }
        // One tag or card whose colour was measured a shade differently from letter to letter.
        for i in runs.indices.dropFirst().reversed() {
            guard let a = runs[i - 1].style, let b = runs[i].style, !runs[i].startsAnew, a.background.distance(to: base) > 20, a.background.distance(to: b.background) <= (a.background.distance(to: base) > 60 ? 40 : 12), runs[i].x0 - runs[i - 1].x1 < em * 0.15,
                  a.color.distance(to: b.color) < 60 || isOnlyPaler(runs[i], a) || isOnlyPaler(runs[i - 1], b) else { continue }
            if a.color.distance(to: a.background) < b.color.distance(to: b.background) { runs[i - 1].style?.color = b.color }
            runs[i - 1].text += runs[i].text; runs[i - 1].x1 = runs[i].x1
            runs.remove(at: i)
        }
        // A badge such as "LIVE" whose first and last letters were measured outside of its colour.
        var tail = runs.count
        while tail > 0, runs[tail - 1].style != nil, !runs[tail - 1].text.isEmpty, runs[tail - 1].text.allSatisfy({ $0.isASCII && $0.isLetter }),
              tail == runs.count || runs[tail].x0 - runs[tail - 1].x1 < em * 0.15 { tail -= 1 }
        if tail > 0, runs.count - tail > 1, runs[tail...].reduce(0, { $0 + $1.text.count }) < 6, let own = runs[tail...].first(where: { $0.style!.background.distance(to: base) > 60 }) {
            var whole = own
            whole.text = runs[tail...].map(\.text).joined(); whole.x0 = runs[tail].x0; whole.x1 = runs[runs.count - 1].x1
            runs.replaceSubrange(tail..., with: [whole])
        }
        for i in runs.indices {
            // An opening bracket at the end is the round edge of the tag behind it.
            if i + 1 < runs.count, runs[i].style != nil, runs[i].text.count > 1, let last = runs[i].text.last, "（([「〔【".contains(last) { runs[i].text.removeLast() }
            tighten(&runs[i], from: i > 0 ? runs[i - 1].x1 : max(0, rect.minX - em * 0.3), to: i + 1 < runs.count ? runs[i + 1].x0 : min(CGFloat(frame.width), rect.maxX + em * 0.3))
            if var style = runs[i].style {
                // The colour of all its letters together is more exact than any one of them.
                let all = look(runs[i].x0, runs[i].x1)
                if PixelColor(all.bg).distance(to: style.background) <= 20 { style.color = PixelColor(all.fg); style.background = PixelColor(all.bg) }
                style.sample = (runs[i].text, CGRect(x: runs[i].x0, y: rect.minY, width: runs[i].x1 - runs[i].x0, height: rect.height))
                if style.background.distance(to: base) > 20 {
                    let h = highlight(runs[i], style.background)
                    // Less than the letters are high is only a part of a badge.
                    // And a "LIVE" or "NEW" after Japanese words says the same in any language: its badge stays as it is.
                    let isPlain = i == runs.count - 1 && style.background.distance(to: base) > 60 && runs[i].text.count < 6 && runs[i].text.allSatisfy { $0.isASCII && $0.isLetter }
                        && runs[..<i].contains { $0.text.contains(where: ScreenReader.isCJK) }
                    if i > 0, isPlain || h.rect.height < rect.height * 0.45, runs[i].text.count < 6 {
                        let (area, _) = picture(runs[i])
                        runs[i] = Run(text: "", x0: area.minX, x1: area.maxX, style: nil, isBarrier: false)
                        runs[i].picture = area
                        continue
                    }
                    style.highlight = h
                    let inside = style.sample.rect.intersection(h.rect.insetBy(dx: 0, dy: min(1, h.rect.height / 4)))
                    if !inside.isNull, inside.height > 5 { style.sample.rect = inside }
                }
                runs[i].style = style
            }
        }
        return runs
    }

    /// A white stroke as high as the line is no gap between two tags: their colour goes on above or below it.
    private func isPage(above x: CGFloat) -> Bool {
        [rect.minY - 2, rect.maxY + 1].allSatisfy { y in
            guard y >= 0, y < CGFloat(frame.height), x >= 0, x < CGFloat(frame.width) else { return true }
            let i = (Int(y) * frame.width + Int(x)) * 4
            return PixelColor((frame.bgra[i], frame.bgra[i + 1], frame.bgra[i + 2])).distance(to: base) <= 24
        }
    }

    private func strongest(_ style: TextStyle, _ replace: Bool, _ cell: Cell) -> PixelColor {
        replace || cell.color.distance(to: cell.background) > style.color.distance(to: style.background) ? cell.color : style.color
    }

    /// The whole emoji, also where it is taller than the letters or wider than its character.
    private func picture(_ run: Run) -> (area: CGRect, goesOn: Bool) {
        if let ground = run.ground {
            let y0 = Int32(rect.minY + rect.height * 0.2), y1 = Int32(rect.maxY - rect.height * 0.2)
            func isEmpty(_ x: CGFloat) -> Bool { frame.bgra.withUnsafeBufferPointer { lt_column_is($0.baseAddress, across, Int32(x), y0, y1, ground.bytes, 24) != 0 } }
            var x0 = ((run.x0 + run.x1) / 2).rounded(), x1 = x0
            // Icons have holes, but no wide ones.
            while x0 > run.x0 - em * 0.3, x0 > 3, !(1...3).allSatisfy({ isEmpty(x0 - CGFloat($0)) }) { x0 -= 1 }
            while x1 < run.x1 + em * 0.3, x1 < CGFloat(frame.width) - 4, !(0...2).allSatisfy({ isEmpty(x1 + CGFloat($0)) }) { x1 += 1 }
            return (CGRect(x: x0, y: rect.minY, width: max(1, x1 - x0), height: rect.height), false)
        }
        let up = (em * 0.18).rounded()
        // It ends at the first empty column, which recognition only knows roughly.
        var x0 = min(run.x0 + em * 0.45, (run.x0 + run.x1) / 2).rounded(), x1 = max(run.x1 - em * 0.45, (run.x0 + run.x1) / 2).rounded()
        while x0 > max(0, run.x0 - em * 0.5), !isBlank(x0 - 1) { x0 -= 1 }
        while x1 < min(CGFloat(frame.width), run.x1 + em * 0.5), !isBlank(x1) { x1 += 1 }
        let y0 = max(0, rect.minY - up), y1 = min(CGFloat(frame.height), rect.maxY + up)
        var box = [Int32](repeating: 0, count: 4)
        let found = frame.bgra.withUnsafeBufferPointer { p in
            lt_bounds(p.baseAddress, across, Int32(x0), Int32(y0), Int32(x1), Int32(y1), base.bytes, &box)
        }
        guard found != 0 else { return (CGRect(x: run.x0, y: rect.minY, width: run.x1 - run.x0, height: rect.height), false) }
        // Something that goes on above and below the line isn't part of the text.
        let goesOn = CGFloat(box[1]) <= y0 && CGFloat(box[3]) >= y1 && y1 - y0 > em && frame.bgra.withUnsafeBufferPointer { p in
            (Int(box[0])..<Int(box[2])).contains { x in
                (Int(y0)..<Int(y1)).allSatisfy { y in
                    let i = (y * frame.width + x) * 4
                    return PixelColor((p[i], p[i + 1], p[i + 2])).distance(to: base) > 24
                }
            }
        }
        return (CGRect(x: Int(box[0]), y: Int(box[1]), width: Int(box[2] - box[0]), height: Int(box[3] - box[1])), goesOn)
    }

    private func highlight(_ run: Run, _ color: PixelColor) -> TextStyle.Highlight {
        frame.bgra.withUnsafeBufferPointer { p in
            let s = p.baseAddress!, c = color.bytes
            let y0 = Int32(rect.minY + rect.height * 0.3), y1 = Int32(rect.minY + rect.height * 0.7)
            var x0 = Int32(run.x0), x1 = Int32(run.x1), top = Int32(rect.midY), bottom = top
            let limit = Int32(em * 2), reach = Int32(em * 0.3)
            // The outermost letter may have been cut into: go on from where it ends.
            func isPage(_ x: Int32) -> Bool { color.distance(to: base) > 24 && lt_column_is(s, across, x, y0, y1, base.bytes, 24) != 0 }
            if x0 > reach, let clear = (0...reach).first(where: { isPage(x0 - 1 - $0) || lt_column_is(s, across, x0 - 1 - $0, y0, y1, c, 24) != 0 }), !isPage(x0 - 1 - clear) { x0 -= clear }
            if x1 + reach < frame.width, let clear = (0...reach).first(where: { isPage(x1 + $0) || lt_column_is(s, across, x1 + $0, y0, y1, c, 24) != 0 }), !isPage(x1 + clear) { x1 += clear }
            while x0 > 0, Int32(run.x0) - x0 < limit, lt_column_is(s, across, x0 - 1, y0, y1, c, 24) != 0 { x0 -= 1 }
            while x1 < frame.width, x1 - Int32(run.x1) < limit, lt_column_is(s, across, x1, y0, y1, c, 24) != 0 { x1 += 1 }
            // Letters hide the middle rows, so walk outwards while the row is still mostly its colour.
            // A stroke as wide as each of its letters, as in 管理, isn't the end of it yet.
            func goesOn(_ y: Int32, _ step: Int32) -> Bool {
                guard y >= 0, y < frame.height else { return false }
                if lt_row_share(s, across, y, x0, x1, c, 24) > 25 { return true }
                return (1...3).contains { k in y + step * k >= 0 && y + step * k < frame.height && lt_row_share(s, across, y + step * k, x0, x1, c, 24) > 60 }
            }
            while top > 0, Int32(rect.minY) - top < limit, goesOn(top - 1, -1) { top -= 1 }
            while bottom < frame.height, bottom - Int32(rect.maxY) < limit, goesOn(bottom, 1) { bottom += 1 }
            // Its last letter was read as far as the next tag: it ends where the page shows for all of its height.
            if color.distance(to: base) > 24, bottom - top > 8 {
                let back = Int32(em * 0.5), middle = (x0 + x1) / 2
                func isOut(_ x: Int32) -> Bool { lt_column_is(s, across, x, top, bottom, base.bytes, 16) != 0 }
                if let end = (max(middle, x1 - back)..<max(middle, x1)).first(where: isOut) { x1 = end }
                if let end = (min(middle, x0)..<min(middle, x0 + back)).last(where: isOut) { x0 = end + 1 }
            }
            // The line can be higher or lower than its tag, with the round corners in its middle: the tag's own middle tells how wide it is.
            let m0 = top + (bottom - top) * 2 / 5, m1 = top + (bottom - top) * 3 / 5
            if bottom - top > 8, m1 > m0 {
                while x0 > 0, Int32(run.x0) - x0 < limit, lt_column_is(s, across, x0 - 1, m0, m1, c, 24) != 0 { x0 -= 1 }
                while x1 < frame.width, x1 - Int32(run.x1) < limit, lt_column_is(s, across, x1, m0, m1, c, 24) != 0 { x1 += 1 }
            }
            // A pale tag is hardly different from the page.
            // Behind an icon it only has round corners at its other end.
            var corner: Int32 = 0, other: Int32 = 0
            let near = Int32(max(12, min(60, color.distance(to: base) / 2)))
            while corner < (bottom - top) / 2, lt_row_share(s, across, top, x0 + corner, x0 + corner + 1, c, near) == 0 { corner += 1 }
            while other < (bottom - top) / 2, lt_row_share(s, across, top, x1 - other - 1, x1 - other, c, near) == 0 { other += 1 }
            if corner == 0, run.x0 - CGFloat(x0) < em * 0.8 { corner = other }
            let k = CGFloat(corner), radius = corner == 0 ? 0 : min(CGFloat(bottom - top) / 2, k + k.squareRoot() + 0.5)
            return .init(left: run.x0 - CGFloat(x0), right: CGFloat(x1) - run.x1, top: rect.minY - CGFloat(top), bottom: CGFloat(bottom) - rect.maxY,
                         radius: radius, rect: CGRect(x: Int(x0), y: Int(top), width: Int(x1 - x0), height: Int(bottom - top)))
        }
    }

    /// From where the search for the end of a button gave up, on to where it really ends.
    private func wholeRow(_ box: CGRect, _ from: CGFloat, _ to: CGFloat) -> CGRect {
        let y0 = Int32(rect.minY + rect.height * 0.15), y1 = Int32(rect.maxY - rect.height * 0.15), color = base.bytes
        var x0 = box.minX, x1 = box.maxX
        frame.bgra.withUnsafeBufferPointer { p in
            func isClear(_ x: CGFloat) -> Bool { x >= 0 && x < CGFloat(frame.width) && lt_column_is(p.baseAddress, across, Int32(x), y0, y1, color, 24) != 0 }
            if x1 - to >= em * 2 - 2 { while isClear(x1) { x1 += 1 } }
            if from - x0 >= em * 2 - 2 { while isClear(x0 - 1) { x0 -= 1 } }
        }
        return CGRect(x: x0, y: box.minY, width: x1 - x0, height: box.height)
    }

    // MARK: Pieces

    /// Space between two runs that belongs to neither: not a letter's own margin, nor a tag's.
    private func measureGaps(_ runs: inout [Run]) {
        func edges(_ run: Run) -> (CGFloat, CGFloat) {
            if run.style == nil { return (run.picture.minX, run.picture.maxX) }
            if let h = run.style?.highlight { return (h.rect.minX, h.rect.maxX) }
            var box = [Int32](repeating: 0, count: 4)
            let found = frame.bgra.withUnsafeBufferPointer {
                lt_bounds($0.baseAddress, across, Int32(run.x0), Int32(rect.minY), Int32(run.x1), Int32(rect.maxY), base.bytes, &box)
            }
            return found != 0 ? (CGFloat(box[0]), CGFloat(box[2])) : (run.x0, run.x1)
        }
        guard runs.count > 1 else { return }
        let all = runs.map(edges)
        for i in 1..<runs.count {
            runs[i].gap = max(0, all[i].0 - all[i - 1].1)
            // Languages with spaces have one between all words, so it takes more to mean something.
            // A full stop or comma brings its own space.
            let isPaused = runs[i - 1].text.last.map { "、。，．！？）」』】".contains($0) } ?? false
            if runs[i].gap > em * (isCJK && !isPaused ? 0.32 : 0.8) { runs[i].startsAnew = true }
        }
        for i in runs.indices where runs[i].style?.highlight != nil {
            // A tag: a highlight with space on both sides says something of its own.
            let isLast = i == runs.count - 1
            guard i == 0 || runs[i].gap > em * 0.15 || runs[i - 1].style == nil, isLast || runs[i + 1].gap > em * 0.15 || runs[i + 1].style == nil else { continue }
            runs[i].startsAnew = true
            if !isLast { runs[i + 1].startsAnew = true }
        }
        for i in runs.indices.dropFirst() where "#＃".contains(runs[i - 1].text.first ?? " ") { runs[i].startsAnew = true }
    }

    /// An icon in front of the text isn't touched at all. Everything else flows.
    private func line(_ all: [Run], from low: CGFloat, to high: CGFloat, isFirst: Bool) -> StyledLine? {
        let first = all.firstIndex { $0.style != nil } ?? all.count, own = all[first...]
        guard own.contains(where: { $0.text.contains(where: \.isLetter) }) else { return nil }
        var limits = CGRect(x: low, y: 0, width: max(0, high - low), height: CGFloat(frame.height))
        if first > 0 {
            let x = ((all[first - 1].picture.maxX + own.first!.x0) / 2).rounded(.up)
            limits = limits.intersection(CGRect(x: x, y: 0, width: 1e6, height: 1e6))
        }
        if isTag, let word = own.first(where: { $0.style != nil }) {
            // In a banner the words can differ in colour, and it goes on behind all of them.
            let words = own.filter { $0.style != nil }, front = highlight(word, base).rect
            let back = words.count > 1 ? highlight(words.last!, base).rect : front
            // A tag cut off by the edge of its card ends in what is beside the card.
            let whole = back.height > front.height * 1.3 ? front : front.union(back)
            var inside = limits.intersection(whole)
            // A row or a cell of a table goes on much further than a button would.
            if !inside.isNull { inside = limits.intersection(wholeRow(inside, own.first!.x0, own.last!.style == nil ? own.last!.picture.maxX : own.last!.x1)) }
            // Dense letters hide its colour; it is at least as large as they are.
            if !inside.isNull, inside.height > 5 { limits = inside.union(CGRect(x: max(low, own.first!.x0), y: rect.minY, width: 2, height: rect.height)) }
        }
        if !isTag {
            // Never past the end of the card or picture it stands on.
            let x0 = max(limits.minX, min(around.left ?? 0, own.first!.x0)), x1 = min(limits.maxX, max(around.right ?? .infinity, own.last!.style == nil ? own.last!.picture.maxX : own.last!.x1))
            limits = CGRect(x: x0, y: around.top.map { min($0, rect.minY) } ?? 0, width: max(0, x1 - x0), height: 0)
            limits.size.height = (around.bottom.map { max($0, rect.maxY) } ?? CGFloat(frame.height)) - limits.minY
        }
        let right = own.last!.style == nil ? own.last!.picture.maxX : own.last!.x1
        let best = own.max { $0.style == nil ? $1.style != nil : $1.style != nil && $0.text.count < $1.text.count }!
        return StyledLine(pieces: pieces(own), rect: CGRect(x: own.first!.x0, y: rect.minY, width: right - own.first!.x0, height: rect.height),
                          start: isFirst ? rect.minX : own.first!.x0, limits: limits, background: base, sample: best.style!.sample,
                          em: cells.filter { ScreenReader.isCJK($0.character) }.count > 3 ? em : 0)
    }

    /// One thin stroke, such as 一, is blended with what is behind it. It isn't in another colour.
    private func isOnlyPaler(_ run: Run, _ usual: TextStyle) -> Bool {
        guard let own = run.style, own.highlight == nil, own.background.distance(to: usual.background) <= 20 else { return false }
        let a = zip(usual.color.bytes, usual.background.bytes).map { Double($0) - Double($1) }, b = zip(own.color.bytes, own.background.bytes).map { Double($0) - Double($1) }
        let all = a.map { $0 * $0 }.reduce(0, +), t = all > 0 ? zip(a, b).map { $0 * $1 }.reduce(0, +) / all : 0
        guard t < 1, zip(a, b).map({ abs($1 - t * $0) }).reduce(0, +) < 30 else { return false }
        return t > 0.72 || run.text.count <= 2 && (t > 0.55 || run.text.allSatisfy { "一ー二三十上工土ノ八入人1Il-—".contains($0) } && t > 0.25)
    }

    private func pieces(_ runs: ArraySlice<Run>) -> [TextPiece] {
        var pieces: [TextPiece] = [], sentence: [Run] = []
        func close() {
            guard let first = sentence.first else { return }
            // Its look is the one most of its letters have, however many links stand in between.
            let sizes = sentence.map { run in sentence.filter { $0.style!.looksLike(run.style!) }.reduce(0) { $0 + $1.text.count } }, most = sizes.max()!
            var base = zip(sentence, sizes).filter { $0.1 == most }.map(\.0).max { $0.text.count < $1.text.count }!
            // Several links with a few plain words between them are still links in plain text.
            func isGrey(_ run: Run) -> Bool { let c = run.style!.color.bytes.prefix(3); return c.max()! - c.min()! < 40 }
            if !isGrey(base), base.style!.highlight == nil, sentence.filter({ $0.style!.looksLike(base.style!) }).count > 1,
               let plain = zip(sentence, sizes).filter({ isGrey($0.0) && $0.0.style!.highlight == nil && $0.1 * 3 >= most }).max(by: { $0.1 < $1.1 }) { base = plain.0 }
            var text = "", spans: [TextSpan] = []
            for run in sentence {
                text += (text.isEmpty || isCJK ? "" : " ") + run.text
                if !run.style!.looksLike(base.style!), !isOnlyPaler(run, base.style!) { spans.append(TextSpan(text: run.text, style: run.style!)) }
            }
            text = CommonLabels.corrected(text)
            pieces.append(TextPiece(content: .words(text, style: base.style!, spans: spans), gap: pieces.isEmpty ? 0 : first.gap))
            sentence = []
        }
        for run in runs {
            if run.style == nil {
                close()
                pieces.append(TextPiece(content: .picture(run.picture), gap: run.gap, isTail: run.isTail))
            } else {
                if run.startsAnew { close() }
                sentence.append(run)
            }
        }
        close()
        return pieces
    }
}
