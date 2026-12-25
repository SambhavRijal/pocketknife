import AppKit
import CoreText

/// Picks the font that best reproduces the original, by drawing the original words in each
/// candidate and comparing the result with the screen.
enum FontMatcher {
    enum Family: Hashable { case system, serif, named(String) }

    /// The system font comes in narrower letters as well: a little, and clearly.
    enum Width { case normal, close, narrow }

    struct Match: Hashable {
        var family: Family
        var weight: NSFont.Weight
        var size: CGFloat
        /// Where the original letters start and stand, inside the ink map.
        var left: CGFloat, baseline: CGFloat
        /// How much it looks like the original.
        var score = 0.0
    }

    /// Weights apps really use. The system font has them all, also for Chinese, Japanese and Korean.
    private static let weights: [NSFont.Weight] = [.light, .regular, .medium, .semibold, .bold, .heavy]
    private static let latinFamilies = ["Helvetica Neue", "Arial", "Verdana", "Georgia", "Times New Roman", "Menlo"]

    /// `ink` is the text cut from the screen: 0 = background, 255 = text.
    static func match(text: String, language: String?, ink: [UInt8], width w: Int, height h: Int) -> Match {
        guard let target = tightBounds(ink, w, h) else {
            return Match(family: .system, weight: .regular, size: max(8, CGFloat(h) * 0.75), left: 2, baseline: CGFloat(h) * 0.8)
        }
        let tw = Int(target.width), th = Int(target.height)
        var goal = [UInt8](repeating: 0, count: tw * th)
        for y in 0..<th {
            let from = (y + Int(target.minY)) * w + Int(target.minX)
            goal.replaceSubrange(y * tw..<(y + 1) * tw, with: ink[from..<from + tw])
        }
        let isCJK = text.contains { ScreenReader.isCJK($0) }
        // With many Latin letters in between, spacing differs too much between fonts to be sure of a serif.
        // Neither do a few small letters show enough of it.
        let native = text.filter { ScreenReader.isCJK($0) }.count
        let isPure = native * 10 > text.count * 7 && (h > 32 || native > 12)
        let families: [Family] = isCJK ? (isPure ? [.system, .serif] : [.system]) : ScreenReader.isCJKLanguage(language) && h <= 32 ? [.system] : [.system, .serif] + latinFamilies.map { .named($0) }

        // The smallest letters are mostly blur, so there a serif has to be much more likely.
        var best = Match(family: .system, weight: .regular, size: CGFloat(h) * 0.75, left: target.minX, baseline: target.maxY)
        var bestScore = -1.0
        for family in families {
            // Shape first, with an ordinary and a bold weight, then how heavy the strokes are.
            for candidate in originals(family, text, language) where candidate.weight == .regular || candidate.weight == .bold {
                guard let try1 = drawn(text, candidate.font, tw, th) else { continue }
                var a = 0.0, b = 0.0
                let score = lt_likeness(try1.pixels, goal, Int32(tw * th), &a, &b) + (family == .system ? (isCJK ? (h < 24 ? 0.16 : 0.08) : 0.07) : 0)
                guard score > bestScore else { continue }
                bestScore = score
                best.family = family
                best.size = try1.size
                best.baseline = target.maxY - try1.descent
            }
        }
        // How heavy the strokes are tells the weight, more surely than their shape.
        var closest = Double.infinity
        // Small letters are half edge, where a shade more or less can't be told: only regular or bold.
        let isSmall = best.size < 20
        for candidate in originals(best.family, text, language) where !isSmall || candidate.weight != .light && candidate.weight != .medium {
            guard let try1 = drawn(text, candidate.font, tw, th) else { continue }
            var a = 0.0, b = 0.0
            _ = lt_likeness(try1.pixels, goal, Int32(tw * th), &a, &b)
            // Most text is regular, so a doubtful measurement stays there.
            let off = abs(log(max(1, b) / max(1, a)) + (isSmall ? 0.06 : 0)) + (candidate.weight == .regular ? 0 : 0.02)
            if off < closest { closest = off; best.weight = candidate.weight }
        }
        best.score = bestScore
        // Apps use whole pixel sizes; rounding removes measuring noise.
        best.size = best.size.rounded()
        return best
    }

    /// Does this really show that character? Around 1 for text, near 0 for a picture.
    static func likeness(of character: Character, language: String?, ink: [UInt8], width w: Int, height h: Int) -> Double {
        guard let target = tightBounds(ink, w, h) else { return 0 }
        let tw = Int(target.width), th = Int(target.height)
        var goal = [UInt8](repeating: 0, count: tw * th)
        for y in 0..<th {
            let from = (y + Int(target.minY)) * w + Int(target.minX)
            goal.replaceSubrange(y * tw..<(y + 1) * tw, with: ink[from..<from + tw])
        }
        let text = String(character)
        return (originals(.system, text, language) + originals(.serif, text, language)).compactMap { candidate in
            guard candidate.weight == .regular || candidate.weight == .bold, let try1 = drawn(text, candidate.font, tw, th) else { return nil }
            var a = 0.0, b = 0.0
            return lt_likeness(try1.pixels, goal, Int32(tw * th), &a, &b)
        }.max() ?? 0
    }

    private static func drawn(_ text: String, _ font: NSFont, _ tw: Int, _ th: Int) -> (pixels: [UInt8], size: CGFloat, descent: CGFloat)? {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard b.width > 1, b.height > 1 else { return nil }
        let scale = CGFloat(tw) / b.width
        var pixels = [UInt8](repeating: 0, count: tw * th)
        pixels.withUnsafeMutableBytes { p in
            guard let c = CGContext(data: p.baseAddress, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            c.setShouldSmoothFonts(true) // as macOS draws text on screen
            c.scaleBy(x: scale, y: scale)
            c.translateBy(x: -b.minX, y: -b.minY)
            c.textPosition = .zero
            CTLineDraw(line, c)
        }
        return (pixels, 100 * scale, -b.minY * scale)
    }

    private static func tightBounds(_ ink: [UInt8], _ w: Int, _ h: Int) -> CGRect? {
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        ink.withUnsafeBufferPointer { ink in
            for y in 0..<h { for x in 0..<w where ink[y * w + x] > 90 {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            } }
        }
        return x1 > x0 && y1 > y0 ? CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1) : nil
    }

    private static func font(_ family: Family, _ weight: NSFont.Weight, _ size: CGFloat, forCJK: Bool) -> NSFont? {
        switch family {
        case .system:
            return .systemFont(ofSize: size, weight: weight)
        case .serif:
            if forCJK { return NSFont(name: weight.rawValue >= NSFont.Weight.semibold.rawValue ? "HiraMinProN-W6" : "HiraMinProN-W3", size: size) }
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) }
        case .named(let name):
            // Only regular and bold exist everywhere.
            let isBold = weight.rawValue >= NSFont.Weight.semibold.rawValue
            return NSFontManager.shared.font(withFamily: name, traits: isBold ? .boldFontMask : [], weight: isBold ? 9 : 5, size: size)
        }
    }

    /// The fonts an app most likely wrote the original in, and the weight each stands for. Chinese,
    /// Japanese and Korean have their own here: the system font would space them the way it spaces
    /// Latin headlines.
    private static func originals(_ family: Family, _ text: String, _ language: String?) -> [(font: NSFont, weight: NSFont.Weight)] {
        let isCJK = text.contains { ScreenReader.isCJK($0) }
        guard isCJK else {
            return weights.compactMap { w in font(family, w, 100, forCJK: false).map { ($0, w) } }
        }
        let names: [(String, NSFont.Weight)]
        if family == .serif {
            names = language?.hasPrefix("zh") == true
                ? [("STSongti-SC-Light", .light), ("STSongti-SC-Regular", .regular), ("STSongti-SC-Bold", .bold)]
                : [("HiraMinProN-W3", .regular), ("HiraMinProN-W6", .bold)]
        } else if language?.hasPrefix("zh") == true {
            let place = language!.contains("Hant") ? "TC" : "SC"
            names = [("PingFang\(place)-Light", .light), ("PingFang\(place)-Regular", .regular), ("PingFang\(place)-Medium", .medium), ("PingFang\(place)-Semibold", .bold)]
        } else if language?.hasPrefix("ko") == true {
            names = [("AppleSDGothicNeo-Light", .light), ("AppleSDGothicNeo-Regular", .regular), ("AppleSDGothicNeo-Medium", .medium),
                     ("AppleSDGothicNeo-SemiBold", .semibold), ("AppleSDGothicNeo-Bold", .bold), ("AppleSDGothicNeo-ExtraBold", .heavy)]
        } else {
            // W3 and W6 are what "regular" and "bold" mean on most Japanese pages.
            names = [("HiraginoSans-W1", .light), ("HiraginoSans-W3", .regular), ("HiraginoSans-W4", .regular), ("HiraginoSans-W5", .medium),
                     ("HiraginoSans-W6", .bold), ("HiraginoSans-W7", .bold), ("HiraginoSans-W8", .heavy)]
        }
        let found = names.compactMap { name, weight in NSFont(name: name, size: 100).map { ($0, weight) } }
        return found.isEmpty ? weights.map { (.systemFont(ofSize: 100, weight: $0), $0) } : found
    }

    /// Same weight and style in the translated script.
    static func font(for match: Match, text: String, size: CGFloat, width: Width = .normal) -> NSFont {
        // The system font has narrow letters of its own: easier to read than tiny ones.
        if width != .normal, match.family == .system, !text.unicodeScalars.contains(where: { $0.value >= 0x590 && $0.value < 0x2000 || $0.value >= 0x2E80 }) {
            return .systemFont(ofSize: size, weight: match.weight, width: width == .narrow ? .condensed : NSFont.Width(rawValue: NSFont.Width.condensed.rawValue / 2))
        }
        let base = font(match.family, match.weight, size, forCJK: text.contains { ScreenReader.isCJK($0) }) ?? .systemFont(ofSize: size, weight: match.weight)
        guard text.unicodeScalars.contains(where: { (0x900...0x97F).contains($0.value) }) else { return base }
        let w = match.weight.rawValue
        let isSerif = match.family == .serif || match.family == .named("Georgia") || match.family == .named("Times New Roman")
        let name = isSerif
            ? (w >= NSFont.Weight.semibold.rawValue ? "DevanagariMT-Bold" : "DevanagariMT")
            : (w >= NSFont.Weight.bold.rawValue ? "KohinoorDevanagari-Bold" : w >= NSFont.Weight.semibold.rawValue ? "KohinoorDevanagari-Semibold"
               : w >= NSFont.Weight.medium.rawValue ? "KohinoorDevanagari-Medium" : w <= NSFont.Weight.light.rawValue ? "KohinoorDevanagari-Light" : "KohinoorDevanagari-Regular")
        return NSFont(name: name, size: size) ?? base
    }
}
