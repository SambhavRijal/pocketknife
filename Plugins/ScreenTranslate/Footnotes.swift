import Foundation

extension ReadLine {
    /// The brackets of a small raised "[2]" are easily read as ones, or not at all: "2259万[2]"
    /// became "2259万121", another number. Its place gives it away: it begins above the letters beside
    /// it and ends well above their feet. The 61 of "61位" doesn't. Then it gets its brackets back.
    func withFootnotes(_ frame: CapturedFrame) -> ReadLine {
        let opening = "[［1lI|｜「", closing = "]］1lI|｜」"
        var all = Array(text)
        let places = Array(text.indices)
        func isPart(_ c: Character) -> Bool { c.isASCII && c.isNumber || opening.contains(c) || closing.contains(c) }
        guard all.count > 2, all.contains(where: { $0.isASCII && $0.isNumber }) else { return self }
        func box(_ i: Int) -> CGRect? { self.box(places[i]..<text.index(after: places[i])) }
        func letter(_ i: Int) -> Range<Int>? { box(i).flatMap { ink($0.minX + $0.width * 0.2, $0.maxX - $0.width * 0.2, frame) } }
        func isRaised(_ own: Range<Int>, _ line: Range<Int>, _ next: Range<Int>) -> Bool {
            let size = CGFloat(line.count)
            return CGFloat(line.upperBound - own.upperBound) >= max(3, size * 0.17) && CGFloat(max(line.lowerBound, next.lowerBound) - own.lowerBound) >= max(2, size * 0.1)
        }

        // A comma hangs below the digits on both sides of it, a point doesn't: "35.703" was 35,703.
        var hasComma = false
        for i in all.indices.dropFirst().dropLast(3) where all[i] == "." && all[i - 1].isNumber && all[i + 1...i + 3].allSatisfy(\.isNumber) && (i + 4 == all.count || !all[i + 4].isNumber) {
            guard let one = letter(i - 1), let two = letter(i + 1), let a = box(i - 1), let b = box(i + 1), abs(one.upperBound - two.upperBound) < 2,
                  let between = ink(a.maxX - a.width * 0.2, b.minX + b.width * 0.2, frame), between.upperBound - max(one.upperBound, two.upperBound) >= max(2, one.count / 10) else { continue }
            all[i] = ","; hasComma = true
        }

        var marks: [(Range<Int>, String)] = [], i = 1
        while i < all.count {
            // Letters with a tail end lower than the digits after them.
            guard isPart(all[i]), !isPart(all[i - 1]), !"gjpqyQ".contains(all[i - 1]) else { i += 1; continue }
            var end = i, start = i, before = i - 1
            while end < all.count, isPart(all[end]) { end += 1 }
            i = end
            // Right behind a number, as in "35,703[6]", it is what stands higher than the first digit.
            if !all[before].isLetter {
                before = start
                guard end - start > 2, let one = letter(start) else { continue }
                start = end
                while start > before + 1, let own = letter(start - 1), isRaised(own, one, one) { start -= 1 }
            }
            let group = start..<end
            // Two of them: "[14][15]" is read as "114］［151", "[17][18]" as "［171018］". Brackets go down further than digits.
            if (6...9).contains(group.count), let line = letter(before) {
                let own = Array(all[group]), inks = group.map(letter)
                guard let feet = inks.compactMap({ $0?.upperBound }).min(), inks.allSatisfy({ $0.map { isRaised($0, line, line) } ?? false }),
                      opening.contains(own[0]), closing.contains(own[own.count - 1]) else { continue }
                func isBracket(_ i: Int) -> Bool { inks[i]!.upperBound - feet >= max(2, line.count / 10) }
                let middle = (2..<own.count - 2).filter(isBracket)
                var parts: [ArraySlice<Character>] = []
                if let k = middle.first(where: { middle.contains($0 + 1) && "]］10lI|".contains(own[$0]) }) { parts = [own[1..<k], own[(k + 2)..<(own.count - 1)]] }
                else if let k = own.indices.dropFirst(2).first(where: { "[［".contains(own[$0]) }), k < own.count - 2 { parts = [own[1..<k], own[(k + 1)..<(own.count - 1)]] }
                guard parts.count == 2, parts.allSatisfy({ (1...3).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { continue }
                marks.append((group, String(parts[0]) + "]［" + String(parts[1])))
                continue
            }
            guard (2...5).contains(group.count) else { continue }
            var core = all[group]
            let hasClosing = closing.contains(core.last!)
            if hasClosing { core.removeLast() }
            guard hasClosing else { continue }
            if core.count > 1, opening.contains(core.first!) { core.removeFirst() }
            let isWhole = "[［".contains(all[group.lowerBound]) && ("]］".contains(all[end - 1]) || end < all.count && "】)）".contains(all[end]))
            guard !isWhole, (1...3).contains(core.count), core.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let first = box(core.startIndex), let last = box(core.endIndex - 1),
                  let own = ink(first.minX + first.width * 0.2, last.maxX - last.width * 0.2, frame),
                  let line = letter(before), isRaised(own, line, end < all.count && all[end].isLetter ? letter(end) ?? line : line) else { continue }
            marks.append((group, String(core)))
        }
        guard !marks.isEmpty || hasComma else { return self }

        // Each new letter stands somewhere in the place of the old ones.
        var new = "", spots: [CGRect?] = [], at = 0
        for (group, core) in marks {
            for k in at..<group.lowerBound { new.append(all[k]); spots.append(box(k)) }
            let mark = "［" + core + "]", boxes = group.compactMap(box)
            guard let whole = boxes.first.map({ boxes.reduce($0) { $0.union($1) } }) else { return self }
            let each = whole.width / CGFloat(mark.count)
            for (k, c) in mark.enumerated() { new.append(c); spots.append(CGRect(x: whole.minX + each * CGFloat(k), y: whole.minY, width: each, height: whole.height)) }
            at = group.upperBound
        }
        for k in at..<all.count { new.append(all[k]); spots.append(box(k)) }
        guard new.count == spots.count else { return self }
        var line = ReadLine(text: new, confidence: confidence, rect: rect) { [new, spots] range in
            let from = new.distance(from: new.startIndex, to: range.lowerBound), to = new.distance(from: new.startIndex, to: range.upperBound)
            guard from < to, spots.indices.contains(from), to <= spots.count else { return nil }
            let all = spots[from..<to].compactMap { $0 }
            return all.first.map { all.reduce($0) { $0.union($1) } }
        }
        line.isShortened = isShortened; line.starts = starts
        return line
    }

    /// From the highest to the lowest row with something in it between two columns.
    private func ink(_ from: CGFloat, _ to: CGFloat, _ frame: CapturedFrame) -> Range<Int>? {
        let x0 = max(0, Int(from)), x1 = min(frame.width, Int(to)), y0 = max(0, Int(rect.minY)), y1 = min(frame.height, Int(rect.maxY))
        guard x1 - x0 > 1, y1 - y0 > 4 else { return nil }
        var counts = [Int](repeating: 0, count: 256)
        for y in y0..<y1 { for x in x0..<x1 { counts[Int(frame.luma[y * frame.width + x])] += 1 } }
        let ground = counts.indices.max { counts[$0] < counts[$1] } ?? 0
        let rows = (y0..<y1).filter { y in (x0..<x1).contains { abs(Int(frame.luma[y * frame.width + $0]) - ground) > 60 } }
        return rows.first.map { $0..<rows.last! + 1 }
    }
}
