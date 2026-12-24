import CoreGraphics
import Foundation

/// Which part of a translated text is selected in the original, so the translation can look
/// selected too. Its letters are still the same, but stand on another colour.
struct TextSelection: Equatable {
    /// The selected columns of every row of the patch.
    private let from: [Int32], to: [Int32]
    private let ground: PixelColor
    /// Selected letters can change their colour as well, like white ones in a list.
    private let letters: PixelColor?

    static func == (a: TextSelection, b: TextSelection) -> Bool {
        a.from == b.from && a.to == b.to && a.ground.distance(to: b.ground) == 0 && a.letters?.bytes == b.letters?.bytes
    }

    init?(_ source: [UInt8], _ width: Int, _ height: Int, _ background: UInt8, _ foreground: UInt8, _ color: PixelColor,
          _ frame: CapturedFrame, _ x: Int, _ y: Int) {
        var from = [Int32](repeating: 0, count: height), to = from, groundAt: Int32 = -1, letterAt: Int32 = -1
        guard lt_selection(source, Int32(width), Int32(height), background, foreground, frame.luma, Int32(frame.width), Int32(frame.height),
                           Int32(x), Int32(y), &from, &to, &groundAt, &letterAt) > 0 else { return nil }
        func at(_ i: Int32) -> (x: Int, y: Int) { (x + Int(i) % width, y + Int(i) / width) }
        ground = frame.colors(at: [at(groundAt)])[0]
        let letter = letterAt >= 0 ? frame.colors(at: [at(letterAt)])[0] : color
        letters = letter.distance(to: color) > 90 ? letter : nil
        self.from = from
        self.to = to
    }

    /// The same translation, selected. lines: the original's, inside the patch.
    func drawn(on image: CGImage, ground old: PixelColor, color: PixelColor, lines: [CGRect]) -> CGImage? {
        guard let data = image.dataProvider?.data as Data?, let space = image.colorSpace else { return nil }
        let w = image.width, h = image.height, across = image.bytesPerRow
        guard h == from.count, data.count >= across * h else { return nil }
        var pixels = [UInt8](data), from = from.map(Int.init), to = to.map(Int.init)
        func reach(_ y: Int) -> Int { (0..<w).last { pixels[y * across + $0 * 4 + 3] > 0 } ?? 0 }

        // Selected to the end of the line: the translation is too, also where it is longer.
        let isWhole = lines.map { line -> Bool in
            let y = min(h - 1, max(0, Int(line.midY)))
            return to[y] > 0 && CGFloat(from[y]) <= line.minX + 3 && CGFloat(to[y]) >= line.maxX - 3
        }
        if !isWhole.contains(false), let first = to.firstIndex(where: { $0 > 0 }) {
            let last = max(to.lastIndex { $0 > 0 }!, (0..<h).last { reach($0) > 0 } ?? 0), left = from[first...last].filter { $0 > 0 }.min() ?? 0
            for y in first...last { (from[y], to[y]) = (to[y] > 0 ? min(from[y], left) : left, max(to[y], to[first])) }
        }
        for (i, line) in lines.enumerated() {
            let top = max(0, Int(line.minY)), bottom = min(h, i == lines.count - 1 ? h : Int(lines[i + 1].minY))
            guard top < bottom else { continue }
            let y = min(h - 1, max(0, Int(line.midY)))
            guard to[y] > 0, CGFloat(to[y]) >= line.maxX - 3 else { continue }
            let end = min(w, (top..<bottom).map(reach).max()! + 3)
            for y in top..<bottom where to[y] > 0 { to[y] = max(to[y], end) }
        }

        let was = old.bytes.map(Int.init), new = ground.bytes.map(Int.init), ink = color.bytes.map(Int.init), next = letters?.bytes.map(Int.init)
        let span = max(1, (0..<3).map { abs(ink[$0] - was[$0]) }.max()!)
        for y in 0..<h where to[y] > from[y] {
            for x in from[y]..<min(w, to[y]) {
                let i = y * across + x * 4, alpha = Int(pixels[i + 3])
                // How much of this pixel is letter: over the page itself that is its alpha.
                var cover = alpha
                if alpha == 255 {
                    let away = (0..<3).map { abs(Int(pixels[i + $0]) - was[$0]) }.max()!
                    cover = away <= 2 ? 0 : min(255, away * 255 / span)
                }
                for k in 0..<3 {
                    let own = next.map { $0[k] * cover / 255 } ?? (alpha == 255 ? Int(pixels[i + k]) - was[k] * (255 - cover) / 255 : Int(pixels[i + k]))
                    pixels[i + k] = UInt8(max(0, min(255, own + new[k] * (255 - cover) / 255)))
                }
                pixels[i + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: across, space: space,
                       bitmapInfo: image.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
