import AppKit
import ImageIO
import Vision

/// Image helpers that never load a full-size image on the main thread: thumbnails, on-device
/// text recognition (Live Text), and small JPEGs for sending to Claude.
enum ImageTools {
    static func thumbnail(_ url: URL, maxPixel: Int = 160) -> NSImage? {
        guard let cg = cgThumbnail(url, maxPixel: maxPixel) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    static func cgThumbnail(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Text in an image file, read on this Mac (nothing is uploaded).
    static func recognizeText(at url: URL) async -> String {
        await Task.detached(priority: .userInitiated) {
            guard let image = cgThumbnail(url, maxPixel: 4096) else { return "" }
            return recognize(image)
        }.value
    }

    static func recognizeText(in image: NSImage) async -> String {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
        return await Task.detached(priority: .userInitiated) { recognize(cg) }.value
    }

    static func recognize(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// A JPEG at most `maxPixel` on its long side, small enough to send to Claude.
    static func jpeg(_ url: URL, maxPixel: Int = 1568) -> Data? {
        guard let cg = cgThumbnail(url, maxPixel: maxPixel) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }

    /// Saves a JPEG of `image` to a temporary file.
    static func writeTemporaryJPEG(_ image: NSImage) -> URL? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("island-\(UUID().uuidString).jpg")
        return (try? data.write(to: url)) == nil ? nil : url
    }
}
