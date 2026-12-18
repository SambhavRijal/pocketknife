import AppKit
import NaturalLanguage
import ScreenCaptureKit
import Vision

/// A paragraph or label found on screen: where it is, what it says and what it looks like.
struct ScreenTextBlock: Identifiable, Hashable {
    let id = UUID()
    /// In the screen's points, top-left origin (matches the overlay's SwiftUI coordinates).
    var rect: CGRect
    var text: String
    /// Average line height in points, used to size the translated text.
    var lineHeight: CGFloat
    var lineCount: Int
    /// BCP-47 code of the detected language, nil when there are no letters to judge by.
    var language: String?
    var background: NSColor
    var foreground: NSColor

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// One display's capture and the text read from it.
struct ScreenReading {
    let screen: NSScreen
    let blocks: [ScreenTextBlock]
}

/// Captures every display (leaving Pocketknife's own windows out, so the overlay never reads
/// itself) and turns what's visible into positioned blocks of text.
enum ScreenReader {
    enum ReadError: LocalizedError {
        case noDisplays
        var errorDescription: String? { "Couldn't find any displays to read." }
    }

    static func readAllScreens(sourceLanguage: String) async throws -> [ScreenReading] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }

        let screens = await MainActor.run { NSScreen.screens }
        guard !screens.isEmpty else { throw ReadError.noDisplays }

        var readings: [ScreenReading] = []
        for screen in screens {
            let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else { continue }

            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let configuration = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            configuration.width = Int(screen.frame.width * scale)
            configuration.height = Int(screen.frame.height * scale)
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)

            let blocks = try await read(image, screenSize: screen.frame.size, sourceLanguage: sourceLanguage)
            readings.append(ScreenReading(screen: screen, blocks: blocks))
        }
        return readings
    }

    // MARK: Recognition

    private struct Line {
        var rect: CGRect // points, top-left origin
        var text: String
    }

    static func read(_ image: CGImage, screenSize: CGSize, sourceLanguage: String) async throws -> [ScreenTextBlock] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.minimumTextHeight = 0.008 // skip specks; ~7 pt on a 900 pt tall screen
            if sourceLanguage == "auto" {
                request.automaticallyDetectsLanguage = true
                request.usesLanguageCorrection = true
            } else {
                request.automaticallyDetectsLanguage = false
                request.recognitionLanguages = [sourceLanguage, "en-US"]
                request.usesLanguageCorrection = false
            }
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

            let lines: [Line] = (request.results ?? []).compactMap { observation in
                guard let candidate = observation.topCandidates(1).first, candidate.confidence > 0.3 else { return nil }
                let box = observation.boundingBox
                let rect = CGRect(
                    x: box.minX * screenSize.width,
                    y: (1 - box.maxY) * screenSize.height,
                    width: box.width * screenSize.width,
                    height: box.height * screenSize.height
                )
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : Line(rect: rect, text: text)
            }

            let sampler = ColorSampler(image: image, screenSize: screenSize)
            let forced = sourceLanguage == "auto" ? nil : sourceLanguage
            return groupIntoBlocks(lines).map { group in
                let rect = group.reduce(CGRect.null) { $0.union($1.rect) }
                let text = joinLines(group.map(\.text))
                let colors = sampler.colors(around: rect)
                return ScreenTextBlock(
                    rect: rect,
                    text: text,
                    lineHeight: group.map(\.rect.height).reduce(0, +) / CGFloat(group.count),
                    lineCount: group.count,
                    language: forced ?? detectLanguage(text),
                    background: colors.background,
                    foreground: colors.foreground
                )
            }
        }.value
    }

    /// Joins lines that belong together (same column, similar size, close vertically) into
    /// paragraphs, so each is translated with its full sentence instead of line by line.
    private static func groupIntoBlocks(_ lines: [Line]) -> [[Line]] {
        let sorted = lines.sorted { $0.rect.minY < $1.rect.minY }
        var blocks: [[Line]] = []
        for line in sorted {
            let h = line.rect.height
            let match = blocks.lastIndex { block in
                guard let last = block.last else { return false }
                let ratio = h / max(last.rect.height, 1)
                guard ratio > 0.7, ratio < 1.4 else { return false }
                let gap = line.rect.minY - last.rect.maxY
                guard gap > -0.3 * h, gap < 0.9 * h else { return false }
                let overlap = min(line.rect.maxX, last.rect.maxX) - max(line.rect.minX, last.rect.minX)
                let leftAligned = abs(line.rect.minX - last.rect.minX) < 1.5 * h
                let centered = abs(line.rect.midX - last.rect.midX) < 1.5 * h
                return overlap > 0 && (leftAligned || centered)
            }
            if let match {
                blocks[match].append(line)
            } else {
                blocks.append([line])
            }
        }
        return blocks
    }

    private static func joinLines(_ lines: [String]) -> String {
        var result = ""
        for line in lines {
            if result.isEmpty {
                result = line
            } else if result.hasSuffix("-"), let first = line.first, first.isLowercase {
                result.removeLast() // re-join a hyphenated word
                result += line
            } else if isCJK(result.last) || isCJK(line.first) {
                result += line
            } else {
                result += " " + line
            }
        }
        return result
    }

    private static func isCJK(_ c: Character?) -> Bool {
        guard let scalar = c?.unicodeScalars.first?.value else { return false }
        return (0x3000...0x9FFF).contains(scalar) || (0xAC00...0xD7AF).contains(scalar) || (0xF900...0xFAFF).contains(scalar)
    }

    static func detectLanguage(_ text: String) -> String? {
        guard text.contains(where: \.isLetter) else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        // Very short labels ("OK", "Menu") are easy to misjudge; only trust a confident guess.
        if text.count < 12, (recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0) < 0.6 { return nil }
        return language.rawValue
    }
}

// MARK: - Colours

/// Picks the colours behind and of the text from a small copy of the capture, so the
/// translation can be painted to look like it was always there.
private struct ColorSampler {
    private let pixels: [UInt8]
    private let width: Int
    private let height: Int
    private let scale: CGFloat // sample pixels per screen point

    init(image: CGImage, screenSize: CGSize) {
        let maxWidth = 1600
        let w = min(image.width, maxWidth)
        let h = max(1, Int(CGFloat(image.height) * CGFloat(w) / CGFloat(image.width)))
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        buffer.withUnsafeMutableBytes { raw in
            if let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.interpolationQuality = .low
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        pixels = buffer
        width = w
        height = h
        scale = CGFloat(w) / max(screenSize.width, 1)
    }

    private func pixel(_ x: Int, _ y: Int) -> SIMD3<Double>? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let i = (y * width + x) * 4 // buffer rows run top to bottom, like the screen
        return SIMD3(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2])) / 255
    }

    func colors(around rect: CGRect) -> (background: NSColor, foreground: NSColor) {
        let r = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
        let pad = max(2, r.height * 0.15)

        // Background: the ring just outside the text.
        var ring: [SIMD3<Double>] = []
        let step = max(1, Int(r.width / 40))
        for x in stride(from: Int(r.minX - pad), through: Int(r.maxX + pad), by: step) {
            if let p = pixel(x, Int(r.minY - pad)) { ring.append(p) }
            if let p = pixel(x, Int(r.maxY + pad)) { ring.append(p) }
        }
        for y in stride(from: Int(r.minY), through: Int(r.maxY), by: max(1, Int(r.height / 6))) {
            if let p = pixel(Int(r.minX - pad), y) { ring.append(p) }
            if let p = pixel(Int(r.maxX + pad), y) { ring.append(p) }
        }
        let background = median(ring) ?? SIMD3(1, 1, 1)

        // Text colour: the inside pixels that differ most from the background.
        var inside: [(SIMD3<Double>, Double)] = []
        let sx = max(1, Int(r.width / 80)), sy = max(1, Int(r.height / 12))
        for y in stride(from: Int(r.minY), through: Int(r.maxY), by: sy) {
            for x in stride(from: Int(r.minX), through: Int(r.maxX), by: sx) {
                if let p = pixel(x, y) {
                    let d = p - background
                    inside.append((p, (d * d).sum()))
                }
            }
        }
        inside.sort { $0.1 > $1.1 }
        let top = inside.prefix(max(1, inside.count / 8))
        var foreground: SIMD3<Double>
        if let first = top.first, first.1 > 0.08 {
            foreground = top.map(\.0).reduce(SIMD3<Double>(repeating: 0), +) / Double(top.count)
        } else {
            foreground = luminance(background) > 0.5 ? SIMD3(0.1, 0.1, 0.1) : SIMD3(0.95, 0.95, 0.95)
        }
        // Keep it readable even when the sample was muddy.
        if abs(luminance(foreground) - luminance(background)) < 0.35 {
            foreground = luminance(background) > 0.5 ? SIMD3(0.05, 0.05, 0.05) : SIMD3(1, 1, 1)
        }
        return (color(background), color(foreground))
    }

    private func median(_ values: [SIMD3<Double>]) -> SIMD3<Double>? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted { luminance($0) < luminance($1) }
        return sorted[sorted.count / 2]
    }

    private func luminance(_ c: SIMD3<Double>) -> Double { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }

    private func color(_ c: SIMD3<Double>) -> NSColor {
        NSColor(srgbRed: c.x, green: c.y, blue: c.z, alpha: 1)
    }
}
