import AppKit
import Observation
import UniformTypeIdentifiers
import PocketknifeKit

enum MediaTool: String, CaseIterable, Identifiable {
    case compress, gif, convert, watermark, text

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compress: "Compress"
        case .gif: "To GIF"
        case .convert: "Convert"
        case .watermark: "Watermark"
        case .text: "Text"
        }
    }

    var longTitle: String {
        switch self {
        case .compress: "Compress video"
        case .gif: "Video to GIF"
        case .convert: "Convert images"
        case .watermark: "Add watermark"
        case .text: "Extract text"
        }
    }

    var symbol: String {
        switch self {
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .gif: "photo.stack"
        case .convert: "arrow.triangle.2.circlepath"
        case .watermark: "signature"
        case .text: "text.viewfinder"
        }
    }

    var color: NSColor {
        switch self {
        case .compress: .systemBlue
        case .gif: .systemPink
        case .convert: .systemGreen
        case .watermark: .systemOrange
        case .text: .systemPurple
        }
    }

    var acceptsVideo: Bool { self == .compress || self == .gif }
    /// GIF takes one video at a time; the others work in batches.
    var allowsMultiple: Bool { self != .gif }

    var contentTypes: [UTType] { acceptsVideo ? [.movie] : [.image] }

    func accepts(_ url: URL) -> Bool {
        guard let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension) else { return false }
        return contentTypes.contains { type.conforms(to: $0) }
    }
}

/// State and jobs for the Media Tools utility. Everything runs locally.
@Observable
@MainActor
final class MediaTools {
    static let shared = MediaTools()

    var tool: MediaTool = .compress {
        didSet {
            if tool != oldValue {
                files = files.filter { tool.accepts($0) }
                if !tool.allowsMultiple { files = Array(files.prefix(1)) }
                resetResult()
                Task { await loadDuration() }
            }
        }
    }
    private(set) var files: [URL] = []

    // Options
    var compressionLevel: MediaProcessors.CompressionLevel = .high
    var gifFPS = 15
    var gifWidth = 480
    var gifStart: Double = 0
    var gifEnd: Double = 5
    private(set) var videoDuration: Double?
    var imageFormat: MediaProcessors.ImageFormat = .png
    var jpegQuality: Double = 0.85
    var resizes = false
    var maxDimension = 2048
    var watermarkText = "© "
    var watermarkPosition: MediaProcessors.WatermarkPosition = .bottomRight
    var watermarkOpacity: Double = 0.6
    var watermarkSize: Double = 0.05

    // Job
    private(set) var isWorking = false
    private(set) var progress: Double = 0
    private(set) var status: String?
    private(set) var resultSummary: String?
    private(set) var outputs: [URL] = []
    private(set) var extractedText: String?
    private(set) var errorMessage: String?
    @ObservationIgnored private var job: Task<Void, Never>?

    private init() {}

    // MARK: Files

    func add(_ urls: [URL]) {
        let accepted = urls.filter { tool.accepts($0) }
        guard !accepted.isEmpty else {
            errorMessage = tool.acceptsVideo ? "Drop a video file." : "Drop image files."
            return
        }
        if tool.allowsMultiple {
            files.append(contentsOf: accepted.filter { !files.contains($0) })
        } else {
            files = [accepted[0]]
        }
        resetResult()
        Task { await loadDuration() }
    }

    func remove(_ url: URL) {
        files.removeAll { $0 == url }
    }

    func clear() {
        files = []
        videoDuration = nil
        resetResult()
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = tool.contentTypes
        panel.allowsMultipleSelection = tool.allowsMultiple
        panel.canChooseDirectories = false
        panel.message = tool.acceptsVideo ? "Choose a video" : "Choose images"
        NSApp.activate()
        if panel.runModal() == .OK {
            add(panel.urls)
        }
    }

    private func loadDuration() async {
        guard tool == .gif, let url = files.first else {
            videoDuration = nil
            return
        }
        let duration = await MediaProcessors.videoDuration(url)
        guard files.first == url else { return }
        videoDuration = duration
        gifStart = 0
        gifEnd = min(duration ?? 5, MediaProcessors.maxGIFDuration, 10)
    }

    private func resetResult() {
        guard !isWorking else { return }
        progress = 0
        status = nil
        resultSummary = nil
        outputs = []
        extractedText = nil
        errorMessage = nil
    }

    // MARK: Jobs

    var canRun: Bool {
        guard !isWorking, !files.isEmpty else { return false }
        switch tool {
        case .watermark: return !watermarkText.trimmingCharacters(in: .whitespaces).isEmpty
        case .gif: return gifEnd > gifStart
        default: return true
        }
    }

    func run() {
        guard canRun else { return }
        resetResult()
        isWorking = true
        let tool = tool
        let inputs = files
        job = Task {
            await perform(tool, inputs)
            isWorking = false
            job = nil
        }
    }

    func cancel() {
        job?.cancel()
    }

    private func perform(_ tool: MediaTool, _ inputs: [URL]) async {
        var produced: [URL] = []
        var failures: [String] = []

        for (index, url) in inputs.enumerated() {
            if Task.isCancelled { break }
            status = inputs.count > 1 ? "\(index + 1) of \(inputs.count): \(url.lastPathComponent)" : url.lastPathComponent
            let base = Double(index) / Double(inputs.count)
            let share = 1 / Double(inputs.count)
            let report: @MainActor (Double) -> Void = { [weak self] value in
                self?.progress = base + share * min(max(value, 0), 1)
            }

            do {
                switch tool {
                case .compress:
                    let output = try await MediaProcessors.compressVideo(url, level: compressionLevel, progress: report)
                    produced.append(output)
                case .gif:
                    let output = try await MediaProcessors.makeGIF(from: url, start: gifStart, end: gifEnd,
                                                                   fps: gifFPS, width: gifWidth, progress: report)
                    produced.append(output)
                case .convert:
                    let format = imageFormat
                    let quality = jpegQuality
                    let limit = resizes ? maxDimension : nil
                    let output = try await Task.detached(priority: .userInitiated) {
                        try MediaProcessors.convertImage(url, to: format, quality: quality, maxDimension: limit)
                    }.value
                    produced.append(output)
                case .watermark:
                    let text = watermarkText
                    let position = watermarkPosition
                    let opacity = watermarkOpacity
                    let size = watermarkSize
                    let output = try await Task.detached(priority: .userInitiated) {
                        try MediaProcessors.watermark(url, text: text, position: position, opacity: opacity, relativeSize: size)
                    }.value
                    produced.append(output)
                case .text:
                    let image = try await Task.detached(priority: .userInitiated) {
                        try MediaProcessors.loadImage(url, maxDimension: 4096).0
                    }.value
                    let result = try await TextRecognizer.recognize(image)
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        extractedText = [extractedText, inputs.count > 1 ? "— \(url.lastPathComponent) —\n\(text)" : text]
                            .compactMap { $0 }
                            .joined(separator: "\n\n")
                    }
                }
            } catch is CancellationError {
                break
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
            report(1)
        }

        status = nil
        outputs = produced
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
        finish(tool, inputs: inputs, produced: produced, cancelled: Task.isCancelled)
    }

    private func finish(_ tool: MediaTool, inputs: [URL], produced: [URL], cancelled: Bool) {
        if cancelled {
            resultSummary = "Cancelled"
            return
        }

        if tool == .text {
            guard let text = extractedText, !text.isEmpty else {
                if errorMessage == nil { errorMessage = "No text found." }
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            resultSummary = "Copied \(text.count) characters to the clipboard"
            Toast.shared.show("Text copied", message: String(text.prefix(120)), symbol: "text.viewfinder")
            return
        }

        guard !produced.isEmpty else { return }

        let summary: String
        switch tool {
        case .compress:
            let before = inputs.reduce(Int64(0)) { $0 + MediaProcessors.fileSize($1) }
            let after = produced.reduce(Int64(0)) { $0 + MediaProcessors.fileSize($1) }
            let saved = before > 0 ? Int((1 - Double(after) / Double(before)) * 100) : 0
            summary = "\(Self.size(before)) → \(Self.size(after))" + (saved > 0 ? " (−\(saved)%)" : " (no smaller)")
        case .gif:
            summary = "\(produced[0].lastPathComponent) · \(Self.size(MediaProcessors.fileSize(produced[0])))"
        default:
            summary = produced.count == 1 ? produced[0].lastPathComponent : "\(produced.count) files saved next to the originals"
        }
        resultSummary = summary

        FileResultToast.shared.show(
            "\(tool.longTitle) done",
            message: summary,
            symbol: tool.symbol,
            color: .green,
            urls: produced
        )
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
