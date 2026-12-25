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
    /// Asked for once more while something was being read, which must not count for them.
    private var asked: Set<UInt64> = []
    private var lastRead = (area: CGRect.null, look: 0)
    /// Rows of text that was translated. The same words often appear many times on a page, and one
    /// that isn't covered is new even though its rows were seen before.
    private var textRows: Set<UInt64> = []
    /// Where such a row was already looked at again.
    private var tried: Set<UInt64> = []
    private var isWaitingForRest = false, isLookingTwice = false
    private var moved: (isUp: Bool, at: DispatchTime)?
    /// The language most of the text was in so far, for labels too short to tell.
    private var mainLanguage: String?
    /// The first part of a page full of new text was read: next comes all of the rest.
    private var hasBegun = false
    /// Rows under the menu bar and other places that are never translated, in pixels.
    private var quiet: [CGRect] = []
    private var windows: [WindowMap.Window] = []
    /// Where every window was lately, newest first, and when it last moved.
    private var trail: [CGWindowID: [CGPoint]] = [:], movedAt: [CGWindowID: Date] = [:], settling = 0
    /// Rows without a translation that were already looked at twice.
    private var lookedTwice: Set<UInt64> = []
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

    /// Where the windows are now, and what to leave alone. In pixels of this display.
    func setWindows(_ windows: [WindowMap.Window], quiet: [CGRect]) {
        queue.async {
            self.note(windows)
            if self.quiet != quiet {
                self.quiet = quiet
                self.patches.removeAll { p in quiet.contains { $0.intersects(p.textRect) } }
                self.show()
            }
            guard let last = self.last else { return }
            if self.track(in: last) { self.show() }
        }
    }

    /// Everything about where the windows are, asked for only when translations got lost.
    var findWindows: (() -> [WindowMap.Window])?

    /// A window that is moved takes its translations along. The picture can be a little older than
    /// what is known about the windows, so the places it was at just before count too.
    private func track(in frame: CapturedFrame) -> Bool {
        for window in windows {
            var places = trail[window.id] ?? []
            if places.first != window.rect.origin { places.insert(window.rect.origin, at: 0) }
            trail[window.id] = Array(places.prefix(6))
        }
        if trail.count > 60 { let now = Set(windows.map(\.id)); trail = trail.filter { now.contains($0.key) } }
        var isMoved = false
        // A thin slice of one can look right in the wrong place while its window moves, so those count too.
        func isLost(_ p: TextPatch) -> Bool {
            guard p.image != nil, let home = p.home else { return false }
            return p.visibleRows.map { $0.count < p.height && !isStill(home.window) } ?? true
        }
        for (id, some) in Dictionary(grouping: patches.filter(isLost), by: { $0.home!.window }) {
            // Those lost just now first: older ones may be left from the page before.
            let lost = some.filter { $0.visibleRows == nil }.sorted { $0.missedFrames < $1.missedFrames } + some.filter { $0.visibleRows != nil }
            guard let places = trail[id], places.count > 1 else { continue }
            func offset(_ p: TextPatch, _ to: CGPoint) -> (Int, Int) { (Int((to.x + p.home!.x).rounded()) - p.x, Int((to.y + p.home!.y).rounded()) - p.y) }
            // One that is found tells where all of them are.
            guard let place = places.first(where: { place in
                lost.prefix(8).contains { p in let (dx, dy) = offset(p, place); return (dx, dy) != (0, 0) && p.move(dx: dx, dy: dy, in: frame) }
            }) else { continue }
            for p in lost where p.visibleRows.map({ $0.count < p.height }) ?? true { let (dx, dy) = offset(p, place); _ = p.move(dx: dx, dy: dy, in: frame) }
            for p in lost where p.visibleRows != nil { seen.formUnion(frame.rowHashes(x: p.x, y: p.y, width: p.width, height: p.height)) }
            isMoved = true
        }
        // Remember where in its window each one is.
        for p in patches where p.visibleRows != nil {
            let middle = CGPoint(x: p.textRect.midX, y: p.textRect.midY)
            guard let window = windows.first(where: { $0.rect.contains(middle) }) else { continue }
            // While it is moving the two don't fit together.
            if p.home?.window == window.id, (trail[window.id]?.count ?? 0) > 1, !isStill(window.id) { continue }
            p.home = (window.id, CGFloat(p.x) - window.rect.minX, CGFloat(p.y) - window.rect.minY)
        }
        return isMoved
    }

    private func note(_ now: [WindowMap.Window]) {
        for window in now where windows.first(where: { $0.id == window.id }).map({ $0.rect.origin != window.rect.origin }) ?? false { movedAt[window.id] = Date() }
        let hasMoved = windows.count != now.count || zip(windows, now).contains { $0 != $1 }
        windows = now
        // Nothing may change on screen anymore once a window has arrived: look at where everything is then.
        guard hasMoved else { return }
        settling += 1
        let turn = settling
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.isCancelled, turn == self.settling, let last = self.last else { return }
            if self.track(in: last) { self.show() }
            for p in self.patches where p.visibleRows == nil && p.y >= 0 && p.y + p.height <= last.height { self.seen.subtract(p.rowHashes) }
            self.read()
        }
    }

    private func isStill(_ id: CGWindowID) -> Bool { (movedAt[id] ?? .distantPast).timeIntervalSinceNow < -0.4 }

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
        let lost = patches.reduce(0) { $0 + ($1.missedFrames > 0 && $1.missedFrames < 30 && $1.image != nil ? 1 : 0) }
        if lost > 2, lost * 3 > patches.count, let findWindows { note(findWindows()) }
        if !windows.isEmpty { _ = track(in: frame) }
        if patches.contains(where: { $0.needsColor && $0.image != nil && !$0.isDrawing }) { draw() } else { show() }
        read()
    }

    private func follow(from a: CapturedFrame, to b: CapturedFrame) {
        let strips = CapturedFrame.shifts(from: a, to: b)
        // Which way the page is going: the new text comes in at that end.
        if let main = strips.filter({ $0.votes > 0 && $0.dy != 0 }).max(by: { $0.votes < $1.votes }) { moved = (main.dy < 0, .now()) }
        let shown = Set(patches.filter { $0.visibleRows != nil }.map(\.id)), wereBare = Set(patches.filter(\.needsColor).map(\.id))
        for patch in patches { patch.follow(b, strips) }
        findLost(shown, in: b)
        recall(in: b)
        for patch in patches {
            // Only the colour behind it changed, as under the mouse: nothing to read there.
            if patch.needsColor, !wereBare.contains(patch.id) { seen.formUnion(b.rowHashes(x: patch.x, y: patch.y, width: patch.width, height: patch.height)) }
            // Selected, not new: there is nothing to read again.
            if patch.selection != nil { seen.formUnion(b.rowHashes(x: patch.x, y: patch.y, width: patch.width, height: patch.height)) }
            // Lost, though it may still be there: have those rows read again.
            if patch.missedFrames == 2, patch.y >= 0, patch.y + patch.height <= b.height { seen.subtract(patch.rowHashes) }
        }
        if !cutOff.isEmpty, patches.contains(where: { $0.lastShift != 0 }) || !cutOff.isEmpty && strips.contains(where: { $0.votes > 0 && $0.dy != 0 }) {
            seen.subtract(cutOff)
            cutOff = []
        }
        // Text that scrolled away is kept for three screens, so scrolling back is instant. What went
        // away in another way, as behind a window, is kept too, up to about 50 MB of it.
        var room = 6_000_000
        let kept = Set(patches.reversed().filter { p in
            guard p.missedFrames > 90, p.image != nil, p.key != nil else { return false }
            room -= p.width * p.height
            return room > 0
        }.map(\.id))
        patches.removeAll { p in
            guard p.visibleRows == nil else { return false }
            let isOffscreen = p.y + p.height <= 0 || p.y >= b.height
            let isGone = isOffscreen ? abs(p.y) > b.height * 3 : p.missedFrames > 90 && !kept.contains(p.id)
            if isGone { seen.subtract(p.rowHashes) }
            return isGone
        }
    }

    /// A page that lights up whatever is under the mouse changes nearly every row as it scrolls, so
    /// none is found again. The letters are still the same: look for those.
    private func findLost(_ shown: Set<Int>, in frame: CapturedFrame) {
        for (_, lost) in Dictionary(grouping: patches.filter { $0.visibleRows == nil && shown.contains($0.id) }, by: \.lastShift) {
            // The longest say most clearly where they are.
            let some = lost.sorted { $0.textRect.width * $0.textRect.height > $1.textRect.width * $1.textRect.height }.prefix(12)
            var best = (dy: 0, count: 0)
            let first = Array(some), places = Array(Set(first.prefix(5).flatMap { $0.places(in: frame) }).subtracting([0]))
            let counts = Self.together(places) { dy in first.filter { self.isFree($0, dy) && $0.isAt(dy: dy, in: frame) }.count }
            for (dy, count) in zip(places, counts) {
                if count > best.count || count == best.count && abs(dy) < abs(best.dy) { best = (dy, count) }
            }
            // The same words can stand elsewhere too, so one alone is not enough when many were lost.
            if best.count > (some.count > 3 ? 1 : 0) {
                moved = (best.dy < 0, .now())
                for p in lost where isFree(p, best.dy) { p.shift(dy: best.dy, in: frame) }
            }
            // One that isn't there after all is looked for alone.
            let left = lost.filter { $0.visibleRows == nil }
            let found = Self.together(left) { p in
                p.places(in: frame).sorted { abs($0) < abs($1) }.lazy.filter { self.isFree(p, $0) && p.isAt(dy: $0, in: frame) }.prefix(3).map { $0 }
            }
            for (p, places) in zip(left, found) {
                if let dy = places.first(where: { isFree(p, $0) }) { p.shift(dy: dy, in: frame) }
            }
        }
    }

    /// On all cores: a frame is on screen for only a few milliseconds. `work` must not change anything.
    private static func together<T, R>(_ items: [T], _ work: (T) -> R) -> [R] {
        guard items.count > 2 else { return items.map(work) }
        nonisolated(unsafe) var results = [R?](repeating: nil, count: items.count)
        nonisolated(unsafe) let items = items
        withoutActuallyEscaping(work) { work in
            nonisolated(unsafe) let work = work
            results.withUnsafeMutableBufferPointer { out in
                nonisolated(unsafe) let out = out
                DispatchQueue.concurrentPerform(iterations: items.count) { out[$0] = work(items[$0]) }
            }
        }
        return results.map { $0! }
    }

    /// Nothing else is shown where this one would be.
    private func isFree(_ p: TextPatch, _ dy: Int) -> Bool {
        let rect = p.textRect.offsetBy(dx: 0, dy: CGFloat(dy))
        return !quiet.contains { $0.intersects(rect) } && !patches.contains { $0 !== p && $0.visibleRows != nil && $0.textRect.insetBy(dx: 0, dy: 3).intersects(rect) }
    }

    /// Words that were translated before are translated the moment they are on screen again, without
    /// being read: after a jump, back in a window that was covered, or the same greeting once more.
    private func recall(in frame: CapturedFrame) {
        let n = Int(LT_STRIPS)
        var known: [UInt64: [TextPatch]] = [:], there: Set<Int> = []
        for p in patches {
            guard let key = p.key else { continue }
            if p.visibleRows != nil { there.insert((p.y + key.row) * n + key.strip) }
            if p.image != nil, !p.isDrawing, !p.needsColor { known[key.hash, default: []].append(p) }
        }
        guard !known.isEmpty else { return }
        var tries = 0
        for i in 0..<n * frame.height {
            let hash = frame.hashes[i]
            guard hash != 0, let same = known[hash], !there.contains(i) else { continue }
            // Hidden ones simply come back.
            for p in same.sorted(by: { $0.visibleRows == nil && $1.visibleRows != nil }).prefix(6) where p.key!.strip == i % n {
                let dy = i / n - p.key!.row - p.y
                guard dy != 0 || p.visibleRows == nil, isFree(p, dy), p.isAt(dy: dy, in: frame) else { continue }
                var next = p
                if p.visibleRows != nil {
                    next = TextPatch(p, y: p.y)
                    next.id = nextID
                    nextID += 1
                    patches.append(next)
                }
                next.shift(dy: dy, in: frame)
                if next.visibleRows != nil { seen.formUnion(frame.rowHashes(x: next.x, y: next.y, width: next.width, height: next.height)) }
                break
            }
            tries += 1
            if tries > 200 { return }
        }
    }

    /// Two readings of the same words can both come back into view. Never one on top of the other:
    /// the one that covers all of the other stays, or else the later one.
    private func separate() {
        let shown = patches.filter { $0.visibleRows != nil && $0.image != nil }.sorted { $0.textRect.minY < $1.textRect.minY }
        var gone: Set<Int> = []
        for (i, a) in shown.enumerated() where !gone.contains(a.id) {
            let r = a.textRect.insetBy(dx: 0, dy: 3)
            for b in shown[(i + 1)...] {
                let q = b.textRect.insetBy(dx: 0, dy: 3)
                if q.minY >= r.maxY { break }
                let shared = r.intersection(q), line = min(a.block.lineHeight, b.block.lineHeight)
                guard !gone.contains(b.id), !shared.isNull, shared.height > line * 0.3, shared.width > min(r.width, q.width) * 0.3 || shared.width > line else { continue }
                let part = shared.width * shared.height, isInA = part > q.width * q.height * 0.8, isInB = part > r.width * r.height * 0.8
                let loser = isInA == isInB ? (a.id < b.id ? a : b) : isInA ? b : a
                gone.insert(loser.id)
                if loser === a { break }
            }
        }
        guard !gone.isEmpty else { return }
        for p in patches where gone.contains(p.id) { readAgain(Set(p.rowHashes)) }
        patches.removeAll { gone.contains($0.id) }
        // What it alone had covered is read again.
        if let last { lookTwice(at: last) }
        queue.async { self.read() }
    }

    private func show() {
        guard let last, !isCancelled else { return }
        separate()
        // Never queue up behind the main thread: show the newest state when it's free again.
        if isPresenting { needsPresent = true; return }
        isPresenting = true
        present?(last, patches.compactMap { p in
            guard let image = p.shownImage, let rows = p.visibleRows else { return nil }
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
        let pad = h / 18
        var top = Int.max, bottom = -1, left = n, right = -1
        var covered = [Bool](repeating: false, count: n * h)
        for p in patches where p.visibleRows != nil || p.y < 0 || p.y + p.height > h {
            let r = p.textRect, s0 = max(0, Int(r.minX) / strip), s1 = min(n - 1, Int(r.maxX) / strip)
            guard s0 <= s1 else { continue }
            for y in frame.rows(Int(r.minY) - 2, Int(r.maxY) + 2) { for s in s0...s1 { covered[y * n + s] = true } }
        }
        var isNew = [Bool](repeating: false, count: n * h), isQuiet = isNew
        if tried.count > 100_000 { tried = [] }
        for q in quiet {
            guard q.maxX > 0, q.minX < CGFloat(w) else { continue }
            let s0 = max(0, Int(q.minX) / strip), s1 = min(n - 1, Int(q.maxX - 1) / strip)
            guard s0 <= s1 else { continue }
            for y in frame.rows(Int(q.minY), Int(q.maxY)) { for s in s0...s1 { isQuiet[y * n + s] = true } }
        }
        for y in 0..<h {
            for s in 0..<n {
                let hash = frame.hashes[y * n + s]
                guard hash != 0, !isQuiet[y * n + s] else { continue }
                // Known text without a translation, back on screen.
                if !seen.contains(hash) || !covered[y * n + s] && textRows.contains(hash) && !tried.contains(Self.key(hash, y)) {
                    isNew[y * n + s] = true
                    top = min(top, y); bottom = y
                    left = min(left, s); right = max(right, s)
                }
            }
        }
        // While the page moves only what comes in at its edge is read, which takes a third of the
        // time. A few odd rows elsewhere can wait until it stands still.
        if let moved, .now() < moved.at + .milliseconds(80), bottom >= top {
            var part: (top: Int, bottom: Int, rows: Int)?, gap = 0
            for i in 0..<h {
                let y = moved.isUp ? h - 1 - i : i
                if (0..<n).contains(where: { isNew[y * n + $0] && !seen.contains(frame.hashes[y * n + $0]) }) {
                    part = part.map { (min($0.top, y), max($0.bottom, y), $0.rows + 1) } ?? (y, y, 1)
                    gap = 0
                } else if let found = part {
                    gap += 1
                    if gap > pad { if found.rows >= pad / 5 { break } else { part = nil } }
                }
            }
            if !isWaitingForRest {
                isWaitingForRest = true
                rest()
            }
            guard let part, part.rows >= pad / 5 else { return nil }
            (top, bottom) = (part.top, part.bottom)
            for y in 0..<h where y < top || y > bottom { for s in 0..<n { isNew[y * n + s] = false } }
        }
        guard bottom >= top else { hasBegun = false; return nil }
        // The first part comes quickly, and is translated while the rest is read in one go.
        let band = !hasBegun && bottom - top > h * 6 / 10 ? h * 36 / 100 : h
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
        // So is one that ends just above what is new, or goes on just below it: the rest of it would
        // become a text of its own, in another size.
        for p in patches where p.visibleRows != nil {
            let r = p.textRect, line = Int(p.block.lineHeight * 1.2), s0 = max(0, Int(r.minX) / strip), s1 = min(n - 1, Int(r.maxX) / strip)
            guard s0 <= s1, p.block.lines.count > 1 || r.width > CGFloat(w) / 8 else { continue }
            func isNext(_ rows: Range<Int>) -> Bool { rows.contains { y in (s0...s1).contains { isNew[y * n + $0] } } }
            if Int(r.minY) < y0 + line, isNext(frame.rows(Int(r.maxY), Int(r.maxY) + line)) { y0 = max(0, min(y0, p.y - 6)) }
            if Int(r.maxY) > y1 - line, isNext(frame.rows(Int(r.minY) - line, Int(r.minY))) { y1 = min(h, max(y1, p.y + p.height + 6)) }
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
        let options = options, main = mainLanguage, quiet = quiet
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
                    // Only a word that was read in part before is put right.
                    let isFuller = known.contains { $0.1.intersects(block.rect) && Self.isPart($0.0, of: block.text) }
                    guard isFuller || Self.holds(newCells, block.rect, frame), !quiet.contains(where: { $0.intersects(block.rect) }) else { return false }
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
                    // The same place, looking the same, gave nothing again: then there is nothing more to get.
                    let whole = frame.rows(Int(area.minY), Int(area.maxY))
                    var hasher = Hasher()
                    for hash in frame.hashes[whole.lowerBound * n..<whole.upperBound * n] { hasher.combine(hash) }
                    let look = hasher.finalize(), isAgain = self.lastRead.area == area && self.lastRead.look == look
                    self.lastRead = (area, look)
                    let done = isAgain ? whole : frame.rows(max(Int(area.minY), reading.readFrom ?? 0), end)
                    // Now that the language is settled, labels that were left alone can be told.
                    if let main = reading.main, main != self.mainLanguage { self.mainLanguage = main; self.seen = []; self.tried = [] }
                    self.seen.formUnion(frame.hashes[done.lowerBound * n..<done.upperBound * n])
                    for cut in reading.cutOff.map({ frame.rows($0.lowerBound, $0.upperBound) }) { self.cutOff.formUnion(frame.hashes[cut.lowerBound * n..<cut.upperBound * n]) }
                    isNew = !found.isEmpty || hasMore || !isAgain && end < rows.upperBound
                    if !isNew || !hasMore, !options.readsOnce { self.hasRead = true }
                    self.add(found, from: frame)
                    self.seen.subtract(self.asked)
                    // What has no translation now won't get one by reading the same again.
                    for y in done {
                        for hash in frame.hashes[y * n..<(y + 1) * n] where self.textRows.contains(hash) && !self.asked.contains(hash) { self.tried.insert(Self.key(hash, y)) }
                    }
                    self.asked = []
                case .failure(let error):
                    self.failed?(error)
                }
                // Something new is followed closely. A video that never holds still is not.
                self.queue.asyncAfter(deadline: .now() + (isNew ? 0 : options.interval)) {
                    self.isReading = false
                    self.read()
                }
                if isNew { self.lookTwice(at: frame) }
            }
        }
    }

    /// As soon as the page stands still, everything that was passed over on the way is read in one go.
    private func rest() {
        queue.asyncAfter(deadline: .now() + 0.07) { [weak self] in
            guard let self, !self.isCancelled, let last = self.last else { return }
            if let moved = self.moved, .now() < moved.at + .milliseconds(80) { self.rest(); return }
            self.isWaitingForRest = false
            self.readUncovered(last, since: last, isFirst: true)
        }
    }

    /// Now and then a line is overlooked, above all in a document that is just opening, and on a
    /// screen that stands still nothing would ever read it again. So what still has no translation
    /// a moment later is read once more, in other strips than before.
    private func lookTwice(at frame: CapturedFrame) {
        guard !options.readsOnce, !isLookingTwice else { return }
        isLookingTwice = true
        queue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.isCancelled else { return }
            self.isLookingTwice = false
            guard let now = self.last else { return }
            // Not while it still moves, is being read or waits for its translations.
            if self.isReading || !self.waiting.isEmpty || self.moved.map({ .now() < $0.at + .milliseconds(400) }) ?? false || now.height != frame.height || now.width != frame.width {
                self.lookTwice(at: now)
                return
            }
            self.readUncovered(now, since: frame, isFirst: false)
        }
    }

    /// Has everything read again that has no translation, once.
    private func readUncovered(_ now: CapturedFrame, since then: CapturedFrame, isFirst: Bool) {
        let n = Int(LT_STRIPS), strip = now.width / n
        var covered = [Bool](repeating: false, count: n * now.height)
        for p in patches where p.visibleRows != nil {
            let r = p.textRect, s0 = max(0, Int(r.minX) / strip), s1 = min(n - 1, Int(r.maxX) / strip)
            guard s0 <= s1 else { continue }
            for y in now.rows(Int(r.minY) - 2, Int(r.maxY) + 2) { for s in s0...s1 { covered[y * n + s] = true } }
        }
        if lookedTwice.count > 200_000 { lookedTwice = [] }
        var again: Set<UInt64> = []
        for i in 0..<n * now.height where !covered[i] {
            let hash = now.hashes[i]
            // Only what stood still meanwhile: a video is new all the time anyway.
            if hash != 0, hash == then.hashes[i], seen.contains(hash), isFirst || !lookedTwice.contains(hash) { again.insert(hash) }
        }
        guard isFirst || again.count > 8 else { return }
        if !isFirst { lookedTwice.formUnion(again) }
        readAgain(again)
        read()
    }

    private func readAgain(_ rows: Set<UInt64>) {
        seen.subtract(rows)
        tried = []
        if isReading { asked.formUnion(rows) }
    }

    private static func letters(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber } }

    private static func isPart(_ a: String, of b: String) -> Bool {
        let a = letters(a), b = letters(b)
        guard !a.isEmpty, b.count > a.count, let at = b.range(of: a) else { return false }
        // "1回" in front of a whole word was an icon. "12" in front of "万回" was not.
        let front = b[..<at.lowerBound]
        return !(front.count == 2 && front.first!.isNumber && !front.last!.isNumber && a.count > 3)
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
            // Part of a word was read first, "する" of "購入する": the whole word always takes its place.
            let isFuller = !old.isEmpty && old.allSatisfy { Self.isPart($0.text, of: patch.text) }
            // Two entries of a menu side by side, now read as one.
            if old.count > 1, !isOutdated, old.allSatisfy({ abs($0.textRect.midY - area.midY) < block.lineHeight * 0.4 }),
               Self.letters(old.sorted { $0.textRect.minX < $1.textRect.minX }.map(\.text).joined()) == Self.letters(patch.text) { continue }
            // The same words again, only taken apart in another way.
            if old.count == 1, !isOutdated, Self.letters(old[0].text) == Self.letters(patch.text), old[0].block.pieces.count <= block.pieces.count { continue }
            if !old.isEmpty, !isOutdated, !isFuller, gain <= loss + max(size(area) * 0.12, block.lineHeight * block.lineHeight * 2) { continue }
            // Until the new one is drawn, keep showing the old translation of the same words.
            patches.removeAll { $0.visibleRows == nil && $0.text == patch.text }
            patch.replaces = old.map(\.id)
            patch.id = nextID
            nextID += 1
            patches.append(patch)
            for text in block.texts where results[text] == nil && waiting.insert(text).inserted { ask[language, default: []].append(text) }
            let r = block.rect
            if textRows.count > 400_000 { textRows = [] }
            textRows.formUnion(frame.rowHashes(x: Int(r.minX), y: Int(r.minY), width: Int(r.width), height: Int(r.height)).lazy.filter { $0 != 0 })
            languages.insert(language)
        }
        dropPassed()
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

    /// Told which texts nobody waits for any more.
    var forget: (@MainActor @Sendable ([String]) -> Void)?

    /// Text that has scrolled away before its translation came would only hold up what is on screen now.
    private func dropPassed() {
        guard waiting.count > 12 else { return }
        let replaced = Set(patches.flatMap(\.replaces))
        var gone: Set<String> = []
        patches.removeAll { p in
            guard p.image == nil, !p.isDrawing, p.visibleRows == nil || replaced.contains(p.id) else { return false }
            seen.subtract(p.rowHashes)
            gone.formUnion(p.block.texts)
            return true
        }
        gone.formIntersection(waiting)
        for p in patches { gone.subtract(p.block.texts) }
        guard !gone.isEmpty, let forget else { return }
        waiting.subtract(gone)
        let texts = Array(gone)
        Task { @MainActor in forget(texts) }
    }

    private func answered(_ answers: Answers) {
        waiting.subtract(answers.keys)
        guard !isCancelled else { return }
        // A long day of reading: what isn't on the screen any more can be asked for again.
        if results.count > 5000 {
            let shown = Set(patches.flatMap(\.block.texts))
            results = results.filter { shown.contains($0.key) }
        }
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
