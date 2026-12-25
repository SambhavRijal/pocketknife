import CoreGraphics
import Foundation
import Vision

/// One line of recognised text.
struct ReadLine: @unchecked Sendable {
    let text: String, confidence: Float
    /// In pixels of the whole frame, like the boxes of its letters.
    var rect: CGRect
    /// It was read into the next line of its row, and ends where that starts.
    var isShortened = false
    /// Something that isn't text follows in its row, and starts here.
    var end = CGFloat.infinity
    /// Where the lines just above and below start: a column beside this one begins there.
    var starts: [CGFloat] = []
    var box: (Range<String.Index>) -> CGRect?
    /// It is being read once more, which may give a better line.
    var second: Later?

    final class Later: @unchecked Sendable {
        private let done = DispatchGroup()
        private var line: ReadLine?
        init(_ read: @escaping @Sendable () -> ReadLine?) { DispatchQueue.global(qos: .userInitiated).async(group: done) { self.line = read() } }
        func wait() -> ReadLine? { done.wait(); return line }
    }

    init(text: String, confidence: Float, rect: CGRect, box: @escaping (Range<String.Index>) -> CGRect?) {
        self.text = text; self.confidence = confidence; self.rect = rect; self.box = box
    }

    /// The boxes of letters are a few pixels off, which is enough to take one for an icon. So each
    /// of them is moved to where there is nothing between two letters, with characters all equally wide.
    func aligned(_ frame: CapturedFrame) -> ReadLine {
        let height = Int(rect.height), all = text.indices.filter { !text[$0].isWhitespace }
        let boxes = all.map { box($0..<text.index(after: $0)) }
        guard height > 7, !all.isEmpty, all.count < 150, boxes.allSatisfy({ ($0?.width ?? 0) > 0 }) else { return self }
        var own = boxes.map { $0! }
        let isWide = all.map { ScreenReader.isCJK(text[$0]) && text[$0].isLetter }
        let endsWord = all.indices.map { $0 + 1 < all.count && text.index(after: all[$0]) != all[$0 + 1] }
        let widths = all.indices.filter { isWide[$0] && !endsWord[$0] }.map { own[$0].width }.sorted()
        guard widths.count > 1 || widths.count == 1 && isWide.allSatisfy({ $0 }) else { return self }
        var em = widths[widths.count / 2]
        // The recogniser counts in steps; over the whole line they even out.
        if let run = Self.longest(isWide, endsWord), run.count > 2 { em = (own[run.upperBound - 1].maxX - own[run.lowerBound].minX) / CGFloat(run.count) }
        guard em > 6 else { return self }

        // How much there is in each column, whatever colour it stands on.
        let reach = Int(em * 0.45), from = max(0, Int(min(own[0].minX, rect.minX)) - reach * 2), to = min(frame.width, Int(max(own[own.count - 1].maxX, rect.maxX)) + reach * 2 + 1)
        let y0 = max(0, Int(rect.minY) + height / 10), y1 = min(frame.height, Int(rect.maxY) - height / 10)
        guard to - from > 4, y1 - y0 > 4 else { return self }
        let ink = (from..<to).map { x -> CGFloat in
            var low = 255, high = 0
            for y in y0..<y1 { let l = Int(frame.luma[y * frame.width + x]); low = min(low, l); high = max(high, l) }
            return min(1, CGFloat(max(0, high - low - 10)) / 90)
        }
        // All of them can lie up to half a letter too far, when the steps of the recogniser were misjudged.
        let neighbours = own.indices.dropLast().filter { isWide[$0] && isWide[$0 + 1] && !endsWord[$0] }
        if neighbours.count > 4 {
            func between(_ shift: Int) -> CGFloat {
                let at = neighbours.map { min(ink.count - 2, max(1, Int(((own[$0].maxX + own[$0 + 1].minX) / 2).rounded()) + shift - from)) }
                return at.reduce(0) { $0 + min(ink[$1 - 1], ink[$1], ink[$1 + 1]) } / CGFloat(at.count) + CGFloat(abs(shift)) / em * 0.12
            }
            let shift = (-Int(em * 0.8)...Int(em * 0.5)).min { between($0) < between($1) } ?? 0
            if between(shift) < between(0) - 0.12 { own = own.map { $0.offsetBy(dx: CGFloat(shift), dy: 0) } }
        }
        var wanted = [own[0].minX] + zip(own, own.dropFirst()).map { ($0.maxX + $1.minX) / 2 } + [own[own.count - 1].maxX]
        // Short words are measured, from the first of their strokes to the last.
        var trust = [CGFloat](repeating: 1.5, count: own.count), wides = [CGFloat](repeating: em, count: own.count), first = 0
        func edge(_ start: CGFloat, _ step: Int) -> CGFloat? {
            var x = Int(start) - from, empty = 0
            while ink.indices.contains(x), ink[x] < 0.15 { x -= step }
            while ink.indices.contains(x) {
                empty = ink[x] < 0.15 ? empty + 1 : 0
                if empty > max(1, Int(rect.height * 0.1)) { return CGFloat(x + from - step * empty + (step > 0 ? 1 : 0)) }
                x += step
            }
            return nil
        }
        for i in own.indices {
            if !isWide[i] { first = i + 1; continue }
            guard endsWord[i] || i == own.count - 1 else { continue }
            let word = first...i, count = CGFloat(word.count)
            first = i + 1
            // One in front of it that isn't a character has to be a word of its own.
            guard word.count > 1, word.count < 13, word.lowerBound == 0 || endsWord[word.lowerBound - 1] || !text[all[word.lowerBound - 1]].isLetter,
                  let a = edge(own[word.lowerBound].minX + em * 0.4, -1), var b = edge(own[i].maxX - em * 0.4, 1) else { continue }
            // The last box can end before the last letter does: take the end whose equal steps meet the gaps.
            if word.count > 3 {
                func met(_ b: CGFloat) -> CGFloat {
                    (1..<word.count).reduce(0) { sum, k in
                        let x = min(ink.count - 2, max(1, Int((a + (b - a) * CGFloat(k) / count).rounded()) - from))
                        return sum + min(ink[x - 1], ink[x], ink[x + 1])
                    } / (count - 1)
                }
                var end = b
                while let next = edge(end + em * 0.35, 1), next > end + 1, next < own[i].maxX + em * 0.9, next - end < em * 1.2 {
                    if met(next) < met(b) - 0.1 { b = next }
                    end = next
                }
                // Or an emoji stands so close that it was measured with them: it has colours, they have none.
                let earlier = stride(from: b - em * 0.6, to: b - em * 1.4, by: -1).filter { ink.indices.contains(Int($0) - from) && ink[Int($0) - from] < 0.15 }
                if word.count > 7, let next = earlier.min(by: { met($0) < met($1) }), met(next) < met(b) - 0.15,
                   colourful(frame, Int(next), Int(b), y0, y1) > 0.15, colourful(frame, Int(a), Int(next), y0, y1) < 0.03 { b = next }
            }
            guard b - a > rect.height * 0.55 * count, b - a < rect.height * 1.35 * count else { continue }
            for k in word {
                wides[k] = (b - a) / count + 0.5; trust[k] = 8
                wanted[k] = a - 1 + (b - a + 2) * CGFloat(k - word.lowerBound) / count
            }
            if i == own.count - 1 || endsWord[i] { wanted[i + 1] = max(b + 1, i + 1 < own.count ? min(wanted[i + 1], b + em * 0.6) : 0) }
        }
        let places = wanted.map { w in max(from, min(to - 1, Int(w) - reach))...max(from, min(to - 1, Int(w) + reach)) }
        func cost(_ i: Int, _ x: Int) -> CGFloat { let away = (CGFloat(x) - wanted[i]) / em; return ink[x - from] + away * away * trust[min(i, trust.count - 1)] }
        var best = places[0].map { cost(0, $0) }, came: [[Int]] = []
        for i in own.indices {
            let last = places[i], width = isWide[i] ? wides[i] : wanted[i + 1] - wanted[i], weight: CGFloat = endsWord[i] && trust[i] < 2 ? 0 : isWide[i] ? 4 * trust[i] : 1.5
            var next: [CGFloat] = [], origin: [Int] = []
            for x in places[i + 1] {
                var least = CGFloat.infinity, at = 0
                for (k, start) in last.enumerated() where start < x {
                    let off = (CGFloat(x - start) - width) / em, sum = best[k] + off * off * weight
                    if sum < least { least = sum; at = k }
                }
                next.append(least + cost(i + 1, x)); origin.append(at)
            }
            best = next; came.append(origin)
        }
        guard let least = best.min(), least < .infinity, var at = best.firstIndex(of: least) else { return self }
        var cuts = [places[own.count].lowerBound + at]
        for i in own.indices.reversed() { at = came[i][at]; cuts.append(places[i].lowerBound + at) }
        cuts.reverse()
        var moved: [String.Index: CGRect] = [:]
        for i in own.indices {
            // Digits and Latin letters stand too close for this: only their neighbours can be in the way.
            if !isWide[i] {
                let start = i > 0 && isWide[i - 1] ? max(own[i].minX, min(CGFloat(cuts[i]), own[i].midX)) : own[i].minX
                let end = i + 1 < own.count && isWide[i + 1] ? min(own[i].maxX, max(CGFloat(cuts[i + 1]), own[i].midX)) : own[i].maxX
                moved[all[i]] = CGRect(x: start, y: own[i].minY, width: max(1, end - start), height: own[i].height)
                continue
            }
            let x = CGFloat(cuts[i]), end = endsWord[i] && isWide[i] ? min(CGFloat(cuts[i + 1]), x + em * 1.1) : CGFloat(cuts[i + 1])
            moved[all[i]] = CGRect(x: x, y: own[i].minY, width: end - x, height: own[i].height)
        }
        var line = self
        line.rect.origin.x = min(rect.minX, CGFloat(cuts[0]))
        line.rect.size.width = max(rect.maxX, CGFloat(cuts[own.count])) - line.rect.minX
        line.box = { [text] range in moved[range.lowerBound].flatMap { text.index(after: range.lowerBound) == range.upperBound ? $0 : nil } }
        return line
    }

    /// "35.703" for "35,703" is another number. A comma reaches below the digits beside it, a point doesn't.
    func withCommas(_ frame: CapturedFrame) -> ReadLine {
        guard text.contains(".") else { return self }
        var new = Array(text), isChanged = false
        let places = Array(text.indices)
        for k in new.indices where new[k] == "." && k > 0 && k + 3 < new.count {
            guard new[k - 1].isNumber, new[k + 1...k + 3].allSatisfy(\.isNumber), k + 4 == new.count || !new[k + 4].isNumber,
                  let a = box(places[k - 1]..<places[k]), let b = box(places[k + 1]..<places[k + 2]), b.midX > a.midX else { continue }
            let y0 = max(0, Int(rect.minY)), y1 = min(frame.height, Int(rect.maxY) + 2), x0 = max(0, Int(a.minX)), x1 = min(frame.width, Int(b.maxX))
            guard y1 - y0 > 8, x1 - x0 > 4 else { continue }
            // How far down the ink of each column goes; the digits all end at the same height.
            let ground = Int(frame.luma[y0 * frame.width + x0])
            let feet = (x0..<x1).compactMap { x in (y0..<y1).last { abs(Int(frame.luma[$0 * frame.width + x]) - ground) > 80 } }
            guard let low = feet.max(), let usual = Dictionary(grouping: feet, by: { $0 }).max(by: { ($0.value.count, $0.key) < ($1.value.count, $1.key) })?.key else { continue }
            if CGFloat(low - usual) >= max(1, rect.height * 0.05), feet.filter({ $0 > usual }).count * 3 < feet.count { new[k] = ","; isChanged = true }
        }
        guard isChanged else { return self }
        // Both are one byte long, so every letter is still found at its place.
        var line = ReadLine(text: String(new), confidence: confidence, rect: rect, box: box)
        line.isShortened = isShortened; line.starts = starts; line.end = end
        return line
    }

    /// The same line without the picture that stands before or after its words, when recognition
    /// took it into the box of the line but not into its text.
    func withoutPicture(_ frame: CapturedFrame, inFront: Bool) -> ReadLine? {
        let x0 = max(0, Int(rect.minX)), x1 = min(frame.width, Int(rect.maxX)), y0 = max(0, Int(rect.minY)), y1 = min(frame.height, Int(rect.maxY))
        guard x1 - x0 > 8, y1 - y0 > 6 else { return nil }
        func isEmpty(_ x: Int) -> Bool {
            let first = Int(frame.luma[(y0 + y1) / 2 * frame.width + x])
            return !(y0..<y1).contains { abs(Int(frame.luma[$0 * frame.width + x]) - first) > 24 }
        }
        var met = false, empty = 0
        for x in inFront ? Array(x0..<x1) : (x0..<x1).reversed() {
            if !isEmpty(x) {
                if met, CGFloat(empty) > rect.height * 0.15 {
                    // Its other end can be empty as well.
                    let end = (inFront ? Array((x...x1 - 1).reversed()) : Array(x0...x)).first { !isEmpty($0) } ?? x
                    let own = CGRect(x: CGFloat(min(x, end) - 1), y: rect.minY, width: CGFloat(abs(end - x) + 3), height: rect.height)
                    let each = own.width / CGFloat(text.count)
                    guard each > rect.height * 0.76, each < rect.height * 1.2 else { return nil }
                    return ReadLine(text: text, confidence: confidence, rect: own) { [text] range in
                        CGRect(x: own.minX + each * CGFloat(text.distance(from: text.startIndex, to: range.lowerBound)), y: own.minY,
                               width: each * CGFloat(text.distance(from: range.lowerBound, to: range.upperBound)), height: own.height)
                    }
                }
                met = true; empty = 0
            } else { empty += 1 }
        }
        return nil
    }

    /// Part of the line, as a line of its own.
    func part(_ range: Range<String.Index>) -> ReadLine {
        let trimmed = text[range].drop(while: \.isWhitespace), before = text.distance(from: text.startIndex, to: trimmed.startIndex)
        var own = String(trimmed)
        while own.last?.isWhitespace == true { own.removeLast() }
        let place = { [text, box, own] (range: Range<String.Index>) -> CGRect? in
            let start = text.index(text.startIndex, offsetBy: before + own.distance(from: own.startIndex, to: range.lowerBound))
            return box(start..<text.index(start, offsetBy: own.distance(from: range.lowerBound, to: range.upperBound)))
        }
        var x0 = rect.minX, x1 = rect.maxX
        if trimmed.startIndex > text.startIndex, let first = own.indices.first, let r = place(first..<own.index(after: first)) { x0 = max(x0, r.minX) }
        if range.upperBound < text.endIndex, let last = own.indices.last, let r = place(last..<own.endIndex) { x1 = min(x1, r.maxX) }
        var line = ReadLine(text: own, confidence: confidence, rect: CGRect(x: x0, y: rect.minY, width: max(1, x1 - x0), height: rect.height), box: place)
        line.isShortened = isShortened || range.upperBound < text.endIndex; line.starts = starts; line.end = end
        return line
    }

    /// How much of an area is in a bright colour, neither grey nor black nor white.
    private func colourful(_ frame: CapturedFrame, _ from: Int, _ to: Int, _ y0: Int, _ y1: Int) -> Double {
        var count = 0, all = 0
        for y in y0..<max(y0, y1) { for x in max(0, from)..<max(max(0, from), min(frame.width, to)) {
            let at = (y * frame.width + x) * 4, b = frame.bgra[at], g = frame.bgra[at + 1], r = frame.bgra[at + 2]
            all += 1
            if max(b, g, r) - min(b, g, r) > 70 { count += 1 }
        } }
        return all > 0 ? Double(count) / Double(all) : 0
    }

    /// The colour furthest from what is behind it.
    private func strongest(_ frame: CapturedFrame, _ from: Int, _ to: Int, _ y0: Int, _ y1: Int, on page: PixelColor? = nil) -> PixelColor {
        func pixel(_ x: Int, _ y: Int) -> PixelColor { let at = (y * frame.width + x) * 4; return PixelColor((frame.bgra[at], frame.bgra[at + 1], frame.bgra[at + 2])) }
        let x0 = min(frame.width - 1, max(0, from)), x1 = min(frame.width, max(x0, to)), ground = page ?? pixel(x0, max(0, y0))
        var most = 0, color = ground
        for x in x0..<max(x0, x1) { for y in y0..<max(y0, y1) {
            let own = pixel(x, y), away = own.distance(to: ground)
            if away > most { most = away; color = own }
        } }
        return color
    }

    /// The empty columns between a character and the next, and whether the colour behind them changes.
    private func space(after i: String.Index, _ frame: CapturedFrame) -> (x0: Int, x1: Int, isEdge: Bool)? {
        var next = text.index(after: i)
        while next < text.endIndex, text[next].isWhitespace { next = text.index(after: next) }
        guard next < text.endIndex, let a = box(i..<text.index(after: i)), let b = box(next..<text.index(after: next)), b.midX > a.midX else { return nil }
        let y0 = max(0, Int(rect.minY + rect.height * 0.2)), y1 = min(frame.height, Int(rect.maxY - rect.height * 0.2))
        let middle = (y0 + y1) / 2, trim = Int(rect.height * 0.15), inner = min(middle, y0 + trim)..<max(middle + 1, y1 - trim)
        // Only what has something of both characters beside it.
        var best = (0, 0), start: Int?, hasBar = false
        let isPlaced = next == text.index(after: i), from = isPlaced ? a.midX : a.minX - rect.height * 0.3, to = isPlaced ? b.midX : b.maxX
        let x0 = max(0, Int(from)), x1 = min(frame.width - 1, Int(to))
        guard y1 > y0, x1 > x0 else { return nil }
        for x in x0...x1 {
            let first = Int(frame.luma[middle * frame.width + x])
            // Above and below that a tag can end, but then the next column looks the same.
            if (y0..<y1).allSatisfy({ y in
                let at = y * frame.width + x, own = Int(frame.luma[at])
                return abs(own - first) < 20 || !inner.contains(y) && x + 2 < frame.width && abs(own - Int(frame.luma[at + 2])) < 8 && abs(own - Int(frame.luma[at + 1])) < 8
            }) { continue }
            if let start, x > start {
                // The round corner of a tag lies between its colour and that of the page.
                let isCorner = best.1 > best.0 && start - best.1 < 5 && x - start > 2 && best.1 - best.0 > 2
                    && abs(Int(frame.luma[middle * frame.width + best.1 - 1]) - Int(frame.luma[middle * frame.width + start])) > 12
                // A thin divider that wasn't read, as between the entries of a menu.
                let isBar = !isCorner && best.1 > 0 && start - best.1 < 4 && min(best.1 - best.0, x - start) > Int(rect.height * 0.5)
                if isBar { hasBar = true }
                if isCorner || isBar { best.1 = x } else if x - start > best.1 - best.0 { best = (start, x) }
            }
            start = x + 1
        }
        guard best.1 > best.0 + 2 else { return nil }
        if hasBar { return (best.0, best.1, true) }
        var colors = (best.0 + 1..<best.1 - 1).map { x -> PixelColor in
            let at = (middle * frame.width + x) * 4
            return PixelColor((frame.bgra[at], frame.bgra[at + 1], frame.bgra[at + 2]))
        }
        // It can begin in the last stroke of a letter such as 中, which is as even as what follows.
        let narrow = max(2, Int(rect.height * 0.2))
        func isStroke(_ color: PixelColor) -> Bool {
            if strongest(frame, Int(a.minX), Int(a.maxX), y0, y1).distance(to: color) < 60 { return true }
            // Or only the soft edge of one: what a tag is filled with is found all around the letter.
            var same = 0, all = 0
            for x in max(0, Int(a.minX))..<max(max(0, Int(a.minX)) + 1, min(frame.width, Int(a.maxX))) { for y in stride(from: y0, to: y1, by: 2) {
                let at = (y * frame.width + x) * 4
                all += 1
                if PixelColor((frame.bgra[at], frame.bgra[at + 1], frame.bgra[at + 2])).distance(to: color) < 20 { same += 1 }
            } }
            return same * 7 < all
        }
        if let end = colors.firstIndex(where: { $0.distance(to: colors[0]) > 20 }), end <= narrow, isStroke(colors[0]) {
            let start = (end..<colors.count).first { k in colors[k..<min(colors.count, k + 3)].allSatisfy { $0.distance(to: colors[k]) < 12 } } ?? end
            best.0 += start; colors.removeFirst(start)
        }
        guard !colors.isEmpty else { return nil }
        // Another colour, but wider than the stroke of a letter. Or a stroke that is much fainter than any
        // letter, with room on both sides: the border around a piece of code.
        var width = 0
        for (k, color) in colors.enumerated() {
            if (1...3).contains(width), k - width > 2, k + 3 < colors.count, colors[k..<k + 3].allSatisfy({ $0.distance(to: colors[0]) < 12 }),
               colors[k - width..<k].allSatisfy({ $0.distance(to: colors[0]) < 130 }) { return (best.0, best.1, true) }
            width = color.distance(to: colors[0]) > 20 ? width + 1 : 0
            if width > narrow { return (best.0, best.1, true) }
        }
        // Links in a row: no sentence has a hole as wide as that.
        if next != text.index(after: i), CGFloat(best.1 - best.0) > rect.height * 1.3, [text[..<next], text[next...]].allSatisfy({ part in part.filter(\.isLetter).count > 2 && part.contains(where: ScreenReader.isCJK) }) { return (best.0, best.1, true) }
        if CGFloat(best.1 - best.0) > rect.height * 1.5, [text[i], text[next]].allSatisfy({ ScreenReader.isCJK($0) && $0.isLetter }),
           [text[..<next], text[next...]].allSatisfy({ $0.filter(\.isLetter).count > 1 }) { return (best.0, best.1, true) }
        // "Files and links" and the next tab, which has other letters.
        if CGFloat(best.1 - best.0) > rect.height * 0.9, [text[..<next], text[next...]].contains(where: { !$0.contains(where: ScreenReader.isCJK) && $0.filter(\.isLetter).count > 2 }),
           [text[..<next], text[next...]].contains(where: { $0.filter { ScreenReader.isCJK($0) && $0.isLetter }.count > 1 }) { return (best.0, best.1, true) }
        // A link and a price in grey beside it. Or short choices of which one is on, a little closer together.
        guard CGFloat(best.1 - best.0) > rect.height * (text[..<next].filter { !$0.isWhitespace }.count < 6 ? 0.5 : 0.7), [text[i], text[next]].allSatisfy({ ScreenReader.isCJK($0) && $0.isLetter }) else { return (best.0, best.1, false) }
        let one = strongest(frame, Int(a.minX), Int(a.maxX), y0, y1, on: colors[0]), other = strongest(frame, Int(b.minX), Int(b.maxX), y0, y1, on: colors[0])
        return (best.0, best.1, min(one.distance(to: colors[0]), other.distance(to: colors[0])) > 60 && one.distance(to: other) > 110)
    }

    /// Only as far as the tag goes that it stands on: beside the words that follow, its box is higher.
    private func inTag(_ frame: CapturedFrame, beside: [Int]) -> ReadLine {
        guard let last = text.indices.last(where: { !text[$0].isWhitespace }), let r = box(last..<text.index(after: last)) else { return self }
        // The first column behind the last letter that is empty.
        let y0 = Int(rect.minY + rect.height * 0.35), y1 = Int(rect.maxY - rect.height * 0.35), width = frame.width
        guard y0 > 2, y1 < frame.height - 2, y1 > y0, let x = (min(width, max(0, Int(r.midX)))..<max(min(width, max(0, Int(r.midX))), min(width, Int(r.maxX + rect.height * 0.3)))).first(where: { x in
            (y0..<y1).allSatisfy { abs(Int(frame.luma[$0 * width + x]) - Int(frame.luma[y0 * width + x])) < 12 }
        }) else { return self }
        let ground = Int(frame.luma[y0 * width + x])
        func isIn(_ x: Int, _ y: Int) -> Bool { abs(Int(frame.luma[y * width + x]) - ground) < 12 }
        var top = y0, bottom = y1
        while top > max(3, Int(rect.minY) - 1), isIn(x, top - 1) { top -= 1 }
        while bottom < min(frame.height - 3, Int(rect.maxY) + 1), isIn(x, bottom) { bottom += 1 }
        guard top > Int(rect.minY) || bottom < Int(rect.maxY), CGFloat(bottom - top) > rect.height * 0.6,
              beside.contains(where: { abs($0 - ground) >= 12 && (abs($0 - Int(frame.luma[(top - 2) * width + x])) < 12 || abs($0 - Int(frame.luma[(bottom + 1) * width + x])) < 12) }) else { return self }
        // Above the letters nothing is in the way.
        var left = x, line = self
        while left > max(1, Int(rect.minX)), isIn(left - 1, top + 1) || isIn(left - 1, bottom - 2) { left -= 1 }
        line.rect = CGRect(x: max(rect.minX, CGFloat(left)), y: CGFloat(top), width: rect.maxX - max(rect.minX, CGFloat(left)), height: CGFloat(bottom - top))
        return line.rect.width > rect.width * 0.6 ? line : self
    }

    /// A box can hold the feet of the letters above it, or the heads of those below. They go on
    /// outside of it, and between them and its own letters there is nothing over its whole width.
    func alone(_ frame: CapturedFrame) -> ReadLine {
        let x0 = max(0, Int(rect.minX)), x1 = min(frame.width, Int(rect.maxX)), y0 = Int(rect.minY.rounded()), y1 = Int(rect.maxY.rounded()), most = Int(rect.height * 0.4)
        guard x1 - x0 > 20, y1 - y0 > 14, y0 > 1, y1 < frame.height - 1 else { return self }
        func isEmpty(_ y: Int) -> Bool {
            var low = 255, high = 0
            for x in x0..<x1 { let l = Int(frame.luma[y * frame.width + x]); low = min(low, l); high = max(high, l); if high - low > 12 { return false } }
            return true
        }
        /// The first row of its own letters, seen from one of its edges.
        func start(_ edge: Int, _ step: Int) -> Int? {
            guard !isEmpty(edge), !isEmpty(edge - step), let gap = (1...most).first(where: { isEmpty(edge + step * $0) && isEmpty(edge + step * ($0 + 1)) }) else { return nil }
            return (gap...most + 2).first { !isEmpty(edge + step * $0) }
        }
        var line = self
        if let cut = start(y0, 1) { line.rect.origin.y += CGFloat(cut - 1); line.rect.size.height -= CGFloat(cut - 1) }
        else if let cut = start(y1 - 1, -1) { line.rect.size.height -= CGFloat(cut - 1) }
        return line
    }

    /// One box over two rows of letters, with nothing between them: no reading of that is right.
    func isTwoRows(_ frame: CapturedFrame, besidePicture: Bool = false) -> Bool {
        let x0 = max(0, Int(rect.minX + (besidePicture ? rect.height : 0))), x1 = min(frame.width, Int(rect.maxX)), y0 = max(0, Int(rect.minY)), y1 = min(frame.height, Int(rect.maxY)), height = y1 - y0
        guard height > 30, x1 - x0 > height * 2, text.count > 4 else { return false }
        var rows: [Int] = [], gap = 0 // how high each row of letters is, and what is between them
        for y in y0..<y1 {
            var low = 255, high = 0
            for x in x0..<x1 { let l = Int(frame.luma[y * frame.width + x]); low = min(low, l); high = max(high, l); if high - low > 12 { break } }
            if high - low <= 12 { gap += 1; continue }
            if rows.isEmpty || gap * 100 > height * 12 { rows.append(0) }
            rows[rows.count - 1] += 1
            gap = 0
        }
        return rows.filter { $0 * 100 > height * 18 }.count > 1
    }

    /// A tag and the words beside it, or two tags, are texts of their own though they were read as
    /// one line. An icon in front that was taken for a character is no text at all.
    func divided(_ frame: CapturedFrame) -> [ReadLine] {
        var line = self
        let letters = text.filter { !$0.isWhitespace }
        if letters.count > 2, let first = text.first, let second = letters.dropFirst().first, let gap = space(after: text.startIndex, frame), !gap.isEdge {
            let rest = letters.dropFirst(), size = CGFloat(gap.x1 - gap.x0)
            let isNumber = first.isNumber && ScreenReader.isCJK(second) && second.isLetter && !"日月年時分秒件回人個本円位歳名番第点度万千億倍つ代泊枚台冊社店組階部章巻話曲杯匹頭軒席種類都道府県市区町村週曜月期級段品箱袋本個着足点位号丁目".contains(second)
            let isKnown = ScreenReader.isCJK(first) && CommonLabels.answer(String(rest), from: "ja", to: "en") != nil && CommonLabels.answer(letters, from: "ja", to: "en") == nil
            // The icon of a tab, a box with lines in it, has a space behind it, or a word that it can't belong to.
            let isSpaced = text.dropFirst().first?.isWhitespace == true
            let isBox = rest.count > 3 && (isSpaced && "目日曰囲圓回田画口ロ国三■□▤▦◉◎".contains(first) && ScreenReader.isCJK(second)
                || "目曰囲圓回■□▤▦".contains(first) && ("\u{30A1}"..."\u{30FA}").contains(second))
            if size > rect.height * 0.25 && (isNumber || isBox) || size > rect.height * 0.12 && isKnown { line = part(text.index(after: text.startIndex)..<text.endIndex) }
        }
        // The button behind the last tab is no part of its name.
        if let last = letters.last, "+＋".contains(last), let end = line.text.lastIndex(of: last), line.text.contains(where: ScreenReader.isCJK),
           let before = line.text[..<end].lastIndex(where: { $0.isLetter || $0.isNumber }), let a = line.box(before..<line.text.index(after: before)), line.rect.maxX - a.maxX > rect.height * 1.6 {
            func hasInk(_ x: Int) -> Bool {
                let ys = max(0, Int(rect.midY - rect.height * 0.2))..<min(frame.height, Int(rect.midY + rect.height * 0.2)), first = Int(frame.luma[ys.lowerBound * frame.width + x])
                return ys.contains { abs(Int(frame.luma[$0 * frame.width + x]) - first) > 40 }
            }
            var x = min(frame.width - 1, Int(line.rect.maxX) + 2)
            while x > Int(a.maxX), !hasInk(x) { x -= 1 }
            while x > Int(a.maxX), hasInk(x) || hasInk(x - 1) || hasInk(x - 2) { x -= 1 }
            line.end = min(line.end, CGFloat(x) - rect.height * 0.3)
            // What is left of "..." and a spot in the space behind it can't be told apart, so only the dots stay.
            line = line.part(line.text.startIndex..<(line.text[before..<end].lastIndex(where: { "….".contains($0) }).map { line.text.index(after: $0) } ?? line.text.index(after: before)))
        }
        // No line begins with a comma.
        if let first = line.text.first, "，,".contains(first), line.text.count > 2 { line = line.part(line.text.index(after: line.text.startIndex)..<line.text.endIndex) }
        // The outline of a round picture: "心）楽天".
        if let second = letters.dropFirst().first, "）)".contains(second), letters.first?.isNumber == false, !"（(".contains(letters.first!), !letters.contains(where: { "（(".contains($0) }),
           let at = text.firstIndex(of: second) { line = part(text.index(after: at)..<text.endIndex) }

        // This needs to know where each letter is.
        let whole = line
        line = line.aligned(frame)
        var parts: [ReadLine] = [], grounds: [(Int, Int)] = [], start = line.text.startIndex
        // Three holes as wide as a letter in one line: these are the entries of a menu, not a sentence.
        let spots = line.text.indices.filter { !line.text[$0].isWhitespace }
        let gaps = spots.map { line.space(after: $0, frame) }
        var holes = gaps.indices.filter { i in gaps[i].map { CGFloat($0.x1 - $0.x0) > rect.height * 0.95 } ?? false }
        if holes.count < 3 || zip(holes, holes.dropFirst()).contains(where: { $1 - $0 < 2 }) { holes = [] }
        // Or at least three short words, all with more room between them than there is in a name.
        let words = line.text.split(whereSeparator: \.isWhitespace)
        if words.count > 2, words.allSatisfy({ $0.count < 5 && $0.allSatisfy { ScreenReader.isCJK($0) && $0.isLetter } }) {
            let ends = gaps.indices.dropLast().filter { line.text.index(after: spots[$0]) != spots[$0 + 1] }
            if ends.allSatisfy({ i in gaps[i].map { CGFloat($0.x1 - $0.x0) > rect.height * 0.45 } ?? false }) { holes = Array(ends) }
        }
        for (k, i) in spots.enumerated() {
            guard let gap = gaps[k], gap.isEdge || holes.contains(k), CGFloat(gap.x1 - gap.x0) > rect.height * (holes.contains(k) ? 0.45 : 0.5) else { continue }
            let next = line.text.index(after: i)
            parts.append(line.part(start..<next))
            let y = Int(rect.midY) * frame.width
            grounds.append((Int(frame.luma[y + gap.x0]), Int(frame.luma[y + gap.x1 - 1])))
            start = next
        }
        guard !parts.isEmpty else { return [whole] }
        parts.append(line.part(start..<line.text.endIndex))
        return parts.indices.map { i in parts[i].inTag(frame, beside: [i - 1, i].filter(grounds.indices.contains).map { $0 < i ? grounds[$0].0 : grounds[$0].1 }) }
    }

    /// The longest row of characters without a space or a Latin letter.
    private static func longest(_ isWide: [Bool], _ endsWord: [Bool]) -> Range<Int>? {
        var best: Range<Int>?, start = 0
        for i in isWide.indices {
            if !isWide[i] { start = i + 1; continue }
            if !endsWord[i], i + 1 - start > best?.count ?? 0 { best = start..<i + 1 }
            if endsWord[i] { start = i + 1 }
        }
        return best
    }
}

/// Recognises the text in one area of a frame. From macOS 15 on it does so in several strips at
/// the same time, which reads a full screen in less than half the time.
enum StripReader {
    static func read(_ frame: CapturedFrame, area: CGRect, language: String) throws -> [ReadLine] {
        guard #available(macOS 15, *) else { return try readKept(frame, area, language) }
        // Vision overlooks lines in very flat pictures, so no strip is lower than this.
        // Lower ones let it find more of the small letters on a display that isn't Retina.
        let shared: CGFloat = frame.isCoarse ? 72 : 112, lowest: CGFloat = frame.isCoarse ? 230 : 400
        let count = min(5, Int((area.height - shared) / (lowest - shared)))
        guard count > 1 else { return try doubted(entries(mended(readTogether(frame, [area], language)[0], frame, area, language), frame, language).map { $0.withCommas(frame).withFootnotes(frame) }, frame, area, language) }

        // Strips share some rows, so a line at the edge of one is whole in the other.
        let height = ((area.height + shared * CGFloat(count - 1)) / CGFloat(count)).rounded(.up)
        let strips = (0..<count).map { i in
            let y = i == count - 1 ? area.maxY - height : (area.minY + CGFloat(i) * (height - shared)).rounded()
            return CGRect(x: area.minX, y: y, width: area.width, height: height)
        }
        let read = try readTogether(frame, strips, language)
        // How far from the edge of its strip each was read: further in, more of it was to be seen.
        var lines: [ReadLine] = [], inside: [CGFloat] = [], cut: [ReadLine] = []
        for (i, strip) in strips.enumerated() {
            for line in read[i] {
                let room = min(i > 0 ? line.rect.minY - strip.minY : 1e6, i < count - 1 ? strip.maxY - line.rect.maxY : 1e6)
                // Near an edge the line can go on where this strip didn't look.
                let margin = line.rect.height * 0.35
                if i > 0 && line.rect.minY < strip.minY + margin || i < count - 1 && line.rect.maxY > strip.maxY - margin { cut.append(line); continue }
                if let same = lines.firstIndex(where: { isSame($0.rect, line.rect) }) {
                    let isWider = line.rect.width > lines[same].rect.width * 1.1, isNarrower = line.rect.width * 1.1 < lines[same].rect.width
                    if isWider || !isNarrower && room > inside[same] { lines[same] = line; inside[same] = room }
                } else { lines.append(line); inside.append(room) }
            }
        }
        // Letters taller than what the strips share are whole in neither of them.
        let missing = cut.filter { line in !lines.contains { isSame($0.rect, line.rect) } }
        // They are read while other lines are read once more, as each of the two takes a tenth of a second.
        let known = lines, both = Results()
        let work = { @Sendable (i: Int) in
            do { both.add(i == 0 ? try mended(known, frame, area, language) : try whole(missing, known, frame, area, language), i) } catch { both.fail(error) }
        }
        if missing.isEmpty { work(0) } else { DispatchQueue.concurrentPerform(iterations: 2, execute: work) }
        let parts = try both.all(2)
        return try doubted(entries(parts[0] + parts[1].filter { line in !parts[0].contains { isSame($0.rect, line.rect) } }, frame, language).map { $0.withCommas(frame).withFootnotes(frame) }, frame, area, language)
    }

    /// Reads bands around lines that were cut in every strip.
    @available(macOS 15, *)
    private static func whole(_ missing: [ReadLine], _ lines: [ReadLine], _ frame: CapturedFrame, _ area: CGRect, _ language: String) throws -> [ReadLine] {
        var found: [ReadLine] = [], again: [CGRect] = []
        for line in missing {
            let r = line.rect.insetBy(dx: 0, dy: -max(60, line.rect.height * 1.5)).intersection(area)
            let band = CGRect(x: area.minX, y: r.minY.rounded(), width: area.width, height: (r.maxY - r.minY.rounded()).rounded(.down))
            if let i = again.firstIndex(where: { $0.intersects(band) }) { again[i] = again[i].union(band) } else { again.append(band) }
        }
        for (band, more) in zip(again, try readTogether(frame, again, language)) {
            for line in more where line.rect.minY > band.minY + 2 || band.minY <= area.minY {
                guard line.rect.maxY < band.maxY - 2 || band.maxY >= area.maxY, !(lines + found).contains(where: { isSame($0.rect, line.rect) }),
                      missing.contains(where: { $0.rect.intersects(line.rect) }) else { continue }
                found.append(line)
            }
        }
        return found
    }

    /// The entries of a menu read as one long sentence, without a space where the holes are: each
    /// of them is read on its own.
    @available(macOS 15, *)
    private static func entries(_ lines: [ReadLine], _ frame: CapturedFrame, _ language: String) throws -> [ReadLine] {
        var result: [ReadLine] = [], isDone = false
        for line in lines {
            let r = line.rect, size = r.height
            guard !isDone, size > 10, r.width > size * 14, line.text.contains(where: ScreenReader.isCJK) else { result.append(line); continue }
            let x0 = max(0, Int(r.minX)), x1 = min(frame.width, Int(r.maxX)), y0 = max(0, Int(r.minY + size * 0.15)), y1 = min(frame.height, Int(r.maxY - size * 0.15))
            guard x1 > x0, y1 > y0 else { result.append(line); continue }
            var parts: [(Int, Int)] = [], empty = Int.max
            for x in x0..<x1 {
                var low = 255, high = 0
                for y in y0..<y1 { let l = Int(frame.luma[y * frame.width + x]); low = min(low, l); high = max(high, l) }
                if high - low < 24 { if empty < .max { empty += 1 }; continue }
                if empty == .max || CGFloat(empty) > size { parts.append((x, x + 1)) } else { parts[parts.count - 1].1 = x + 1 }
                empty = 0
            }
            let spaces = line.text.split(whereSeparator: \.isWhitespace).count
            guard (4...12).contains(parts.count), spaces < parts.count, parts.allSatisfy({ CGFloat($0.1 - $0.0) > size * 0.9 }) else { result.append(line); continue }
            isDone = true
            let whole = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
            let areas = parts.map { CGRect(x: CGFloat($0.0) - size * 0.45, y: r.minY - size * 0.6, width: CGFloat($0.1 - $0.0) + size * 0.9, height: size * 2.2).integral.intersection(whole) }
            let found = try readTogether(frame, areas, language).map { $0.filter { abs($0.rect.midY - r.midY) < size * 0.4 } }
            // Every one of them, or it stays as it was.
            if found.allSatisfy({ !$0.isEmpty }) { result += found.joined() } else { result.append(line) }
        }
        return result
    }

    /// Now and then one line is recognised as two, with a letter between them that neither has.
    /// Seen on its own it is read in one go.
    @available(macOS 15, *)
    private static func mended(_ lines: [ReadLine], _ frame: CapturedFrame, _ area: CGRect, _ language: String) throws -> [ReadLine] {
        var pairs: [(Int, Int)] = []
        for i in lines.indices { for j in lines.indices where i != j {
            let a = lines[i].rect, b = lines[j].rect, size = min(a.height, b.height), gap = b.minX - a.maxX
            guard gap > size * 0.2, gap < size * 1.7, abs(a.midY - b.midY) < size * 0.2, abs(a.height - b.height) < size * 0.25, size > 8 else { continue }
            let y0 = max(0, Int(a.minY + size * 0.15)), y1 = min(frame.height, Int(a.maxY - size * 0.15))
            let inked = (max(0, Int(a.maxX))..<min(frame.width, Int(b.minX))).reduce(0) { sum, x in
                let first = Int(frame.luma[y0 * frame.width + x])
                return sum + ((y0..<y1).contains { abs(Int(frame.luma[$0 * frame.width + x]) - first) > 40 } ? 1 : 0)
            }
            if CGFloat(inked) > size * 0.25 { pairs.append((i, j)) }
        } }
        // No word begins with a long vowel or a small letter: "-コード" of "エラーコード".
        let begun = lines.indices.filter { i in
            let text = lines[i].text, r = lines[i].rect
            guard let first = text.first, "-－ーッャュョァィゥェォ".contains(first), let next = text.dropFirst().first, ("\u{30A0}"..."\u{30FF}").contains(next), r.height > 8, r.minX > area.minX + r.height else { return false }
            let y0 = max(0, Int(r.minY + r.height * 0.15)), y1 = min(frame.height, Int(r.maxY - r.height * 0.15))
            guard y1 > y0, Int(r.minX) < frame.width else { return false }
            return (Int(r.minX - r.height)..<Int(r.minX)).contains { x in (y0..<y1).contains { abs(Int(frame.luma[$0 * frame.width + x]) - Int(frame.luma[y0 * frame.width + x])) > 40 } }
        }.prefix(3)
        // A name and the message under it can be taken for one line, together with the picture on their left.
        let double = lines.indices.filter { lines[$0].isTwoRows(frame, besidePicture: true) }.prefix(2)
        guard !pairs.isEmpty || !begun.isEmpty || !double.isEmpty else { return lines }
        let some = Array(pairs.prefix(5)) + begun.map { ($0, $0) } + double.map { ($0, $0) }
        let areas = some.map { i, j -> CGRect in
            if double.contains(i) {
                let r = lines[i].rect
                return CGRect(x: r.minX + r.height, y: r.minY - r.height * 0.1, width: r.width - r.height * 0.6, height: r.height * 1.2).integral.intersection(area)
            }
            let r = lines[i].rect.union(lines[j].rect), size = lines[i].rect.height, more = i == j && begun.contains(i) ? size * 5 : 0
            return CGRect(x: r.minX - more, y: r.minY, width: r.width + more, height: r.height).insetBy(dx: -size, dy: -size * 0.6).integral.intersection(area)
        }
        var gone: Set<Int> = [], new: [ReadLine] = []
        for (pair, found) in zip(some, try readTogether(frame, areas, language)) {
            let whole = lines[pair.0].rect.union(lines[pair.1].rect)
            guard !gone.contains(pair.0), !gone.contains(pair.1) else { continue }
            if double.contains(pair.0) {
                let rows = found.filter { $0.confidence > 0.25 && $0.rect.height < lines[pair.0].rect.height * 0.7 }
                if Set(rows.map { $0.rect.midY < lines[pair.0].rect.midY }).count == 2 { gone.insert(pair.0); new += rows }
                continue
            }
            if pair.0 == pair.1 {
                let own = lines[pair.0]
                func tail(_ text: String) -> String { String(text.filter { $0.isLetter && $0 != "ー" }) }
                if let one = found.first(where: { abs($0.rect.maxX - own.rect.maxX) < own.rect.height * 0.7 && abs($0.rect.midY - own.rect.midY) < own.rect.height * 0.4 }),
                   tail(one.text).count > tail(own.text).count, tail(one.text).hasSuffix(tail(own.text).suffix(3)) { gone.insert(pair.0); new.append(one) }
                continue
            }
            guard
                  let one = found.first(where: { abs($0.rect.minX - whole.minX) < whole.height * 0.5 && abs($0.rect.maxX - whole.maxX) < whole.height * 0.5 && abs($0.rect.midY - whole.midY) < whole.height * 0.4 }),
                  one.text.count > lines[pair.0].text.count + lines[pair.1].text.count else { continue }
            gone.formUnion([pair.0, pair.1])
            new.append(one)
        }
        return lines.indices.filter { !gone.contains($0) }.map { lines[$0] } + new
    }

    /// Not sure of a sentence, it can have left out a letter, and another is as wide as two: "おいで" for "お揃いで".
    /// The line is read again while the page goes on without it.
    @available(macOS 15, *)
    private static func doubted(_ lines: [ReadLine], _ frame: CapturedFrame, _ area: CGRect, _ language: String) -> [ReadLine] {
        func letters(_ text: String) -> [Character] { text.filter { ScreenReader.isCJK($0) && $0.isLetter } }
        let unsure = lines.indices.filter { i in
            let line = lines[i], text = line.text
            guard line.confidence > 0.25, line.confidence < 0.6, line.rect.height > 12, letters(text).count > 6, !text.contains(where: \.isWhitespace) else { return false }
            let boxes = text.indices.filter { ScreenReader.isCJK(text[$0]) || !text[$0].isASCII }.compactMap { i in line.box(i..<text.index(after: i)).map { (box: $0, isLetter: text[i].isLetter) } }
            guard let widest = boxes.max(by: { $0.box.width < $1.box.width }) else { return false }
            let em = boxes.map(\.box.width).sorted()[boxes.count / 2]
            // An emoji is read as some sign, whose box then has the last letter before it as well.
            return widest.box.width > em * (widest.isLetter ? 2.3 : 1.7) && holdsTwo(widest.box, em, frame)
        }.prefix(2)
        var lines = lines
        for i in unsure {
            let own = lines[i], size = own.rect.height, place = own.rect.insetBy(dx: -size, dy: -size * 0.6).integral.intersection(area)
            nonisolated(unsafe) let frame = frame
            lines[i].second = ReadLine.Later {
                let old = letters(own.text)
                guard let one = try? readKept(frame, place, language).first(where: { $0.confidence > 0.9 && isSame($0.rect, own.rect) && abs($0.rect.width - own.rect.width) < size * 0.7 }) else { return nil }
                // At most the letter that an emoji was taken for is missing now.
                let change = letters(one.text).difference(from: old)
                return !change.insertions.isEmpty && change.insertions.count < 3 && change.removals.count < 2 && change.removals.count <= change.insertions.count ? one.withFootnotes(frame) : nil
            }
        }
        return lines
    }

    /// Two letters with only a little space between them. The last box of a line is often as wide, but half empty.
    private static func holdsTwo(_ box: CGRect, _ em: CGFloat, _ frame: CapturedFrame) -> Bool {
        let y0 = max(0, Int(box.minY + box.height * 0.1)), y1 = min(frame.height, Int(box.maxY - box.height * 0.1))
        guard y1 > y0 else { return false }
        var letters: [(from: Int, to: Int)] = []
        for x in max(0, Int(box.minX - em * 0.2))..<min(frame.width, Int(box.maxX + em * 0.2)) {
            let first = Int(frame.luma[y0 * frame.width + x])
            guard (y0..<y1).contains(where: { abs(Int(frame.luma[$0 * frame.width + x]) - first) > 24 }) else { continue }
            if let last = letters.last, last.to == x { letters[letters.count - 1].to = x + 1 } else { letters.append((x, x + 1)) }
        }
        let whole = letters.filter { CGFloat($0.to - $0.from) > em * 0.6 }
        return zip(whole, whole.dropFirst()).contains { CGFloat($1.from - $0.to) < em * 0.3 }
    }

    /// The newer interface prepares its own models.
    static func warmUp(_ image: CGImage, _ language: String) {
        try? kept.with(language) { try VNImageRequestHandler(cgImage: image, options: [:]).perform([$0]) }
        guard #available(macOS 15, *) else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached { _ = try? await recognise(image, CGRect(x: 0, y: 0, width: 1, height: 1), 0.05, language); done.signal() }
        done.wait()
    }

    private static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        return !shared.isNull && shared.height > min(a.height, b.height) * 0.5 && shared.width > min(a.width, b.width) * 0.5
    }

    private static func place(_ box: CGRect, _ area: CGRect) -> CGRect {
        CGRect(x: area.minX + box.minX * area.width, y: area.minY + (1 - box.maxY) * area.height, width: box.width * area.width, height: box.height * area.height)
    }

    private static func smallest(_ frame: CapturedFrame, _ area: CGRect) -> Float { Float(0.004 * Double(frame.height) / area.height) }

    /// What the strips had, collected from several threads.
    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [Int: [ReadLine]] = [:], error: Error?
        func add(_ new: [ReadLine], _ index: Int) { lock.withLock { lines[index] = new } }
        func fail(_ error: Error) { lock.withLock { self.error = error } }
        func all(_ count: Int) throws -> [[ReadLine]] {
            try lock.withLock {
                if let error { throw error }
                return (0..<count).map { lines[$0] ?? [] }
            }
        }
    }

    private struct Strip: @unchecked Sendable { let image: CGImage, area: CGRect, smallest: Float }

    @available(macOS 15, *)
    private static func readTogether(_ frame: CapturedFrame, _ areas: [CGRect], _ language: String) throws -> [[ReadLine]] {
        // One small part at a time is quickest with a request that is kept: the newer interface needs
        // a sixteenth of a second more for each, but it reads several at the same time.
        if areas.count == 1 || areas.count < 4 && areas.allSatisfy({ $0.height < 100 }) { return try areas.map { try readKept(frame, $0, language) } }
        let results = Results(), all = DispatchGroup()
        for (index, area) in areas.enumerated() {
            guard let image = frame.cgImage(area).map({ frame.isCoarse ? enlarged($0) : $0 }) else { continue }
            let strip = Strip(image: image, area: area, smallest: smallest(frame, area))
            all.enter()
            Task.detached(priority: .userInitiated) {
                do { results.add(try await recognise(strip.image, strip.area, strip.smallest, language), index) } catch { results.fail(error) }
                all.leave()
            }
        }
        all.wait()
        return try results.all(areas.count)
    }

    /// Small letters on a display that isn't Retina are read better twice as large.
    private static func enlarged(_ image: CGImage) -> CGImage {
        guard let space = image.colorSpace,
              let c = CGContext(data: nil, width: image.width * 2, height: image.height * 2, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return image }
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
        return c.makeImage() ?? image
    }

    @available(macOS 15, *)
    private static func recognise(_ image: CGImage, _ area: CGRect, _ smallest: Float, _ language: String) async throws -> [ReadLine] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeightFraction = smallest
        if language == "auto" {
            request.automaticallyDetectsLanguage = true
            request.usesLanguageCorrection = true
        } else {
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = [Locale.Language(identifier: language), Locale.Language(identifier: "en-US")]
            request.usesLanguageCorrection = true
        }
        return try await request.perform(on: image).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string
            let raw = { (range: Range<String.Index>) in candidate.boundingBox(for: range).map { place($0.boundingBox.cgRect, area) } }
            return ReadLine(text: text, confidence: candidate.confidence, rect: place(observation.boundingBox.cgRect, area), box: onTime(text, raw))
        }
    }

    /// With correction on, the box of a letter lies almost a letter late: it begins two steps of
    /// the recogniser too far and ends three. One step is as much as two neighbours overlap.
    static func onTime(_ text: String, _ raw: @escaping (Range<String.Index>) -> CGRect?) -> (Range<String.Index>) -> CGRect? {
        let some = Array(text.indices.prefix(9))
        let overlaps = zip(some, some.dropFirst()).compactMap { a, b -> CGFloat? in
            guard let one = raw(a..<b), let two = raw(b..<text.index(after: b)) else { return nil }
            return one.maxX - two.minX
        }.sorted()
        let step = overlaps.isEmpty ? 0 : overlaps[overlaps.count / 2]
        guard step > 0.5 else { return raw }
        return { range in
            guard let box = raw(range) else { return nil }
            let start = range.lowerBound == text.startIndex ? box.minX : box.minX - step * 2
            let end = range.upperBound == text.endIndex ? box.maxX : box.maxX - step * 3
            return CGRect(x: start, y: box.minY, width: max(1, end - start), height: box.height)
        }
    }

    /// The older interface, before macOS 15 the only one.
    private final class Kept: @unchecked Sendable {
        let lock = NSLock()
        /// Those that aren't in use. Two readers at the same time need one each.
        var requests: [String: [VNRecognizeTextRequest]] = [:]

        func with<T>(_ language: String, _ work: (VNRecognizeTextRequest) throws -> T) rethrows -> T {
            let request = lock.withLock { requests[language]?.popLast() } ?? makeRequest(language)
            defer { lock.withLock { requests[language, default: []].append(request) } }
            return try work(request)
        }
    }
    private static let kept = Kept()

    private static func readKept(_ frame: CapturedFrame, _ area: CGRect, _ language: String) throws -> [ReadLine] {
        guard let image = frame.cgImage(area).map({ frame.isCoarse ? enlarged($0) : $0 }) else { return [] }
        return try kept.with(language) { request in
            request.minimumTextHeight = smallest(frame, area)
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return (request.results ?? []).compactMap { observation in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                let raw = { (range: Range<String.Index>) in (try? candidate.boundingBox(for: range)).map { place($0.boundingBox, area) } }
                return ReadLine(text: candidate.string, confidence: candidate.confidence, rect: place(observation.boundingBox, area), box: onTime(candidate.string, raw))
            }
        }
    }

    static func makeRequest(_ language: String) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = language == "auto"
        if language != "auto" { request.recognitionLanguages = [language, "en-US"] }
        request.usesLanguageCorrection = true
        return request
    }
}

extension CapturedFrame {
    /// A display at normal size: Retina ones have more rows than this.
    var isCoarse: Bool { height < 1700 }
}
