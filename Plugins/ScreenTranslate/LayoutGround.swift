import CoreGraphics
import Foundation

/// Text that stands across two colours, or on a gradient. The colours behind it are worked out
/// first; then it is read and measured as if they were one, and drawn on what is really there.
struct UnevenGround: @unchecked Sendable {
    let x: Int, y: Int, width: Int, height: Int
    /// What is behind the letters, B, G, R, A.
    let pixels: [UInt8]
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    /// The same picture with one colour behind each of these lines. Itself if all of them have that already.
    static func evened(_ frame: CapturedFrame, _ lines: [CGRect]) -> CapturedFrame {
        var found = [UnevenGround?](repeating: nil, count: lines.count), even = [[UInt8]](repeating: [], count: lines.count)
        _ = frame.bgra
        found.withUnsafeMutableBufferPointer { found in even.withUnsafeMutableBufferPointer { even in
            nonisolated(unsafe) let found = found, even = even
            DispatchQueue.concurrentPerform(iterations: lines.count) { i in
                // Between two lines of a paragraph each keeps its half.
                let own = lines[i], beside = lines.filter { $0.minX < own.maxX && $0.maxX > own.minX }
                let from = beside.filter { $0.midY < own.minY }.map { ($0.maxY + own.minY) / 2 }.max() ?? 0
                let to = beside.filter { $0.midY > own.maxY }.map { ($0.minY + own.maxY) / 2 }.min() ?? CGFloat(frame.height)
                if let (ground, pixels) = look(frame, own, Int(from)..<max(Int(from), Int(to))) { found[i] = ground; even[i] = pixels }
            }
        } }
        guard found.contains(where: { $0 != nil }) else { return frame }
        var pixels = frame.bgra, gray = frame.luma
        for (ground, own) in zip(found, even) {
            guard let g = ground else { continue }
            for row in 0..<g.height { for col in 0..<g.width {
                let i = (row * g.width + col) * 4, at = (g.y + row) * frame.width + g.x + col
                pixels[at * 4] = own[i]; pixels[at * 4 + 1] = own[i + 1]; pixels[at * 4 + 2] = own[i + 2]
                gray[at] = PixelColor((own[i], own[i + 1], own[i + 2])).luma
            } }
        }
        let result = CapturedFrame(frame, pixels, gray)
        result.grounds = found.compactMap { $0 }
        return result
    }

    private static func look(_ frame: CapturedFrame, _ line: CGRect, _ within: Range<Int>) -> (UnevenGround, [UInt8])? {
        let w = frame.width, h = frame.height, size = Int(line.height)
        let x0 = max(2, Int(line.minX)), x1 = min(w - 2, Int(line.maxX)), y0 = max(2, Int(line.minY)), y1 = min(h - 2, Int(line.maxY))
        guard size > 8, x1 - x0 > size, y1 - y0 > 6 else { return nil }
        return frame.bgra.withUnsafeBufferPointer { p -> (UnevenGround, [UInt8])? in
            func pixel(_ x: Int, _ y: Int) -> PixelColor { let i = (y * w + x) * 4; return PixelColor((p[i], p[i + 1], p[i + 2])) }
            // Most lines have one colour all around them.
            var ring: [PixelColor] = []
            for k in 0...16 { let x = x0 + (x1 - x0 - 1) * k / 16; ring.append(pixel(x, y0 - 1)); ring.append(pixel(x, y1)) }
            for k in 0...4 { let y = y0 + (y1 - y0 - 1) * k / 4; ring.append(pixel(x0 - 2, y)); ring.append(pixel(x1 + 1, y)) }
            guard ring.contains(where: { $0.distance(to: ring[0]) > 14 }) else { return nil }

            // The area around the line, as brightness only, and the letters taken out of it.
            let high = size * 9 / 10, wide = size * 12, r = max(2, size * 34 / 100)
            let ax = max(0, x0 - wide), bx = min(w, x1 + wide), ay = max(0, y0 - high), by = min(h, y1 + high), aw = bx - ax, ah = by - ay
            let lumas = ring.map { Int($0.luma) }.sorted(), low = lumas[lumas.count / 10], top = lumas[lumas.count * 9 / 10]
            var light = 0, dark = 0
            for y in y0..<y1 { for x in x0..<x1 { let l = Int(frame.luma[y * w + x]); if l > top + 40 { light += 1 } else if l < low - 40 { dark += 1 } } }
            let isLight = light > dark, ink = max(light, dark)
            guard ink * 100 > (x1 - x0) * (y1 - y0) * 4, ink > min(light, dark) * 4 else { return nil }
            // Colours are carried along as the place they come from.
            var from = [Int32](repeating: 0, count: aw * ah)
            for y in 0..<ah { for x in 0..<aw { from[y * aw + x] = Int32((ay + y) * w + ax + x) } }
            let luma = frame.luma
            luma.withUnsafeBufferPointer { l in
                func pass(_ towardsDark: Bool, _ isRow: Bool) {
                    var out = from
                    let n = isRow ? aw : ah, m = isRow ? ah : aw, step = isRow ? 1 : aw, line = isRow ? aw : 1
                    from.withUnsafeBufferPointer { a in out.withUnsafeMutableBufferPointer { o in
                        for j in 0..<m { for i in 0..<n {
                            var best = a[j * line + i * step]
                            for k in max(0, i - r)...min(n - 1, i + r) {
                                let c = a[j * line + k * step]
                                if towardsDark ? l[Int(c)] < l[Int(best)] : l[Int(c)] > l[Int(best)] { best = c }
                            }
                            o[j * line + i * step] = best
                        } }
                    } }
                    from = out
                }
                pass(isLight, true); pass(isLight, false); pass(!isLight, true); pass(!isLight, false)
            }
            func ground(_ x: Int, _ y: Int) -> PixelColor { let i = Int(from[(y - ay) * aw + x - ax]) * 4; return PixelColor((p[i], p[i + 1], p[i + 2])) }
            // A tag or marked word ends above and below the line. Two halves or a gradient don't.
            let pad = max(2, size * 3 / 10), t0 = max(ay, y0 - pad), t1 = min(by, y1 + pad)
            var bad = 0, columns = 0
            for x in stride(from: x0, to: x1, by: 3) {
                var jumps = 0, y = t0
                while y + 2 < t1 { if ground(x, y).distance(to: ground(x, y + 2)) > 24 { jumps += 1; y += 4 } else { y += 1 } }
                columns += 1; if jumps > 1 { bad += 1 }
            }
            guard bad * 8 <= columns else { return nil }
            for y in stride(from: y0, to: y1, by: 3) {
                var jumps = 0, x = x0
                while x + 2 < x1 { if ground(x, y).distance(to: ground(x + 2, y)) > 24 { jumps += 1; x += 4 } else { x += 1 } }
                guard jumps <= 3 else { return nil }
            }
            let middle = ground(x0, (y0 + y1) / 2) // the same for all lines of a paragraph
            var most = 0
            for k in 0...16 { for y in [y0, (y0 + y1) / 2, y1 - 1] { most = max(most, ground(x0 + (x1 - x0 - 1) * k / 16, y).distance(to: middle)) } }
            guard most > 14 else { return nil }

            // The page beside a cropped picture is no second half: no letter stands on it.
            var area = 0, own = 0, rest = 0
            for y in y0..<y1 { for x in x0..<x1 {
                let g = ground(x, y), isInk = pixel(x, y).distance(to: g) > 90
                if g.distance(to: middle) > most / 2 { area += 1; if isInk { own += 1 } } else if isInk { rest += 1 }
            } }
            guard min(area, (x1 - x0) * (y1 - y0) - area) * 10 > size * size * 6, own * 100 > area * 5, own * 100 < area * 60, rest * 100 > ((x1 - x0) * (y1 - y0) - area) * 5 else { return nil }

            // On in every direction until the colour jumps: there the card or button ends.
            var gx0 = x0 - 2, gx1 = x1 + 2, gy0 = max(ay, y0 - 1), gy1 = min(by, y1 + 1)
            func isSmooth(row y: Int, _ next: Int) -> Bool {
                var off = 0, all = 0
                for x in stride(from: x0, to: x1, by: 4) { all += 1; if ground(x, y).distance(to: ground(x, next)) > 12 { off += 1 } }
                return off * 10 <= all
            }
            while gy0 > max(ay, within.lowerBound), isSmooth(row: gy0, gy0 - 1) { gy0 -= 1 }
            while gy1 < min(by, within.upperBound), isSmooth(row: gy1 - 1, gy1) { gy1 += 1 }
            func isSmooth(column x: Int, _ next: Int) -> Bool {
                var off = 0, all = 0
                for y in stride(from: y0, to: y1, by: 2) { all += 1; if ground(x, y).distance(to: ground(next, y)) > 12 { off += 1 } }
                return off * 10 <= all
            }
            while gx0 > ax, isSmooth(column: gx0, gx0 - 1) { gx0 -= 1 }
            while gx1 < bx, isSmooth(column: gx1 - 1, gx1) { gx1 += 1 }

            // The colour of the letters, from where they stand out most.
            var sum = [0, 0, 0], n = 0, strongest = 0
            for y in y0..<y1 { for x in x0..<x1 { strongest = max(strongest, pixel(x, y).distance(to: ground(x, y))) } }
            for y in y0..<y1 { for x in x0..<x1 {
                let c = pixel(x, y)
                if c.distance(to: ground(x, y)) * 10 >= strongest * 8 { sum[0] += Int(c.b); sum[1] += Int(c.g); sum[2] += Int(c.r); n += 1 }
            } }
            guard n > 0, strongest > 90 else { return nil }
            let text = sum.map { Float($0) / Float(n) }, flat = middle.bytes
            let gw = gx1 - gx0, gh = gy1 - gy0
            var behind = [UInt8](repeating: 255, count: gw * gh * 4), even = behind
            for y in 0..<gh { for x in 0..<gw {
                let g = ground(gx0 + x, gy0 + y).bytes, c = pixel(gx0 + x, gy0 + y).bytes, i = (y * gw + x) * 4
                var dot: Float = 0, all: Float = 0
                for k in 0..<3 { let v = text[k] - Float(g[k]); dot += (Float(c[k]) - Float(g[k])) * v; all += v * v }
                let share = all > 0 ? max(0, min(1, dot / all)) : 0
                for k in 0..<3 {
                    behind[i + k] = g[k]
                    even[i + k] = UInt8(max(0, min(255, Float(flat[k]) + (text[k] - Float(flat[k])) * (share < 0.05 ? 0 : share))))
                }
            } }
            return (UnevenGround(x: gx0, y: gy0, width: gw, height: gh, pixels: behind), even)
        }
    }
}
