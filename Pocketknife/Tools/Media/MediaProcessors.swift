import AppKit
import AVFoundation
import CoreText
import ImageIO
import UniformTypeIdentifiers
import PocketknifeKit

/// The local conversions behind Media Tools. Nothing leaves the Mac.
enum MediaProcessors {
    enum MediaError: LocalizedError {
        case unreadable(String)
        case exportFailed(String)
        case noFrames
        case unsupportedFormat(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): "Couldn't read \(name)."
            case .exportFailed(let reason): reason
            case .noFrames: "Couldn't read any frames from the video."
            case .unsupportedFormat(let format): "This Mac can't write \(format) files."
            }
        }
    }

    // MARK: - Output names

    /// "clip.mov" + "-compressed" + "mp4" → "clip-compressed.mp4" next to the original,
    /// numbered if that name is taken.
    static func outputURL(for source: URL, suffix: String, extension ext: String) -> URL {
        let folder = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + suffix
        var url = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(counter)").appendingPathExtension(ext)
            counter += 1
        }
        return url
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    // MARK: - Compress video

    enum CompressionLevel: String, CaseIterable, Identifiable {
        case high, medium, low

        var id: String { rawValue }

        var title: String {
            switch self {
            case .high: "High"
            case .medium: "Medium"
            case .low: "Small"
            }
        }

        var detail: String {
            switch self {
            case .high: "1080p HEVC"
            case .medium: "720p H.264"
            case .low: "540p H.264"
            }
        }

        /// Preferred preset first, then fallbacks.
        var presets: [String] {
            switch self {
            case .high: [AVAssetExportPresetHEVC1920x1080, AVAssetExportPreset1920x1080]
            case .medium: [AVAssetExportPreset1280x720]
            case .low: [AVAssetExportPreset960x540, AVAssetExportPreset640x480]
            }
        }
    }

    /// Re-encodes a video with an export preset. Presets never upscale.
    static func compressVideo(_ source: URL, level: CompressionLevel, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard try await asset.load(.isExportable) else {
            throw MediaError.unreadable(source.lastPathComponent)
        }

        var chosen: String?
        for preset in level.presets {
            if await AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: .mp4) {
                chosen = preset
                break
            }
        }
        guard let preset = chosen, let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw MediaError.exportFailed("This video can't be compressed with that setting.")
        }

        let output = outputURL(for: source, suffix: "-compressed", extension: "mp4")
        session.outputURL = output
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true

        let poller = Task { @MainActor in
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { poller.cancel() }

        // Cancelling the job (Cancel button) must stop the export too, or it runs to the end
        // and still writes the file.
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously {
                    continuation.resume()
                }
            }
        } onCancel: {
            session.cancelExport()
        }

        switch session.status {
        case .completed:
            await progress(1)
            return output
        case .cancelled:
            try? FileManager.default.removeItem(at: output)
            throw CancellationError()
        default:
            try? FileManager.default.removeItem(at: output)
            throw MediaError.exportFailed(session.error?.localizedDescription ?? "Compression failed.")
        }
    }

    // MARK: - Video → GIF

    static let maxGIFDuration: Double = 30

    static func videoDuration(_ url: URL) async -> Double? {
        guard let duration = try? await AVURLAsset(url: url).load(.duration), duration.isNumeric else { return nil }
        return duration.seconds
    }

    /// Writes an animated GIF (loops forever) of `start…end` (max 30 s) at `fps` and `width`.
    static func makeGIF(from source: URL, start: Double, end: Double?, fps: Int, width: Int,
                        progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw MediaError.unreadable(source.lastPathComponent) }

        let from = min(max(start, 0), max(duration - 0.05, 0))
        var to = min(end ?? duration, duration)
        if to <= from { to = duration }
        to = min(to, from + maxGIFDuration)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: width, height: width * 4)
        let tolerance = CMTime(value: 1, timescale: CMTimeScale(fps * 2))
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let step = 1.0 / Double(fps)
        let times = Array(stride(from: from, to: to, by: step))
        guard !times.isEmpty else { throw MediaError.noFrames }

        let output = outputURL(for: source, suffix: "", extension: "gif")
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, times.count, nil) else {
            throw MediaError.unsupportedFormat("GIF")
        }
        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: step,
                kCGImagePropertyGIFUnclampedDelayTime: step,
            ],
        ]

        var written = 0
        for (index, seconds) in times.enumerated() {
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: output) // don't leave a half-made GIF
                throw CancellationError()
            }
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            if let frame = try? await generator.image(at: time).image {
                CGImageDestinationAddImage(destination, frame, frameProperties as CFDictionary)
                written += 1
            }
            await progress(Double(index + 1) / Double(times.count) * 0.9)
        }
        guard written > 0, CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: output)
            throw MediaError.noFrames
        }
        await progress(1)
        return output
    }

    // MARK: - Images

    enum ImageFormat: String, CaseIterable, Identifiable {
        case png, jpeg, heic

        var id: String { rawValue }
        var title: String { rawValue.uppercased() }
        var fileExtension: String { self == .jpeg ? "jpg" : rawValue }

        var type: UTType {
            switch self {
            case .png: .png
            case .jpeg: .jpeg
            case .heic: .heic
            }
        }

        var isLossy: Bool { self != .png }

        var isWritable: Bool {
            let identifiers = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
            return identifiers.contains(type.identifier)
        }

        /// Best format to keep for a source file (used by Watermark).
        static func matching(_ url: URL) -> ImageFormat {
            guard let type = UTType(filenameExtension: url.pathExtension) else { return .png }
            if type.conforms(to: .jpeg) { return .jpeg }
            if type.conforms(to: .heic) || type.conforms(to: .heif) { return .heic }
            return .png
        }
    }

    /// Decodes an image with its orientation applied, optionally scaled so the longest side
    /// is at most `maxDimension`. Also returns the source's metadata.
    static func loadImage(_ url: URL, maxDimension: Int? = nil) throws -> (CGImage, [CFString: Any]) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw MediaError.unreadable(url.lastPathComponent)
        }
        let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longest = max(width, height, 1)
        let target = min(maxDimension ?? longest, longest)

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw MediaError.unreadable(url.lastPathComponent)
        }
        return (image, properties)
    }

    /// Writes `image` as `format`, keeping the source's metadata (orientation reset, since
    /// it's already applied to the pixels).
    static func write(_ image: CGImage, as format: ImageFormat, quality: Double, metadata: [CFString: Any], to url: URL) throws {
        guard format.isWritable else { throw MediaError.unsupportedFormat(format.title) }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.type.identifier as CFString, 1, nil) else {
            throw MediaError.unsupportedFormat(format.title)
        }

        var image = image
        if format == .jpeg, hasAlpha(image), let flat = flattened(image) {
            image = flat // JPEG has no transparency: put it on white instead of black.
        }

        var properties: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let value = metadata[key] { properties[key] = value }
        }
        if var tiff = metadata[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        properties[kCGImagePropertyOrientation] = 1
        if format.isLossy {
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        }

        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw MediaError.exportFailed("Couldn't write \(url.lastPathComponent).")
        }
    }

    /// Converts one image. Returns the new file.
    static func convertImage(_ source: URL, to format: ImageFormat, quality: Double, maxDimension: Int?) throws -> URL {
        let (image, metadata) = try loadImage(source, maxDimension: maxDimension)
        let sameExtension = source.pathExtension.lowercased() == format.fileExtension
            || (format == .jpeg && source.pathExtension.lowercased() == "jpeg")
        let suffix: String
        if let maxDimension {
            suffix = "-\(maxDimension)px"
        } else {
            suffix = sameExtension ? "-converted" : ""
        }
        let output = outputURL(for: source, suffix: suffix, extension: format.fileExtension)
        try write(image, as: format, quality: quality, metadata: metadata, to: output)
        return output
    }

    // MARK: - Watermark

    enum WatermarkPosition: String, CaseIterable, Identifiable {
        case topLeft, topRight, center, bottomLeft, bottomRight

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .topLeft: "arrow.up.left"
            case .topRight: "arrow.up.right"
            case .center: "circle.grid.cross"
            case .bottomLeft: "arrow.down.left"
            case .bottomRight: "arrow.down.right"
            }
        }

        var title: String {
            switch self {
            case .topLeft: "Top left"
            case .topRight: "Top right"
            case .center: "Center"
            case .bottomLeft: "Bottom left"
            case .bottomRight: "Bottom right"
            }
        }
    }

    /// Draws `text` onto the image and saves it in the same format with "-watermarked".
    /// `relativeSize` is the text height as a fraction of the image's shorter side.
    static func watermark(_ source: URL, text: String, position: WatermarkPosition, opacity: Double, relativeSize: Double) throws -> URL {
        let (image, metadata) = try loadImage(source)
        let width = image.width
        let height = image.height

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw MediaError.exportFailed("Couldn't prepare the image.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let shorter = CGFloat(min(width, height))
        let fontSize = max(10, shorter * CGFloat(relativeSize))
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold) as CTFont
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: CGFloat(opacity))
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let margin = shorter * 0.03

        let x: CGFloat
        let y: CGFloat
        switch position {
        case .topLeft, .bottomLeft: x = margin
        case .topRight, .bottomRight: x = CGFloat(width) - bounds.width - margin
        case .center: x = (CGFloat(width) - bounds.width) / 2
        }
        switch position {
        case .bottomLeft, .bottomRight: y = margin - bounds.minY
        case .topLeft, .topRight: y = CGFloat(height) - margin - bounds.maxY
        case .center: y = (CGFloat(height) - bounds.height) / 2 - bounds.minY
        }

        context.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.04), blur: fontSize * 0.15,
                          color: CGColor(gray: 0, alpha: 0.45 * opacity))
        context.textPosition = CGPoint(x: x - bounds.minX, y: y)
        CTLineDraw(line, context)

        guard let result = context.makeImage() else {
            throw MediaError.exportFailed("Couldn't draw the watermark.")
        }
        let format = ImageFormat.matching(source)
        let output = outputURL(for: source, suffix: "-watermarked", extension: format.fileExtension)
        try write(result, as: format, quality: 0.92, metadata: metadata, to: output)
        return output
    }

    // MARK: - Helpers

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    private static func flattened(_ image: CGImage) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }
}
