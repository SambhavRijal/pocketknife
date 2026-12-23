import AppKit
import CoreMedia
import ScreenCaptureKit

/// Keeps one display translated.
///
/// The display is captured continuously. Each frame is shown in a click-through window with the
/// translations drawn inside it, so page and text are always the same picture and scroll as one.
/// Every translation remembers the pixels of the text it replaced and is drawn only where those
/// pixels are found again.
///
/// Everything runs on `queue`, except reading and drawing text, which run on `reader`.
final class DisplayTranslator: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Options {
        var sourceLanguage: String
        var targetLanguage: String
        var matchColors: Bool
        var interval: Double
        var readsOnce: Bool
    }
    struct Status {
        var translated: Int
        var languages: Set<String>
    }
    /// text → translation. nil leaves the text alone; a text that's absent is asked for again.
    typealias Resolver = @MainActor @Sendable ([ScreenTextBlock]) async -> [String: String?]

    private let options: Options
    private let resolve: Resolver
    private let colorSpace: CGColorSpace
    private let queue = DispatchQueue(label: "pocketknife.screenTranslate", qos: .userInteractive)
    private let reader = DispatchQueue(label: "pocketknife.screenTranslate.read", qos: .userInitiated)
    private var stream: SCStream?

    // Set once, before `start`.
    var present: ((CapturedFrame, [TranslationOverlayWindow.Placement]) -> Void)?
    var statusChanged: ((Status) -> Void)?
    var failed: ((Error) -> Void)?

    private var last: CapturedFrame?
    private var patches: [TextPatch] = []
    private var results: [String: String?] = [:]
    private var waiting: Set<String> = []
    private var languages: Set<String> = []
    private var nextID = 0
    private var isReading = false, needsRead = false, hasRead = false
    private var isPresenting = false, needsPresent = false, isCancelled = false

    init(options: Options, colorSpace: CGColorSpace, resolve: @escaping Resolver) {
        self.options = options
        self.colorSpace = colorSpace
        self.resolve = resolve
    }

    // MARK: Capture

    func start(display: SCDisplay, size: CGSize, scale: CGFloat, excluding windows: [SCWindow]) async throws {
        let filter = SCContentFilter(display: display, excludingWindows: windows)
        let c = SCStreamConfiguration()
        c.width = Int(size.width * scale)
        c.height = Int(size.height * scale)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        if let name = colorSpace.name { c.colorSpaceName = name }
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.queueDepth = 8
        c.showsCursor = false // the real pointer is drawn above the overlay
        let stream = SCStream(filter: filter, configuration: c, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
        try await stream.startCapture()
    }

    func stop() {
        let old = stream
        stream = nil
        queue.async {
            self.isCancelled = true
            self.patches = []
            self.last = nil
        }
        Task { try? await old?.stopCapture() }
    }

    /// Ask again for texts that were left alone (a language was just downloaded).
    func forgetSkipped() {
        queue.async {
            self.results = self.results.filter { $0.value != nil }
            self.read()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if !self.isCancelled { self.failed?(error) } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isCancelled, type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let frame = CapturedFrame(sample, colorSpace: colorSpace) else { return }
        if let last, last.width == frame.width, last.height == frame.height {
            if last.hashes != frame.hashes { follow(from: last, to: frame) }
        } else {
            patches = []
        }
        last = frame
        show()
        read()
    }

    private func follow(from a: CapturedFrame, to b: CapturedFrame) {
        let strips = CapturedFrame.shifts(from: a, to: b)
        for patch in patches { patch.follow(b, strips) }
        // Text that scrolled away is kept for three screens, so scrolling back is instant.
        patches.removeAll { p in
            guard p.visibleRows == nil else { return false }
            let isOffscreen = p.y + p.height <= 0 || p.y >= b.height
            return isOffscreen ? abs(p.y) > b.height * 3 : p.missedFrames > 90
        }
    }

    private func show() {
        guard let last, !isCancelled else { return }
        // Never queue up behind the main thread: show the newest state when it's free again.
        if isPresenting { needsPresent = true; return }
        isPresenting = true
        present?(last, patches.compactMap { p in
            guard let image = p.image, let rows = p.visibleRows else { return nil }
            return .init(id: p.id, image: image, rect: p.rect, rows: rows, height: p.height)
        })
    }

    /// The main thread has drawn the last frame it was given.
    func presented() {
        queue.async {
            self.isPresenting = false
            if self.needsPresent { self.needsPresent = false; self.show() }
        }
    }

    // MARK: Reading

    private func read() {
        guard let frame = last, !isCancelled, !(options.readsOnce && hasRead) else { return }
        if isReading { needsRead = true; return }
        isReading = true
        needsRead = false
        hasRead = true
        let known = patches.filter { $0.visibleRows != nil && !$0.isStale }.map { ($0.text, $0.rect) }
        let skipped = Set(results.filter { $0.value == nil }.keys)
        let options = options
        reader.async {
            // Fonts are matched here too, so scrolling never waits for it.
            let result = Result { () throws -> [(TextPatch, ScreenTextBlock)] in
                guard let image = frame.cgImage() else { return [] }
                return try ScreenReader.read(image, sourceLanguage: options.sourceLanguage, target: options.targetLanguage)
                    .filter { block in
                        guard let language = block.language, !ScreenReader.same(language, options.targetLanguage),
                              !skipped.contains(block.text) else { return false }
                        return !known.contains { $0.0 == block.text && $0.1.intersects(block.rect) }
                    }
                    .compactMap { block in
                        TextPatch(block: block, frame: frame, matchColors: options.matchColors).map { ($0, block) }
                    }
            }
            self.queue.async {
                switch result {
                case .success(let found): self.add(found, from: frame)
                case .failure(let error): self.failed?(error)
                }
                self.queue.asyncAfter(deadline: .now() + options.interval) {
                    self.isReading = false
                    if self.needsRead { self.read() }
                }
            }
        }
    }

    private func add(_ found: [(TextPatch, ScreenTextBlock)], from frame: CapturedFrame) {
        guard let now = last, !isCancelled, now.width == frame.width, now.height == frame.height else { return }
        // The page may have moved while it was being read: catch up first.
        let strips = now === frame ? nil : CapturedFrame.shifts(from: frame, to: now)
        var ask: [ScreenTextBlock] = []
        for (patch, block) in found {
            if let strips { patch.follow(now, strips) } else { patch.visibleRows = 0..<patch.height }
            guard patch.visibleRows != nil else { continue }
            let area = patch.rect.insetBy(dx: 0, dy: 3)
            let old = patches.filter { $0.visibleRows != nil && $0.rect.insetBy(dx: 0, dy: 3).intersects(area) }
            // Replace only outdated colours, or a part of the same paragraph.
            if old.contains(where: { !$0.isStale && patch.height * 5 <= $0.height * 6 }) { continue }
            // Until the new one is drawn, keep showing the old translation of the same words.
            patch.image = nil
            patch.replaces = old.map(\.id)
            patch.id = nextID
            nextID += 1
            patches.append(patch)
            if results[patch.text] == nil, waiting.insert(patch.text).inserted { ask.append(block) }
            if let language = block.language { languages.insert(language) }
        }
        draw()
        guard !ask.isEmpty else { return }
        Task { [resolve] in
            let answers = await resolve(ask)
            self.queue.async {
                self.waiting.subtract(ask.map(\.text))
                guard !self.isCancelled else { return }
                self.results.merge(answers) { $1 }
                self.patches.removeAll { p in
                    if let known = self.results[p.text] { return known == nil }
                    return p.image == nil && !self.waiting.contains(p.text) // failed: read it again later
                }
                self.draw()
            }
        }
    }

    /// Finished text appears all at once, never word by word.
    private func draw() {
        let ready = patches.compactMap { p -> (TextPatch, String)? in
            guard p.image == nil, !p.isDrawing, let known = results[p.text], let translation = known else { return nil }
            return (p, translation)
        }
        guard !ready.isEmpty else { show(); report(); return }
        ready.forEach { $0.0.isDrawing = true }
        let shown = patches.filter { $0.image != nil }
        reader.async {
            TextPatch.harmonise(ready.map(\.0), with: shown)
            let images = ready.map { $0.0.render($0.1) }
            self.queue.async {
                for (item, image) in zip(ready, images) {
                    item.0.image = image
                    item.0.isDrawing = false
                }
                let replaced = Set(ready.flatMap { $0.0.replaces })
                self.patches.removeAll { replaced.contains($0.id) }
                self.show()
                self.report()
            }
        }
    }

    /// Tells the controller what's showing, once nothing is still being translated or drawn.
    private func report() {
        guard !isCancelled, waiting.isEmpty, !patches.contains(where: \.isDrawing) else { return }
        statusChanged?(Status(translated: patches.filter { $0.image != nil && $0.visibleRows != nil }.count, languages: languages))
    }
}
