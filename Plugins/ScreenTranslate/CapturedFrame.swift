import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import IOSurface

/// One captured picture of a display, with what tracking needs.
final class CapturedFrame {
    let sample: CMSampleBuffer       // keeps the surface alive while it is on screen
    let surface: IOSurfaceRef
    let width: Int, height: Int
    let luma: [UInt8]
    let hashes: [UInt64]
    /// Tight BGRA copy, made only when text is read from this frame.
    lazy var bgra: [UInt8] = copyPixels()

    let colorSpace: CGColorSpace
    /// Set when this is a copy with one colour behind texts that really stand on several.
    var grounds: [UnevenGround] = []
    /// That copy, when some text needed one.
    var evened: CapturedFrame?

    init?(_ sample: CMSampleBuffer, colorSpace: CGColorSpace) {
        guard let buffer = sample.imageBuffer,
              let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let gray = [UInt8](unsafeUninitializedCapacity: w * h) { p, n in
            lt_luma(base.assumingMemoryBound(to: UInt8.self), Int32(stride), Int32(w), Int32(h), p.baseAddress)
            n = w * h
        }
        let count = h * Int(LT_STRIPS)
        hashes = [UInt64](unsafeUninitializedCapacity: count) { p, n in
            lt_row_hashes(gray, Int32(w), Int32(h), p.baseAddress)
            n = count
        }
        luma = gray; width = w; height = h
        self.sample = sample
        self.colorSpace = colorSpace
        self.surface = surface
    }

    /// The colours at a few places, without copying the whole picture.
    func colors(at points: [(x: Int, y: Int)]) -> [PixelColor] {
        guard let buffer = sample.imageBuffer else { return [] }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        return points.map { let p = base + $0.y * stride + $0.x * 4; return PixelColor((p[0], p[1], p[2])) }
    }

    private func copyPixels() -> [UInt8] {
        let buffer = sample.imageBuffer!
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(buffer)!, stride = CVPixelBufferGetBytesPerRow(buffer)
        return [UInt8](unsafeUninitializedCapacity: width * height * 4) { p, n in
            for y in 0..<height {
                memcpy(p.baseAddress! + y * width * 4, base + y * stride, width * 4)
            }
            n = width * height * 4
        }
    }

    /// A part of the picture, in whole pixels.
    func cgImage(_ area: CGRect) -> CGImage? {
        let x = Int(area.minX), y = Int(area.minY), w = Int(area.width), h = Int(area.height)
        guard x >= 0, y >= 0, w > 0, h > 0, x + w <= width, y + h <= height else { return nil }
        var data = Data(capacity: w * h * 4)
        bgra.withUnsafeBufferPointer { p in
            for row in y..<y + h { data.append(p.baseAddress! + (row * width + x) * 4, count: w * 4) }
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// The rows from one to another, as far as they are in the picture. Texts that scrolled out
    /// lie wholly above or below it, and then there are none.
    func rows(_ from: Int, _ to: Int) -> Range<Int> {
        let start = min(max(from, 0), height)
        return start..<max(start, min(to, height))
    }

    /// The hashes of the rows behind an area.
    func rowHashes(x: Int, y: Int, width w: Int, height h: Int) -> [UInt64] {
        let n = Int(LT_STRIPS), strip = max(1, width / n)
        let columns = min(n - 1, max(0, x / strip))...min(n - 1, max(0, (x + w - 1) / strip))
        return rows(y, y + h).flatMap { row in columns.map { hashes[row * n + $0] } }
    }

    /// An area as 0 (background) to 255 (text).
    func ink(x: Int, y: Int, width w: Int, height h: Int, background: PixelColor, color: PixelColor) -> [UInt8] {
        let bg = Int(background.luma), fg = Int(color.luma), span = fg == bg ? 1 : fg - bg
        var ink = [UInt8](repeating: 0, count: max(0, w * h))
        luma.withUnsafeBufferPointer { luma in
            for row in 0..<h { for col in 0..<w {
                ink[row * w + col] = UInt8(max(0, min(255, (Int(luma[(row + y) * width + col + x]) - bg) * 255 / span)))
            } }
        }
        return ink
    }

    /// The same picture without the lines under links and through old prices, which would be taken
    /// for part of the letters. Itself if there are none.
    func withoutLines(around lines: [CGRect]) -> CapturedFrame {
        let across = Int32(width * 4), w = Int32(width), h = Int32(height)
        func each(_ out: UnsafeMutablePointer<UInt8>?, _ gray: UnsafeMutablePointer<UInt8>?, _ p: UnsafePointer<UInt8>?) -> [CGRect] {
            lines.filter { r in
                lt_unline(p, across, w, h, Int32(r.minX - r.height * 0.3), Int32(r.minY + r.height * 0.3), Int32(r.maxX + r.height * 0.3), Int32(r.maxY + 3),
                          Int32(r.height * 1.5), Int32(max(4, r.height * 0.16)), out, gray) > 0
            }
        }
        guard !bgra.withUnsafeBufferPointer({ each(nil, nil, $0.baseAddress) }).isEmpty else { return self }
        var pixels = bgra, gray = luma
        _ = bgra.withUnsafeBufferPointer { p in pixels.withUnsafeMutableBufferPointer { out in gray.withUnsafeMutableBufferPointer { g in each(out.baseAddress, g.baseAddress, p.baseAddress) } } }
        return CapturedFrame(self, pixels, gray)
    }

    init(_ other: CapturedFrame, _ pixels: [UInt8], _ gray: [UInt8]) {
        sample = other.sample; surface = other.surface; width = other.width; height = other.height
        hashes = other.hashes; colorSpace = other.colorSpace
        luma = gray
        bgra = pixels
    }

    /// Nothing but background in this column.
    func isEmpty(column x: Int, _ y0: Int, _ y1: Int) -> Bool {
        guard x > 0, x < width, y0 >= 0, y0 < y1, y1 <= height else { return true }
        let first = Int(luma[y0 * width + x])
        return (y0..<y1).allSatisfy { abs(Int(luma[$0 * width + x]) - first) < 10 }
    }

    static func shifts(from a: CapturedFrame, to b: CapturedFrame) -> [LTShift] {
        var out = [LTShift](repeating: LTShift(), count: Int(LT_STRIPS) * Int(LT_PER_STRIP))
        guard a.height == b.height, a.width == b.width else { return out }
        lt_strip_shifts(a.hashes, b.hashes, Int32(a.height), &out)
        return out
    }
}
