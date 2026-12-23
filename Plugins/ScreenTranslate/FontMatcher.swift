import AppKit
import CoreText

/// Picks the font that best reproduces the original, by drawing the original
/// words in each candidate and comparing the result with the screen.
enum FontMatcher {
    struct Match {
        var font: NSFont
        var isSerif: Bool
        /// Where the original letters start, end and stand, inside the ink map.
        var left: CGFloat, right: CGFloat, baseline: CGFloat
    }

    private static func candidates() -> [(NSFont, Bool)] {
        var list: [(NSFont, Bool)] = [NSFont.Weight.regular, .medium, .semibold, .bold]
            .map { (NSFont.systemFont(ofSize: 100, weight: $0), false) }
        let named: [(String, Bool)] = [
            ("HelveticaNeue", false), ("HelveticaNeue-Bold", false), ("ArialMT", false),
            ("Arial-BoldMT", false), ("Verdana", false), ("Georgia", true), ("Georgia-Bold", true),
            ("TimesNewRomanPSMT", true), ("TimesNewRomanPS-BoldMT", true), ("Menlo-Regular", false),
        ]
        list += named.compactMap { n in NSFont(name: n.0, size: 100).map { ($0, n.1) } }
        return list
    }

    /// `ink` is the first line cut from the screen: 0 = background, 255 = text.
    static func match(text: String, ink: [UInt8], width w: Int, height h: Int) -> Match {
        guard let target = tightBounds(ink, w, h) else { 
            return Match(font: .systemFont(ofSize: max(8, CGFloat(h) * 0.75)), isSerif: false,
                         left: 2, right: CGFloat(w) - 2, baseline: CGFloat(h) * 0.8)
        }
        var best = Match(font: .systemFont(ofSize: CGFloat(h) * 0.75), isSerif: false,
                         left: target.minX, right: target.maxX, baseline: target.maxY), bestScore = -1.0
        for (font, serif) in candidates() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            guard b.width > 1, b.height > 1 else { continue }
            let scale = target.width / b.width
            let tw = Int(target.width), th = Int(target.height)
            var drawn = [UInt8](repeating: 0, count: tw * th)
            drawn.withUnsafeMutableBytes { p in
                guard let c = CGContext(data: p.baseAddress, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                c.scaleBy(x: scale, y: scale)
                c.textPosition = CGPoint(x: -b.minX, y: -b.minY)
                c.setFillColor(gray: 1, alpha: 1)
                // Draw glyph paths, since the line itself carries black text.
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    let n = CTRunGetGlyphCount(run)
                    var glyphs = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n)
                    CTRunGetGlyphs(run, CFRange(), &glyphs)
                    CTRunGetPositions(run, CFRange(), &at)
                    let attributes = CTRunGetAttributes(run) as NSDictionary
                    let runFont = attributes[kCTFontAttributeName] as! CTFont
                    at = at.map { CGPoint(x: $0.x - b.minX, y: $0.y - b.minY) }
                    c.textPosition = .zero
                    CTFontDrawGlyphs(runFont, glyphs, at, n, c)
                }
            }
            var dot = 0.0, aa = 0.0, bb = 0.0
            for y in 0..<th {
                for x in 0..<tw {
                    let p = Double(drawn[y * tw + x])
                    let q = Double(ink[(y + Int(target.minY)) * w + x + Int(target.minX)])
                    dot += p * q; aa += p * p; bb += q * q
                }
            }
            let score = dot / max(1, (aa * bb).squareRoot())
            if score > bestScore {
                bestScore = score
                // Apps use whole pixel sizes; rounding removes measuring noise.
                best.font = NSFont(descriptor: font.fontDescriptor, size: (100 * scale).rounded()) ?? font
                best.isSerif = serif
                best.baseline = target.maxY + b.minY * scale
            }
        }
        return best
    }

    private static func tightBounds(_ ink: [UInt8], _ w: Int, _ h: Int) -> CGRect? {
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h { for x in 0..<w where ink[y * w + x] > 90 {
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        } }
        return x1 > x0 && y1 > y0 ? CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1) : nil
    }

    /// Same weight and style in the translated script.
    static func font(for match: Match, text: String, size: CGFloat) -> NSFont {
        let isDevanagari = text.unicodeScalars.contains { (0x900...0x97F).contains($0.value) }
        let base = NSFont(descriptor: match.font.fontDescriptor, size: size) ?? .systemFont(ofSize: size)
        guard isDevanagari else { return base }
        let weight = NSFontManager.shared.weight(of: match.font)
        let name = match.isSerif
            ? (weight >= 8 ? "DevanagariMT-Bold" : "DevanagariMT")
            : (weight >= 9 ? "KohinoorDevanagari-Bold" : weight >= 8 ? "KohinoorDevanagari-Semibold"
               : weight >= 6 ? "KohinoorDevanagari-Medium" : "KohinoorDevanagari-Regular")
        return NSFont(name: name, size: size) ?? base
    }
}
