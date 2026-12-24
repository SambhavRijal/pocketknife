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
/// Everything runs on `queue`, except reading (`reader`) and drawing (`drawer`).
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
    typealias Answers = [String: String?]
    /// Texts of one language → translations, delivered as they become ready. nil leaves a text alone.
    typealias Resolver = @MainActor @Sendable (_ texts: [String], _ language: String, _ deliver: @escaping @Sendable (Answers) -> Void) -> Void

    private let options: Options
    private let resolve: Resolver
    private let colorSpace: CGColorSpace
    private let queue = DispatchQueue(label: "pocketknife.screenTranslate", qos: .userInteractive)
    private let reader = DispatchQueue(label: "pocketknife.screenTranslate.read", qos: .userInitiated)
    /// Drawing has its own, so finished text never waits for the next part to be read.
    private let drawer = DispatchQueue(label: "pocketknife.screenTranslate.draw", qos: .userInteractive)
    private var stream: SCStream?

    // Set once, before `start`.
    var present: ((CapturedFrame, [TranslationOverlayWindow.Placement]) -> Void)?
    var statusChanged: ((Status) -> Void)?
    var failed: ((Error) -> Void)?

    private var last: CapturedFrame?
    private var patches: [TextPatch] = []
    private var results: Answers = [:]
    private var waiting: Set<String> = []
    private var languages: Set<String> = []
    private var nextID = 0
    private var isReading = false, needsRead = false, hasRead = false
    /// Rows that were read before, wherever they are on screen now. Only new ones are read again.
    private var seen: Set<UInt64> = []
    /// Rows of text that was only half on screen. Once the page moves they are looked at again.
    private var cutOff: Set<UInt64> = []
    /// Rows of text that was translated. The same words often appear many times on a page, and one
    /// that isn't covered is new even though its rows were seen before.
    private var textRows: Set<UInt64> = []
    /// Where such a row was already looked at again.
    private var tried: Set<UInt64> = []
    private var moved: (isUp: Bool, at: DispatchTime)?
    /// The language most of the text was in so far, for labels too short to tell.
    private var mainLanguage: String?
    /// The first part of a page full of new text was read: next comes all of the rest.
    private var hasBegun = false
    private var isPresenting = false, needsPresent = false, isCancelled = false
    /// A web page is translating itself: what is read now would be gone in a moment.
    private var waitsUntil: DispatchTime?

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

    /// Leaves the screen alone while a page translates its own text, but never for long.
    func setWaiting(_ on: Bool) {
        queue.async {
            guard on != (self.waitsUntil != nil) else { return }
            self.waitsUntil = on ? .now() + 2.5 : nil
            if on { self.queue.asyncAfter(deadline: .now() + 2.6) { self.read() } } else { self.read() }
        }
    }

    /// Ask again for texts that were left alone (a language was just downloaded).
    func forgetSkipped() {
        queue.async {
            self.results = self.results.filter { $0.value != nil }
            self.seen = []
            self.tried = []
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
        receive(frame)
    }

    private func receive(_ frame: CapturedFrame) {
        if let last, last.width == frame.width, last.height == frame.height {
            if last.hashes != frame.hashes { follow(from: last, to: frame) }
        } else {
            patches = []
            seen = []
        }
        last = frame
        if patches.contains(where: { $0.needsColor && $0.image != nil && !$0.isDrawing }) { draw() } else { show() }
        read()
    }

    private func follow(from a: CapturedFrame, to b: CapturedFrame) {
        let strips = CapturedFrame.shifts(from: a, to: b)
        // Which way the page is going: the new text comes in at that end.
        if let main = strips.filter({ $0.votes > 0 && $0.dy != 0 }).max(by: { $0.votes < $1.votes }) { moved = (main.dy < 0, .now()) }
        for patch in patches {
            patch.follow(b, strips)
            // Lost, though it may still be there: have those rows read again.
            if patch.missedFrames == 2, patch.y >= 0, patch.y + patch.height <= b.height { seen.subtract(patch.rowHashes) }
        }
        if !cutOff.isEmpty, strips.contains(where: { $0.votes > 0 && $0.dy != 0 }) {
            seen.subtract(cutOff)
            cutOff = []
        }
        // Text that scrolled away is kept for three screens, so scrolling back is instant.
        patches.removeAll { p in
            guard p.visibleRows == nil else { return false }
            let isOffscreen = p.y + p.height <= 0 || p.y >= b.height
            let isGone = isOffscreen ? abs(p.y) > b.height * 3 : p.missedFrames > 90
            if isGone { seen.subtract(p.rowHashes) }
            return isGone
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

    /// The part of a frame that holds something new, grown to whole paragraphs. A full screen is
    /// read from the top in bands, so its first translations are up while the rest is still read.
    private func nextArea(_ frame: CapturedFrame) -> (area: CGRect, rows: Range<Int>, hasMore: Bool, isNew: [Bool])? {
        let n = Int(LT_STRIPS), w = frame.width, h = frame.height, strip = w / n
        var top = Int.max, bottom = -1, left = n, right = -1
        var covered = [Bool](repeating: false, count: n * h)
        for p in patches where p.visibleRows != nil || p.y < 0 || p.y + p.height > h {
            let r = p.textRect, s0 = max(0, Int(r.minX) / strip), s1 = min(n - 1, Int(r.maxX) / strip)
            guard s0 <= s1 else { continue }
            for y in frame.rows(Int(r.minY) - 2, Int(r.maxY) + 2) { for s in s0...s1 { covered[y * n + s] = true } }
        }
        var isNew = [Bool](repeating: false, count: n * h)
        if tried.count > 100_000 { tried = [] }
        for y in 0..<h {
            for s in 0..<n {
                let hash = frame.hashes[y * n + s]
                guard hash != 0 else { continue }
                // Known text without a translation, back on screen.
                if !seen.contains(hash) || !covered[y * n + s] && textRows.contains(hash) && !tried.contains(Self.key(hash, y)) {
                    isNew[y * n + s] = true
                    top = min(top, y); bottom = y
                    left = min(left, s); right = max(right, s)
                }
            }
        }
        guard bottom >= top else { hasBegun = false; return nil }
        // The first part comes quickly, and is translated while the rest is read in one go.
        let pad = h / 18, band = !hasBegun && bottom - top > h * 6 / 10 ? h * 36 / 100 : h
        var y0 = max(0, top - pad), y1 = min(h, bottom + 1 + pad)
        // While the page scrolls up, new text comes in at the bottom: read that first, or it would
        // have to wait for text that is about to leave.
        let isFromBottom = moved.map { $0.isUp && DispatchTime.now().uptimeNanoseconds - $0.at.uptimeNanoseconds < 150_000_000 } ?? false
        if y1 - y0 > band + pad * 2 {
            if isFromBottom { y0 = max(0, bottom - band) } else { y1 = min(h, top + band) }
        }
        // A paragraph that is partly new is read again from its first line.
        for p in patches where p.visibleRows != nil && p.y < y1 && p.y + p.height > y0 && Self.holds(isNew, p.textRect, frame) {
            y0 = max(0, min(y0, p.y - 6))
            if p.y + p.height > y1, y1 < h { y1 = min(h, p.y + p.height + 6) }
        }
        let x0 = max(0, left * strip - pad), x1 = right == n - 1 ? w : min(w, (right + 1) * strip + pad)
        // Text cut off at the side would be misread, so only leave out empty columns.
        let isWide = x1 - x0 > w * 6 / 10 || !frame.isEmpty(column: x0, y0, y1) || !frame.isEmpty(column: x1, y0, y1)
        return (CGRect(x: isWide ? 0 : x0, y: y0, width: isWide ? w : x1 - x0, height: y1 - y0), frame.rows(max(top, y0), min(bottom + 1, y1)), bottom >= y1 || top < y0, isNew)
    }

    private static func holds(_ isNew: [Bool], _ rect: CGRect, _ frame: CapturedFrame) -> Bool {
        let n = Int(LT_STRIPS), strip = frame.width / n
        let s0 = max(0, Int(rect.minX) / strip), s1 = min(n - 1, Int(rect.maxX) / strip)
        let y0 = max(0, Int(rect.minY)), y1 = min(frame.height, Int(rect.maxY))
        guard s0 <= s1, y0 < y1 else { return false }
        return (y0..<y1).contains { y in (s0...s1).contains { isNew[y * n + $0] } }
    }

    private static func key(_ hash: UInt64, _ y: Int) -> UInt64 { hash &+ UInt64(truncatingIfNeeded: y) &* 0x9E37_79B9_7F4A_7C15 }

    private func read() {
        guard let frame = last, !isCancelled, !(options.readsOnce && hasRead) else { return }
        if let waitsUntil, .now() < waitsUntil { return }
        if isReading { needsRead = true; return }
        needsRead = false
        guard let (area, rows, hasMore, newCells) = nextArea(frame) else {
            if !hasRead || options.readsOnce { hasRead = true; report() }
            return
        }
        isReading = true
        hasBegun = hasMore
        let known = patches.filter { $0.visibleRows != nil && !$0.isStale }.map { ($0.text, $0.rect) }
        let skipped = Set(results.filter { $0.value == nil }.keys)
        let options = options, main = mainLanguage
        reader.async {
            // Fonts are matched here too, so scrolling never waits for it.
            let result = Result { () throws -> ([(TextPatch, ScreenTextBlock)], ScreenReader.Reading) in
                let reading = try ScreenReader.read(frame, area: area, sourceLanguage: options.sourceLanguage, target: options.targetLanguage, main: main)
                let new = reading.blocks.filter { block in
                    guard let language = block.language, !ScreenReader.same(language, options.targetLanguage),
                          Int(block.rect.maxY) >= rows.lowerBound,
                          !block.pieces.compactMap(\.words).allSatisfy(skipped.contains) else { return false }
                    // Read again only because something beside it changed, like a video or a clock:
                    // what is already there stays exactly as it is.
                    guard Self.holds(newCells, block.rect, frame) else { return false }
                    let text = block.text
                    return !known.contains { $0.0 == text && $0.1.intersects(block.rect) }
                }
                _ = frame.bgra // made once, before many threads want it
                var made = [TextPatch?](repeating: nil, count: new.count)
                made.withUnsafeMutableBufferPointer { made in
                    nonisolated(unsafe) let made = made
                    DispatchQueue.concurrentPerform(iterations: new.count) { i in
                        made[i] = TextPatch(block: new[i], frame: frame, matchColors: options.matchColors)
                    }
                }
                return (zip(made, new).compactMap { patch, block in patch.map { ($0, block) } }, reading)
            }
            self.queue.async {
                guard !self.isCancelled else { return }
                var isNew = true
                switch result {
                case .success(let (found, reading)):
                    // Always get further down than last time, whatever was cut off.
                    let isLast = Int(area.maxY) >= frame.height
                    let end = isLast ? frame.height : min(Int(area.maxY), max(reading.unreadFrom ?? .max, Int(area.minY) + Int(area.height) / 3))
                    let n = Int(LT_STRIPS)
                    if self.seen.count > 400_000 { self.seen = [] }
                    let done = frame.rows(max(Int(area.minY), reading.readFrom ?? 0), end)
                    self.seen.formUnion(frame.hashes[done.lowerBound * n..<done.upperBound * n])
                    for cut in reading.cutOff.map({ frame.rows($0.lowerBound, $0.upperBound) }) { self.cutOff.formUnion(frame.hashes[cut.lowerBound * n..<cut.upperBound * n]) }
                    isNew = !found.isEmpty || hasMore || end < rows.upperBound
                    if !isNew || !hasMore, !options.readsOnce { self.hasRead = true }
                    self.add(found, from: frame)
                    // What has no translation now won't get one by reading the same again.
                    for y in done {
                        for hash in frame.hashes[y * n..<(y + 1) * n] where self.textRows.contains(hash) { self.tried.insert(Self.key(hash, y)) }
                    }
                case .failure(let error):
                    self.failed?(error)
                }
                // Something new is followed closely. A video that never holds still is not.
                self.queue.asyncAfter(deadline: .now() + (isNew ? 0 : options.interval)) {
                    self.isReading = false
                    self.read()
                }
            }
        }
    }

    private func add(_ found: [(TextPatch, ScreenTextBlock)], from frame: CapturedFrame) {
        guard let now = last, !isCancelled, now.width == frame.width, now.height == frame.height else { return }
        // The page may have moved while it was being read: catch up first.
        let strips = now === frame ? nil : CapturedFrame.shifts(from: frame, to: now)
        var ask: [String: [String]] = [:]
        let first = nextID
        for (patch, block) in found {
            guard let language = block.language else { continue }
            if let strips { patch.follow(now, strips) } else { patch.visibleRows = 0..<patch.height }
            guard patch.visibleRows != nil else {
                seen.subtract(patch.rowHashes) // it moved too far meanwhile: look again
                continue
            }
            let area = block.rect.offsetBy(dx: 0, dy: CGFloat(patch.y) - patch.originalY)
            let old = patches.filter {
                guard $0.visibleRows != nil else { return false }
                // Boxes of neighbours can touch; the same text overlaps for most of its length.
                let shared = $0.textRect.insetBy(dx: 0, dy: 3).intersection(area.insetBy(dx: 0, dy: 3))
                return !shared.isNull && (shared.width > min($0.textRect.width, area.width) * 0.3
                    || shared.width > block.lineHeight && shared.height > block.lineHeight * 0.4) // never two on top of each other
            }
            // Of two readings of the same paragraph the one that covers more of it stays.
            func size(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
            var gain = size(area), loss: CGFloat = 0
            for was in old {
                let shared = size(was.textRect.intersection(area))
                gain -= shared
                if !was.isStale { loss += size(was.textRect) - shared }
            }
            let isOutdated = !old.isEmpty && old.allSatisfy(\.isStale)
            if !old.isEmpty, !isOutdated, gain <= loss + max(size(area) * 0.12, block.lineHeight * block.lineHeight * 2) { continue }
            // Until the new one is drawn, keep showing the old translation of the same words.
            patches.removeAll { $0.visibleRows == nil && $0.text == patch.text }
            patch.replaces = old.map(\.id)
            patch.id = nextID
            nextID += 1
            patches.append(patch)
            for text in block.texts where results[text] == nil && waiting.insert(text).inserted { ask[language, default: []].append(text) }
            let r = block.rect
            textRows.formUnion(frame.rowHashes(x: Int(r.minX), y: Int(r.minY), width: Int(r.width), height: Int(r.height)).lazy.filter { $0 != 0 })
            languages.insert(language)
            mainLanguage = language
        }
        TextPatch.harmonise(patches.filter { $0.id >= first }, with: patches.filter { $0.id < first })
        draw()
        for (language, texts) in ask {
            Task { @MainActor [resolve] in
                resolve(texts, language) { answers in
                    self.queue.async { self.answered(answers) }
                }
            }
        }
    }

    private func answered(_ answers: Answers) {
        waiting.subtract(answers.keys)
        guard !isCancelled else { return }
        results.merge(answers) { $1 }
        // Nothing in it could be translated: leave the original alone.
        patches.removeAll { p in
            p.image == nil && !p.isDrawing && p.block.texts.allSatisfy { if let known = results[$0] { known == nil } else { false } }
        }
        draw()
    }

    /// Every paragraph appears the moment all of it is translated, never word by word.
    private func draw() {
        let ready = patches.filter { p in
            (p.image == nil || p.needsColor) && !p.isDrawing && p.block.texts.allSatisfy { results[$0] != nil }
        }
        guard !ready.isEmpty else { show(); report(); return }
        ready.forEach { $0.isDrawing = true; $0.needsColor = false }
        let answers = results
        drawer.async {
            let images = ready.map { $0.render(answers) }
            self.queue.async {
                for (patch, image) in zip(ready, images) {
                    patch.image = image
                    patch.isDrawing = false
                }
                let done = ready.filter { $0.image != nil }
                let replaced = Set(done.flatMap(\.replaces)), failed = Set(ready.filter { $0.image == nil }.map(\.id))
                self.patches.removeAll { replaced.contains($0.id) || failed.contains($0.id) }
                self.show()
                self.report()
            }
        }
    }

    /// Tells the controller what's showing, once nothing is still being translated or drawn.
    private func report() {
        guard !isCancelled, hasRead, waiting.isEmpty, !patches.contains(where: \.isDrawing) else { return }
        statusChanged?(Status(translated: patches.filter { $0.image != nil && $0.visibleRows != nil }.count, languages: languages))
    }
}
