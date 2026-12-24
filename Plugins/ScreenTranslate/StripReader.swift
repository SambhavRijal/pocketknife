import CoreGraphics
import Foundation
import Vision

/// One line of recognised text.
struct ReadLine: @unchecked Sendable {
    let text: String, confidence: Float
    /// In pixels of the whole frame, like the boxes of its letters.
    var rect: CGRect
    /// It was read into the next line of its row, and ends where that starts.
    var isShortened = false
    /// Where the lines just above and below start: a column beside this one begins there.
    var starts: [CGFloat] = []
    let box: (Range<String.Index>) -> CGRect?

    init(text: String, confidence: Float, rect: CGRect, box: @escaping (Range<String.Index>) -> CGRect?) {
        self.text = text; self.confidence = confidence; self.rect = rect; self.box = box
    }
}

/// Recognises the text in one area of a frame. From macOS 15 on it does so in several strips at
/// the same time, which reads a full screen in less than half the time.
enum StripReader {
    static func read(_ frame: CapturedFrame, area: CGRect, language: String) throws -> [ReadLine] {
        guard #available(macOS 15, *) else { return try readWhole(frame, area, language) }
        // Vision overlooks lines in very flat pictures, so no strip is lower than this.
        let shared: CGFloat = 112, lowest: CGFloat = 400
        let count = min(5, Int((area.height - shared) / (lowest - shared)))
        guard count > 1 else { return try mended(readTogether(frame, [area], language)[0], frame, area, language) }

        // Strips share some rows, so a line at the edge of one is whole in the other.
        let height = ((area.height + shared * CGFloat(count - 1)) / CGFloat(count)).rounded(.up)
        let strips = (0..<count).map { i in
            let y = i == count - 1 ? area.maxY - height : (area.minY + CGFloat(i) * (height - shared)).rounded()
            return CGRect(x: area.minX, y: y, width: area.width, height: height)
        }
        let read = try readTogether(frame, strips, language)
        // How far from the edge of its strip each was read: further in, more of it was to be seen.
        var lines: [ReadLine] = [], inside: [CGFloat] = [], cut: [ReadLine] = []
        for (i, strip) in strips.enumerated() {
            for line in read[i] {
                let room = min(i > 0 ? line.rect.minY - strip.minY : 1e6, i < count - 1 ? strip.maxY - line.rect.maxY : 1e6)
                // Near an edge the line can go on where this strip didn't look.
                let margin = line.rect.height * 0.35
                if i > 0 && line.rect.minY < strip.minY + margin || i < count - 1 && line.rect.maxY > strip.maxY - margin { cut.append(line); continue }
                if let same = lines.firstIndex(where: { isSame($0.rect, line.rect) }) {
                    let isWider = line.rect.width > lines[same].rect.width * 1.1, isNarrower = line.rect.width * 1.1 < lines[same].rect.width
                    if isWider || !isNarrower && room > inside[same] { lines[same] = line; inside[same] = room }
                } else { lines.append(line); inside.append(room) }
            }
        }
        // Letters taller than what the strips share are whole in neither of them.
        let missing = cut.filter { line in !lines.contains { isSame($0.rect, line.rect) } }
        if !missing.isEmpty {
            var again: [CGRect] = []
            for line in missing {
                let r = line.rect.insetBy(dx: 0, dy: -max(60, line.rect.height * 1.5)).intersection(area)
                let band = CGRect(x: area.minX, y: r.minY.rounded(), width: area.width, height: (r.maxY - r.minY.rounded()).rounded(.down))
                if let i = again.firstIndex(where: { $0.intersects(band) }) { again[i] = again[i].union(band) } else { again.append(band) }
            }
            for (band, more) in zip(again, try readTogether(frame, again, language)) {
                for line in more where line.rect.minY > band.minY + 2 || band.minY <= area.minY {
                    guard line.rect.maxY < band.maxY - 2 || band.maxY >= area.maxY, !lines.contains(where: { isSame($0.rect, line.rect) }),
                          missing.contains(where: { $0.rect.intersects(line.rect) }) else { continue }
                    lines.append(line)
                }
            }
        }
        return try mended(lines, frame, area, language)
    }

    /// Now and then one line is recognised as two, with a letter between them that neither has.
    /// Seen on its own it is read in one go.
    @available(macOS 15, *)
    private static func mended(_ lines: [ReadLine], _ frame: CapturedFrame, _ area: CGRect, _ language: String) throws -> [ReadLine] {
        var pairs: [(Int, Int)] = []
        for i in lines.indices { for j in lines.indices where i != j {
            let a = lines[i].rect, b = lines[j].rect, size = min(a.height, b.height), gap = b.minX - a.maxX
            guard gap > size * 0.2, gap < size * 1.7, abs(a.midY - b.midY) < size * 0.2, abs(a.height - b.height) < size * 0.25, size > 8 else { continue }
            let y0 = max(0, Int(a.minY + size * 0.15)), y1 = min(frame.height, Int(a.maxY - size * 0.15))
            let inked = (max(0, Int(a.maxX))..<min(frame.width, Int(b.minX))).reduce(0) { sum, x in
                let first = Int(frame.luma[y0 * frame.width + x])
                return sum + ((y0..<y1).contains { abs(Int(frame.luma[$0 * frame.width + x]) - first) > 40 } ? 1 : 0)
            }
            if CGFloat(inked) > size * 0.25 { pairs.append((i, j)) }
        } }
        guard !pairs.isEmpty else { return lines }
        let some = Array(pairs.prefix(5))
        let areas = some.map { i, j in lines[i].rect.union(lines[j].rect).insetBy(dx: -lines[i].rect.height, dy: -lines[i].rect.height * 0.6).integral.intersection(area) }
        var gone: Set<Int> = [], new: [ReadLine] = []
        for (pair, found) in zip(some, try readTogether(frame, areas, language)) {
            let whole = lines[pair.0].rect.union(lines[pair.1].rect)
            guard !gone.contains(pair.0), !gone.contains(pair.1),
                  let one = found.first(where: { abs($0.rect.minX - whole.minX) < whole.height * 0.5 && abs($0.rect.maxX - whole.maxX) < whole.height * 0.5 && abs($0.rect.midY - whole.midY) < whole.height * 0.4 }),
                  one.text.count > lines[pair.0].text.count + lines[pair.1].text.count else { continue }
            gone.formUnion([pair.0, pair.1])
            new.append(one)
        }
        return lines.indices.filter { !gone.contains($0) }.map { lines[$0] } + new
    }

    /// The newer interface prepares its own models.
    static func warmUp(_ image: CGImage, _ language: String) {
        guard #available(macOS 15, *) else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached { _ = try? await recognise(image, CGRect(x: 0, y: 0, width: 1, height: 1), 0.05, language); done.signal() }
        done.wait()
    }

    private static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        return !shared.isNull && shared.height > min(a.height, b.height) * 0.5 && shared.width > min(a.width, b.width) * 0.5
    }

    private static func place(_ box: CGRect, _ area: CGRect) -> CGRect {
        CGRect(x: area.minX + box.minX * area.width, y: area.minY + (1 - box.maxY) * area.height, width: box.width * area.width, height: box.height * area.height)
    }

    private static func smallest(_ frame: CapturedFrame, _ area: CGRect) -> Float { Float(0.004 * Double(frame.height) / area.height) }

    /// What the strips had, collected from several threads.
    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [Int: [ReadLine]] = [:], error: Error?
        func add(_ new: [ReadLine], _ index: Int) { lock.withLock { lines[index] = new } }
        func fail(_ error: Error) { lock.withLock { self.error = error } }
        func all(_ count: Int) throws -> [[ReadLine]] {
            try lock.withLock {
                if let error { throw error }
                return (0..<count).map { lines[$0] ?? [] }
            }
        }
    }

    private struct Strip: @unchecked Sendable { let image: CGImage, area: CGRect, smallest: Float }

    @available(macOS 15, *)
    private static func readTogether(_ frame: CapturedFrame, _ areas: [CGRect], _ language: String) throws -> [[ReadLine]] {
        let results = Results(), all = DispatchGroup()
        for (index, area) in areas.enumerated() {
            guard let image = frame.cgImage(area) else { continue }
            let strip = Strip(image: image, area: area, smallest: smallest(frame, area))
            all.enter()
            Task.detached(priority: .userInitiated) {
                do { results.add(try await recognise(strip.image, strip.area, strip.smallest, language), index) } catch { results.fail(error) }
                all.leave()
            }
        }
        all.wait()
        return try results.all(areas.count)
    }

    @available(macOS 15, *)
    private static func recognise(_ image: CGImage, _ area: CGRect, _ smallest: Float, _ language: String) async throws -> [ReadLine] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeightFraction = smallest
        if language == "auto" {
            request.automaticallyDetectsLanguage = true
            request.usesLanguageCorrection = true
        } else {
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = [Locale.Language(identifier: language), Locale.Language(identifier: "en-US")]
            request.usesLanguageCorrection = false
        }
        return try await request.perform(on: image).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return ReadLine(text: candidate.string, confidence: candidate.confidence, rect: place(observation.boundingBox.cgRect, area)) { range in
                candidate.boundingBox(for: range).map { place($0.boundingBox.cgRect, area) }
            }
        }
    }

    private static func readWhole(_ frame: CapturedFrame, _ area: CGRect, _ language: String) throws -> [ReadLine] {
        guard let image = frame.cgImage(area) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = smallest(frame, area)
        if language == "auto" {
            request.automaticallyDetectsLanguage = true
            request.usesLanguageCorrection = true
        } else {
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = [language, "en-US"]
            request.usesLanguageCorrection = false
        }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return ReadLine(text: candidate.string, confidence: candidate.confidence, rect: place(observation.boundingBox, area)) { range in
                (try? candidate.boundingBox(for: range)).map { place($0.boundingBox, area) }
            }
        }
    }
}
