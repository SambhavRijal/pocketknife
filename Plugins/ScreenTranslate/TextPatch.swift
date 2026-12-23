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
    private let foreground: UInt8
    private let colorSpace: CGColorSpace
    var image: CGImage?

    private let block: ScreenTextBlock
    private let erased: [UInt8]
    private let useDarkLabel: Bool
    private let colors: LTColors
    private enum Anchor { case left, centre, right }
    private let anchor: Anchor
    private var font: FontMatcher.Match
    private let baseline: CGFloat, inkLeft: CGFloat, inkRight: CGFloat   // inside the patch

    init?(block: ScreenTextBlock, frame: CapturedFrame, matchColors: Bool) {
        let r = block.rect.insetBy(dx: -4, dy: -3).integral
            .intersection(CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        guard r.width > 8, r.height > 8 else { return nil }
        var x = Int(r.minX), y = Int(r.minY), w = Int(r.width), h = Int(r.height)
        let lineH = Int(block.lineHeight), fw = Int32(frame.width), fh = Int32(frame.height)

        // Marks above and below Devanagari letters need empty rows. Take at most
        // half of the gap, so two neighbours never meet.
        var above: Int32 = 0, below: Int32 = 0
        lt_free_rows(frame.luma, fw, fh, Int32(x), Int32(y), Int32(w), Int32(h), Int32(lineH * 2 / 3), &above, &below)
        y -= Int(above) / 2; h += Int(above) / 2 + Int(below) / 2

        // Which edge stays fixed: left for most text, centre in buttons, right for
        // values at the end of a row. Spare room beside it may hold a longer word.
        var left: Int32 = 0, right: Int32 = 0
        let limit = Int32(max(w, lineH * 12))
        lt_free_space(frame.luma, fw, fh, Int32(x), Int32(y), Int32(w), Int32(h),
                      limit, &left, &right)
        if block.lines.count > 1 {
            anchor = block.lines.contains { abs($0.minX - block.rect.minX) > block.lineHeight } ? .centre : .left
        } else {
            if left > 2 && left < limit && right < limit && abs(left - right) <= Int32(max(4, lineH / 4)) { anchor = .centre }
            else if Int(right) < lineH && Int(left) > lineH * 3 { anchor = .right }
            else { anchor = .left }
            let growLeft = anchor == .left ? 0 : Int(left) * 45 / 100
            let growRight = anchor == .right ? 0 : Int(right) * (anchor == .left ? 54 : 45) / 100
            x -= growLeft; w += growLeft + growRight
        }

        self.block = block; self.text = block.text
        self.x = x; self.y = y; width = w; height = h

        var luma = [UInt8](repeating: 0, count: w * h)
        for row in 0..<h {
            let from = (y + row) * frame.width + x
            luma.replaceSubrange(row * w..<(row + 1) * w, with: frame.luma[from..<from + w])
        }
        source = luma
        var plain = [UInt8](repeating: 0, count: w * h * 4)
        colors = frame.bgra.withUnsafeBufferPointer {
            lt_erase($0.baseAddress, Int32(frame.width * 4), Int32(x), Int32(y), Int32(w), Int32(h), &plain)
        }
        if !matchColors {
            // Settings ▸ "Match the original's colours" off: a dark label with white text.
            for i in 0..<w * h { plain[i * 4] = 28; plain[i * 4 + 1] = 28; plain[i * 4 + 2] = 28 }
        }
        erased = plain
        useDarkLabel = !matchColors
        colorSpace = frame.colorSpace
        func lum(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Int { (Int(b) * 29 + Int(g) * 150 + Int(r) * 77) >> 8 }
        let bg = lum(colors.bgR, colors.bgG, colors.bgB), fg = lum(colors.fgR, colors.fgG, colors.fgB)
        background = UInt8(bg)
        foreground = UInt8(fg)

        // First line as an ink map, for font matching.
        let l = block.lines[0].insetBy(dx: -2, dy: -2).integral
            .intersection(CGRect(x: x, y: y, width: w, height: h))
        let lw = Int(l.width), lh = Int(l.height), span = fg == bg ? 1 : fg - bg
        var ink = [UInt8](repeating: 0, count: max(0, lw * lh))
        for row in 0..<lh { for col in 0..<lw {
            let v = Int(luma[(row + Int(l.minY) - y) * w + col + Int(l.minX) - x])
            ink[row * lw + col] = UInt8(max(0, min(255, (v - bg) * 255 / span)))
        } }
        font = FontMatcher.match(text: block.firstLine, ink: ink, width: lw, height: lh)
        baseline = l.minY - CGFloat(y) + font.baseline
        inkLeft = l.minX - CGFloat(x) + font.left
        inkRight = l.minX - CGFloat(x) + font.right
    }

    /// Labels that belong together (a menu, a sidebar, a list) get one font and
    /// size, so measuring noise never makes one row look different from the next.
    static func harmonise(_ patches: [TextPatch], with shown: [TextPatch]) {
        for p in patches {
            let family = (shown + patches).filter { q in
                abs(q.inkLeft + CGFloat(q.x) - p.inkLeft - CGFloat(p.x)) <= 4
                    && abs(q.font.font.pointSize - p.font.font.pointSize) <= 2
                    && abs(Int(q.colors.fgR) - Int(p.colors.fgR)) < 24
                    && abs(Int(q.colors.fgG) - Int(p.colors.fgG)) < 24
                    && abs(Int(q.colors.fgB) - Int(p.colors.fgB)) < 24
            }
            let counts = Dictionary(grouping: family) { "\($0.font.font.fontName) \($0.font.font.pointSize)" }
            guard let common = counts.max(by: { ($0.value.count, $0.key) < ($1.value.count, $1.key) })?.value,
                  common.count > 1 else { continue }
            p.font.font = common[0].font.font
            p.font.isSerif = common[0].font.isSerif
        }
    }

    /// Draws the translation exactly where the original stood: same size, same
    /// baselines, same fixed edge, never more lines than before. Text that is too
    /// long is set slightly narrower, then at most a tenth smaller, and only then cut
    /// with an ellipsis.
    func render(_ translation: String) -> CGImage? {
        let color = useDarkLabel
            ? CGColor(gray: 1, alpha: 1)
            : CGColor(colorSpace: colorSpace, components: [CGFloat(colors.fgR) / 255, CGFloat(colors.fgG) / 255,
                                                           CGFloat(colors.fgB) / 255, 1])!
        func attributes(_ scale: CGFloat) -> [NSAttributedString.Key: Any] {
            [.font: FontMatcher.font(for: font, text: translation, size: font.font.pointSize * scale),
             NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]
        }
        var style = attributes(1)
        var setter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: translation, attributes: style))
        let count = block.lines.count, total = (translation as NSString).length
        let blockLeft = block.rect.minX - CGFloat(x), blockRight = block.rect.maxX - CGFloat(x)
        let middle = count > 1 ? (blockLeft + blockRight) / 2 : (inkLeft + inkRight) / 2
        let end = CGFloat(width) - 2
        let room: CGFloat
        switch anchor {
        case .left: room = end - inkLeft
        case .centre: room = 2 * min(middle - 2, end - middle)
        case .right: room = inkRight - 2
        }
        guard room > 4 else { return nil }

        func breakLines(_ narrow: CGFloat) -> [CFRange] {
            var ranges: [CFRange] = [], at = 0
            while at < total {
                let n = max(1, count == 1 ? total : CTTypesetterSuggestLineBreak(setter, at, Double(room / narrow)))
                ranges.append(CFRange(location: at, length: min(n, total - at)))
                at += n
            }
            return ranges
        }
        func fits(_ ranges: [CFRange], _ narrow: CGFloat) -> Bool {
            ranges.count <= count && ranges.allSatisfy {
                let line = CTTypesetterCreateLine(setter, $0)
                return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)) * narrow <= room + 0.5
            }
        }
        var narrow: CGFloat = 1, ranges = breakLines(1)
        while !fits(ranges, narrow), narrow > 0.83 { narrow -= 0.02; ranges = breakLines(narrow) }
        if !fits(ranges, narrow) {
            for scale in [0.95, 0.9] as [CGFloat] {
                style = attributes(scale)
                setter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: translation, attributes: style))
                ranges = breakLines(narrow)
                if fits(ranges, narrow) { break }
            }
        }
        var lines = ranges.prefix(count).map { CTTypesetterCreateLine(setter, $0) }
        if !fits(ranges, narrow), let last = ranges.prefix(count).last {
            let rest = CTTypesetterCreateLine(setter, CFRange(location: last.location, length: total - last.location))
            let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: style))
            lines[lines.count - 1] = CTLineCreateTruncatedLine(rest, Double(room / narrow), .end, dots) ?? rest
        }

        let pitch = count > 1 ? (block.lines[count - 1].midY - block.lines[0].midY) / CGFloat(count - 1) : 0
        var pixels = erased
        let w = width, h = height
        return pixels.withUnsafeMutableBytes { p -> CGImage? in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: colorSpace,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            for (i, line) in lines.enumerated() {
                let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                let start: CGFloat
                switch anchor {
                case .left: start = inkLeft - ink.minX * narrow
                case .centre: start = middle - ink.midX * narrow
                case .right: start = inkRight - ink.maxX * narrow
                }
                c.saveGState()
                c.translateBy(x: start, y: CGFloat(h) - (baseline + CGFloat(i) * pitch).rounded())
                c.scaleBy(x: narrow, y: 1)
                c.textPosition = .zero
                CTLineDraw(line, c)
                c.restoreGState()
            }
            return c.makeImage()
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
    }

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
