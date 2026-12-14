import CoreGraphics
import Vision
import VisionKit
import PocketknifeKit

struct RecognitionResult {
    var text: String
    /// Payloads of any QR codes or barcodes found in the same image.
    var codes: [String]
}

/// Turns a captured image into text, in any language macOS can read.
///
/// 1. Live Text (VisionKit's ImageAnalyzer), the engine behind Photos/Preview text selection.
///    It detects the language itself, including Japanese, Chinese, Korean, Cyrillic, Arabic…
///    and mixed-language text.
/// 2. If Live Text is unavailable or finds nothing, Vision runs several passes (automatic,
///    then Japanese, Chinese and Korean explicitly) and keeps the most confident result.
enum TextRecognizer {
    static func recognize(_ image: CGImage) async throws -> RecognitionResult {
        async let codes = detectCodes(in: image)

        var text = await liveText(in: image)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = try await visionText(in: image)
        }
        return RecognitionResult(text: text, codes: await codes)
    }

    // MARK: Live Text

    @MainActor
    private static func liveText(in image: CGImage) async -> String {
        guard ImageAnalyzer.isSupported else { return "" }
        let analyzer = ImageAnalyzer()
        let configuration = ImageAnalyzer.Configuration([.text])
        do {
            let analysis = try await analyzer.analyze(image, orientation: .up, configuration: configuration)
            return analysis.transcript
        } catch {
            return ""
        }
    }

    // MARK: Vision fallback

    private static func visionText(in image: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            // nil = let Vision detect the language (best for Latin scripts).
            let passes: [[String]?] = [
                nil,
                ["ja-JP", "en-US"],
                ["zh-Hans", "zh-Hant", "en-US"],
                ["ko-KR", "en-US"],
            ]

            var bestText = ""
            var bestScore = 0.0

            for languages in passes {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                if let languages {
                    request.automaticallyDetectsLanguage = false
                    request.recognitionLanguages = languages
                    request.usesLanguageCorrection = false
                } else {
                    request.automaticallyDetectsLanguage = true
                    request.usesLanguageCorrection = true
                }

                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                let candidates = (request.results ?? []).compactMap { $0.topCandidates(1).first }

                // Confidence weighted by length, so a confident full read beats a few lucky letters.
                let score = candidates.reduce(0.0) { $0 + Double($1.confidence) * Double($1.string.count) }
                if score > bestScore {
                    bestScore = score
                    bestText = candidates.map(\.string).joined(separator: "\n")
                }
            }
            return bestText
        }.value
    }

    // MARK: QR codes & barcodes

    private static func detectCodes(in image: CGImage) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let request = VNDetectBarcodesRequest()
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            var seen = Set<String>()
            return (request.results ?? [])
                .compactMap(\.payloadStringValue)
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }.value
    }
}
