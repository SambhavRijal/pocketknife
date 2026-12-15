import Foundation
import Observation

/// Time-synced lyrics from LRCLIB (free, no account), fetched once per song and kept in memory.
/// Only runs when lyrics are switched on in Now Playing's options.
@Observable
@MainActor
final class LyricsSource: IslandSource {
    static let shared = LyricsSource()

    let name = "Lyrics"
    private(set) var status: SourceStatus = .off
    private(set) var lines: [(time: Double, text: String)] = []

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var cache: [String: [(time: Double, text: String)]] = [:]

    private init() {}

    func start() {
        guard status == .off else { return }
        status = .running
        load(for: NowPlayingSource.shared.track)
    }

    func stop() {
        task?.cancel()
        lines = []
        status = .off
    }

    func load(for track: NowPlayingTrack?) {
        task?.cancel()
        lines = []
        guard status == .running, let track, !track.title.isEmpty else { return }
        let key = track.identity
        if let cached = cache[key] {
            lines = cached
            return
        }
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
            URLQueryItem(name: "album_name", value: track.album),
            URLQueryItem(name: "duration", value: String(Int(track.duration.rounded()))),
        ]
        guard let url = components.url else { return }
        var request = URLRequest(url: url)
        request.setValue("Pocketknife Dynamic Island (https://github.com/SambhavRijal/pocketknife)",
                         forHTTPHeaderField: "User-Agent")
        task = Task { @MainActor in
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let synced = json["syncedLyrics"] as? String
            else {
                self.cache[key] = []
                return
            }
            guard !Task.isCancelled else { return }
            let parsed = Self.parse(synced)
            self.cache[key] = parsed
            if self.cache.count > 50 { self.cache.removeAll() }
            if NowPlayingSource.shared.track?.identity == key { self.lines = parsed }
        }
    }

    /// The line being sung at `position` seconds.
    func line(at position: Double) -> String? {
        guard !lines.isEmpty else { return nil }
        var low = 0, high = lines.count - 1, found = -1
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= position { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        guard found >= 0 else { return nil }
        let text = lines[found].text
        return text.isEmpty ? nil : text
    }

    /// Parses "[mm:ss.xx] text" lines.
    static func parse(_ lrc: String) -> [(time: Double, text: String)] {
        var result: [(Double, String)] = []
        for raw in lrc.split(separator: "\n") {
            let line = String(raw)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let stamp = line[line.index(after: line.startIndex)..<close]
            let parts = stamp.split(separator: ":")
            guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) else { continue }
            let text = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            result.append((minutes * 60 + seconds, text))
        }
        return result.sorted { $0.0 < $1.0 }
    }
}
