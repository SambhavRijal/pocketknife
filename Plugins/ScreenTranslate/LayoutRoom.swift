import CoreGraphics
import Foundation

/// What is around a text, found from the pixels: where its card or picture ends, and the button
/// it stands in. A translation never leaves the first, and may stretch the second.
struct Surroundings {
    /// Edges of the picture, card or bubble. nil: none near enough to matter.
    var left: CGFloat?, right: CGFloat?, top: CGFloat?, bottom: CGFloat?

    init() {}

    /// `rect` is one line of text and `base` the colour behind it.
    init(_ rect: CGRect, _ base: PixelColor, _ frame: CapturedFrame) {
        let w = frame.width, h = frame.height, size = rect.height
        let far = Int(size * 60), x0 = Int(rect.minX), x1 = Int(rect.maxX), y0 = Int(rect.minY), y1 = Int(rect.maxY)
        guard x1 - x0 > 4, y1 - y0 > 4 else { return }
        frame.bgra.withUnsafeBufferPointer { p in
            func isBase(_ x: Int, _ y: Int) -> Bool { let i = (y * w + x) * 4; return PixelColor((p[i], p[i + 1], p[i + 2])).distance(to: base) <= 16 }
            // The empty rows above and below the letters go on to where the card ends, whatever stands beside the text.
            var rows: [Int] = []
            for part: CGFloat in [0.1, 0.18, 0.28, 0.4, 0.55] {
                let away = Int(size * part)
                rows += [y0 - away - 1, y1 + away].filter { $0 >= 0 && $0 < h }
            }
            func across(_ step: Int) -> Int? {
                var best: Int?
                for y in rows {
                    // From the end of the line, or from further in if that is already outside.
                    let starts: [Int] = step > 0 ? [x1 - 2, x1 - Int(size * 1.5), (x0 + x1) / 2] : [x0 + 2, x0 + Int(size * 1.5), (x0 + x1) / 2]
                    for start in starts where start >= 0 && start < w && isBase(start, y) {
                        var x = start
                        while x + step >= 0, x + step < w, abs(x - start) < far, isBase(x + step, y) { x += step }
                        if x + step < 0 || x + step >= w || abs(x - start) >= far { return nil }
                        if best == nil || (x - best!) * step > 0 { best = x }
                    }
                }
                guard let end = best else { return nil }
                // An edge is one over the whole height of the line and a little more.
                let from = max(0, y0 - Int(size * 0.2)), to = min(h, y1 + Int(size * 0.2))
                for d in 1...3 {
                    let x = end + d * step
                    guard x >= 0, x < w else { return nil }
                    let off = (from..<to).reduce(0) { $0 + (isBase(x, $1) ? 0 : 1) }
                    if off * 100 >= (to - from) * 94 { return end }
                }
                return nil
            }
            func along(_ step: Int) -> Int? {
                var best: Int?
                var columns: [Int] = (1..<12).map { x0 + (x1 - x0) * $0 / 12 }
                for part: CGFloat in [0.12, 0.3] { columns += [x0 - Int(size * part), x1 + Int(size * part)] }
                for x in columns where x >= 0 && x < w {
                    for start in [(y0 + y1) / 2, step > 0 ? y1 - 2 : y0 + 1] where start >= 0 && start < h && isBase(x, start) {
                        var y = start
                        while y + step >= 0, y + step < h, abs(y - start) < Int(size * 1.6), isBase(x, y + step) { y += step }
                        if y + step < 0 || y + step >= h || abs(y - start) >= Int(size * 1.6) { return nil }
                        if best == nil || (y - best!) * step > 0 { best = y }
                    }
                }
                guard let end = best else { return nil }
                for d in 1...3 {
                    let y = end + d * step
                    guard y >= 0, y < h else { return nil }
                    let off = (max(0, x0)..<min(w, x1)).reduce(0) { $0 + (isBase($1, y) ? 0 : 1) }
                    if off * 100 >= (x1 - x0) * 90 { return end }
                }
                return nil
            }
            /// The edge of a round picture is somewhere else in every row, with the page behind all of them.
            func round(_ step: Int) -> Int? {
                let from = step > 0 ? x1 : x0 - 1, most = Int(size * 1.3), wide = Int(size * 1.5)
                func pixel(_ x: Int, _ y: Int) -> PixelColor { let i = (y * w + x) * 4; return PixelColor((p[i], p[i + 1], p[i + 2])) }
                guard from + (most + wide) * step >= 0, from + (most + wide) * step < w, y0 >= 0, y1 < h else { return nil }
                let page = pixel(from + (most + wide / 2) * step, (y0 + y1) / 2)
                guard page.distance(to: base) > 16 else { return nil }
                var ends: [Int] = []
                for y in [y0, (y0 * 3 + y1) / 4, (y0 + y1) / 2, (y0 + y1 * 3) / 4, y1 - 1] {
                    var n = most + wide
                    while n > -Int(size), pixel(from + (n - 1) * step, y).distance(to: page) <= 6 { n -= 1 }
                    guard n < most else { return nil }
                    ends.append(n)
                }
                return from + (ends.min()! - 1) * step
            }
            right = (across(1) ?? round(1)).map { CGFloat($0 + 1) }
            left = (across(-1) ?? round(-1)).map { CGFloat($0) }
            bottom = along(1).map { CGFloat($0 + 1) }
            top = along(-1).map { CGFloat($0) }
        }
    }

    /// Whether letters run into an edge, so part of them is missing.
    static func touches(_ rect: CGRect, _ base: PixelColor, _ frame: CapturedFrame, share: Int = 5) -> Bool {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        guard !r.isNull else { return false }
        var ink = 0
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) {
            let i = (y * frame.width + x) * 4
            if PixelColor((frame.bgra[i], frame.bgra[i + 1], frame.bgra[i + 2])).distance(to: base) > 60 { ink += 1 }
        } }
        return ink * 100 > Int(r.width * r.height) * share
    }
}

/// A button or badge that can be made wider: its two ends stay as they are, and one empty column
/// of it is repeated in between. So borders, round corners, shadows and gradients stay the same.
struct StretchBox {
    /// Its outline, border included.
    var rect: CGRect
    /// The rows it is drawn in, with its shadow.
    var rows: Range<Int>
    /// How much of its shadow is beside it.
    var rim: Int
    /// An empty column in front of the words and one after them.
    var before: Int, after: Int
    /// Free page beside it, up to a proper distance from whatever comes next.
    var freeLeft: Int, freeRight: Int
    /// What stands in front of it may need to grow too, so neither takes more than about half.
    var usableLeft: Int { freeLeft * 45 / 100 }

    init?(_ rect: CGRect, _ base: PixelColor, _ frame: CapturedFrame) {
        let w = frame.width, h = frame.height, size = rect.height
        guard size > 8, rect.minX > 4, rect.maxX < CGFloat(w) - 4 else { return nil }
        let found: StretchBox? = frame.bgra.withUnsafeBufferPointer { p in
            func pixel(_ x: Int, _ y: Int) -> PixelColor { let i = (y * w + x) * 4; return PixelColor((p[i], p[i + 1], p[i + 2])) }
            let mid = Int(rect.midY)
            // The empty columns beside the words, with the colours the button has there from top to bottom.
            func isPlain(_ x: Int) -> Bool {
                guard x > 0, x < w - 1 else { return false }
                return (Int(rect.minY) + 1..<Int(rect.maxY)).allSatisfy { y in y < 1 || y >= h || pixel(x, y).distance(to: pixel(x, max(0, y - 1))) <= 14 } && pixel(x, mid).distance(to: base) <= 48
            }
            guard let before = (1...max(3, Int(size * 0.4))).map({ Int(rect.minX) - $0 }).first(where: isPlain),
                  let after = (0...max(3, Int(size * 0.4))).map({ Int(rect.maxX) + $0 }).first(where: isPlain) else { return nil }
            // Outwards to its border: the first jump in colour.
            func reach(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int, _ most: Int) -> Int? {
                var x = x, y = y, n = 0
                while n <= most {
                    let nx = x + dx, ny = y + dy
                    guard nx > 1, nx < w - 2, ny > 1, ny < h - 2 else { return nil }
                    if pixel(nx, ny).distance(to: pixel(x, y)) > 14 { return n }
                    x = nx; y = ny; n += 1
                }
                return nil
            }
            let wide = Int(size * 2.2), high = Int(size * 1.7)
            guard let l = reach(before, mid, -1, 0, wide), let r = reach(after, mid, 1, 0, wide),
                  let u = reach(after, mid, 0, -1, high), let d = reach(after, mid, 0, 1, high), let u2 = reach(before, mid, 0, -1, high), let d2 = reach(before, mid, 0, 1, high),
                  abs(u - u2) <= 2, abs(d - d2) <= 2, abs(u - d) <= max(4, Int(size * 0.35)) else { return nil }
            var box = CGRect(x: before - l, y: mid - u, width: after + r - (before - l) + 1, height: u + d + 1)
            guard box.width > box.height * 0.9, box.height > size * 0.95 else { return nil }
            // The page around it: one colour right outside of the border, or outside of the shadow.
            func pageAt(_ d: Int) -> PixelColor? {
                let x0 = Int(box.minX) - d, x1 = Int(box.maxX) + d - 1, y0 = Int(box.minY) - d, y1 = Int(box.maxY) + d - 1
                guard x0 > 0, y0 > 0, x1 < w, y1 < h else { return nil }
                let c = pixel(x0, mid)
                var count = 0, off = 0
                func check(_ x: Int, _ y: Int) { count += 1; if pixel(x, y).distance(to: c) > 6 { off += 1 } }
                for x in x0...x1 { check(x, y0); check(x, y1) }
                for y in y0...y1 { check(x0, y); check(x1, y) }
                return off * 50 <= count ? c : nil
            }
            guard let away = (2...max(4, Int(box.height * 0.35))).first(where: { pageAt($0) != nil }), let page = pageAt(away) else { return nil }
            func isBorder(_ x: Int, _ y: Int) -> Bool { pixel(x, y).distance(to: page) > 6 }
            // The border itself belongs to it.
            while box.minX > 1, away > 1, isBorder(Int(box.minX) - 1, mid), Int(box.minX) > before - l - away { box.origin.x -= 1; box.size.width += 1 }
            while isBorder(Int(box.maxX), mid), Int(box.maxX) < after + r + away { box.size.width += 1 }
            let rim = away
            let rows = max(0, Int(box.minY) - rim - 1)..<min(h, Int(box.maxY) + rim + 1)
            func free(_ from: Int, _ step: Int) -> Int {
                let most = Int(size * 14), pad = max(1, Int(size * 0.1))
                for n in 0..<most {
                    let x = from + n * step
                    guard x >= 0, x < w else { return max(0, n - Int(size * 0.5)) }
                    if !(max(0, Int(box.minY) - pad)..<min(h, Int(box.maxY) + pad)).allSatisfy({ pixel(x, $0).distance(to: page) <= 6 }) {
                        // As far from the next thing as it was, or at least a little.
                        return max(0, min(n * 55 / 100 - 2, n - max(4, min(n, Int(size * 0.6)))))
                    }
                }
                return most
            }
            return StretchBox(rect: box, rows: rows, rim: rim, before: before, after: after, freeLeft: free(Int(box.minX) - rim - 1, -1), freeRight: free(Int(box.maxX) + rim, 1))
        }
        guard let found else { return nil }
        self = found
    }

    private init(rect: CGRect, rows: Range<Int>, rim: Int, before: Int, after: Int, freeLeft: Int, freeRight: Int) {
        self.rect = rect; self.rows = rows; self.rim = rim; self.before = before; self.after = after; self.freeLeft = freeLeft; self.freeRight = freeRight
    }
}
