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

    func cgImage() -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bgra) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func shifts(from a: CapturedFrame, to b: CapturedFrame) -> [LTShift] {
        var out = [LTShift](repeating: LTShift(), count: Int(LT_STRIPS) * Int(LT_PER_STRIP))
        guard a.height == b.height, a.width == b.width else { return out }
        lt_strip_shifts(a.hashes, b.hashes, Int32(a.height), &out)
        return out
    }
}
