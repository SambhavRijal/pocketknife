import AppKit
import Observation
import SwiftUI

struct NowPlayingTrack: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: Double
    /// Position at `timestamp`.
    var elapsed: Double
    var timestamp: Date
    var rate: Double
    var isPlaying: Bool
    var artwork: NSImage?
    var bundleID: String?
    var tint: Color = .white

    func position(at date: Date) -> Double {
        guard isPlaying else { return elapsed }
        let moved = elapsed + date.timeIntervalSince(timestamp) * (rate > 0 ? rate : 1)
        return duration > 0 ? min(duration, max(0, moved)) : max(0, moved)
    }

    var identity: String { "\(title)|\(artist)|\(album)" }
}

/// What's playing, from any app.
///
/// Since macOS 15.4 apps can't read the system's Now Playing information directly. Two ways in:
/// 1. **mediaremote-adapter** (preferred, every app incl. browsers): a small framework run through
///    `/usr/bin/perl`, which macOS still allows. Put `mediaremote-adapter.pl` and
///    `MediaRemoteAdapter.framework` in `Resources/Island/MediaRemoteAdapter/`
///    (`Scripts/fetch-mediaremote-adapter.sh` does it). One long-lived process streams changes;
///    nothing polls.
/// 2. **Music and Spotify only**, when the adapter isn't bundled: their distributed
///    notifications, plus AppleScript for artwork and controls.
@Observable
@MainActor
final class NowPlayingSource: IslandSource {
    static let shared = NowPlayingSource()

    let name = "Now Playing"
    private(set) var status: SourceStatus = .off
    private(set) var track: NowPlayingTrack?
    private(set) var usesAdapter = false

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var payload: [String: Any] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var emptyTask: Task<Void, Never>?
    @ObservationIgnored private var coverTask: Task<Void, Never>?
    /// The cover the closed island shows.
    @ObservationIgnored private(set) var shownCover: NSImage?
    @ObservationIgnored private var lastArtworkKey = ""
    @ObservationIgnored private var helperFailures = 0
    @ObservationIgnored private var player: String? // "Music" or "Spotify" for the fallback

    private init() {}

    // MARK: - Lifecycle

    func start() {
        guard status != .running else { return }
        if let adapter = Self.adapterPaths() {
            startAdapter(script: adapter.script, framework: adapter.framework)
        } else {
            startNotifications()
        }
        status = .running
    }

    func stop() {
        guard status != .off else { return }
        process?.terminationHandler = nil
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process?.terminate()
        process = nil
        let distributed = DistributedNotificationCenter.default()
        for observer in observers { distributed.removeObserver(observer) }
        observers = []
        hideTask?.cancel()
        emptyTask?.cancel()
        emptyTask = nil
        coverTask?.cancel()
        coverTask = nil
        shownCover = nil
        payload = [:]
        helperFailures = 0
        buffer = Data()
        track = nil
        lastArtworkKey = ""
        status = .off
        IslandCenter.shared.end(kind: .nowPlaying)
    }

    // MARK: - Adapter

    static func adapterPaths() -> (script: URL, framework: URL)? {
        let bundle = Bundle(for: NowPlayingSource.self)
        guard let folder = bundle.resourceURL?.appendingPathComponent("Island/MediaRemoteAdapter") else { return nil }
        let script = folder.appendingPathComponent("mediaremote-adapter.pl")
        let framework = folder.appendingPathComponent("MediaRemoteAdapter.framework")
        let fm = FileManager.default
        guard fm.fileExists(atPath: script.path), fm.fileExists(atPath: framework.path) else { return nil }
        return (script, framework)
    }

    private func startAdapter(script: URL, framework: URL) {
        usesAdapter = true
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [script.path, framework.path, "stream", "--debounce=150"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil // the helper ended; it would be called again and again
                return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { NowPlayingSource.shared.receive(data) }
            }
        }
        process.terminationHandler = { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let source = NowPlayingSource.shared
                    guard source.status == .running, source.usesAdapter else { return }
                    // Restart after a crash, a little later; if it keeps failing, use the fallback.
                    source.process = nil
                    source.helperFailures += 1
                    guard source.helperFailures < 4 else { return source.startNotifications() }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(3))
                        guard source.status == .running, source.process == nil,
                              let paths = NowPlayingSource.adapterPaths() else { return }
                        source.startAdapter(script: paths.script, framework: paths.framework)
                    }
                }
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            usesAdapter = false
            startNotifications()
        }
    }

    private func receive(_ data: Data) {
        helperFailures = 0
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
            else { continue }
            let diff = object["diff"] as? Bool ?? false
            let incoming = object["payload"] as? [String: Any] ?? [:]
            if diff {
                for (key, value) in incoming {
                    if value is NSNull { payload[key] = nil } else { payload[key] = value }
                }
            } else {
                payload = incoming
            }
            applyAdapterPayload()
        }
    }

    private func applyAdapterPayload() {
        let p = payload
        guard let title = p["title"] as? String, !title.isEmpty else {
            // Players report nothing for a moment between two songs. Wait before believing it, or
            // the island would show something else and then switch back.
            guard track != nil, emptyTask == nil else { return }
            emptyTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                self?.emptyTask = nil
                self?.setTrack(nil)
            }
            return
        }
        emptyTask?.cancel()
        emptyTask = nil
        let bundleID = (p["parentApplicationBundleIdentifier"] as? String) ?? (p["bundleIdentifier"] as? String)
        if let bundleID, IslandSettings.shared.config.nowPlaying.ignoredApps.contains(bundleID) {
            setTrack(nil)
            return
        }
        var track = NowPlayingTrack(
            title: title,
            artist: p["artist"] as? String ?? "",
            album: p["album"] as? String ?? "",
            duration: Self.number(p["duration"]) ?? 0,
            elapsed: Self.number(p["elapsedTime"]) ?? 0,
            timestamp: Self.date(p["timestamp"]) ?? Date(),
            rate: Self.number(p["playbackRate"]) ?? 1,
            isPlaying: p["playing"] as? Bool ?? ((Self.number(p["playbackRate"]) ?? 0) > 0),
            artwork: self.track?.identity == "\(title)|\(p["artist"] as? String ?? "")|\(p["album"] as? String ?? "")" ? self.track?.artwork : nil,
            bundleID: bundleID,
            tint: self.track?.tint ?? .white)
        if let base64 = p["artworkData"] as? String {
            let key = "\(track.identity)#\(base64.count)"
            if key != lastArtworkKey || track.artwork == nil, let data = Data(base64Encoded: base64), let image = NSImage(data: data) {
                lastArtworkKey = key
                track.artwork = Self.downsample(image)
                track.tint = Self.averageColor(of: image)
            }
        }
        setTrack(track)
    }

    private static func number(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    private static func date(_ value: Any?) -> Date? {
        if let s = value as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        }
        if let n = number(value) { return n > 1e12 ? Date(timeIntervalSince1970: n / 1000) : Date(timeIntervalSince1970: n) }
        return nil
    }

    private func adapterCommand(_ arguments: [String]) {
        guard let paths = Self.adapterPaths() else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [paths.script.path, paths.framework.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    // MARK: - Music / Spotify fallback

    private func startNotifications() {
        usesAdapter = false
        let distributed = DistributedNotificationCenter.default()
        let names = ["com.apple.Music.playerInfo": "Music", "com.spotify.client.PlaybackStateChanged": "Spotify"]
        for (name, app) in names {
            let token = distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { note in
                let info = note.userInfo ?? [:]
                MainActor.assumeIsolated {
                    NowPlayingSource.shared.receiveNotification(info, from: app)
                }
            }
            observers.append(token)
        }
    }

    private func receiveNotification(_ info: [AnyHashable: Any], from app: String) {
        let state = info["Player State"] as? String ?? ""
        if state == "Stopped" {
            if player == app { setTrack(nil) }
            return
        }
        player = app
        let bundleID = app == "Music" ? "com.apple.Music" : "com.spotify.client"
        if IslandSettings.shared.config.nowPlaying.ignoredApps.contains(bundleID) { return }
        let title = info["Name"] as? String ?? ""
        let artist = info["Artist"] as? String ?? ""
        let album = info["Album"] as? String ?? ""
        let durationMs = Self.number(info["Total Time"]) ?? Self.number(info["Duration"]) ?? 0
        var elapsed = Self.number(info["Playback Position"]) ?? 0
        if app == "Music" { elapsed = Self.runScript("tell application \"Music\" to get player position").flatMap(Double.init) ?? 0 }

        var track = NowPlayingTrack(title: title, artist: artist, album: album, duration: durationMs / 1000,
                                    elapsed: elapsed, timestamp: Date(), rate: 1, isPlaying: state == "Playing",
                                    artwork: nil, bundleID: bundleID)
        if let current = self.track, current.identity == track.identity {
            track.artwork = current.artwork
            track.tint = current.tint
            setTrack(track)
        } else {
            setTrack(track)
            loadArtwork(app: app, identity: track.identity)
        }
    }

    private func loadArtwork(app: String, identity: String) {
        if app == "Music" {
            let script = NSAppleScript(source: "tell application \"Music\" to get raw data of artwork 1 of current track")
            var error: NSDictionary?
            let result = script?.executeAndReturnError(&error)
            if let data = result?.data, let image = NSImage(data: data) {
                applyArtwork(image, identity: identity)
            }
        } else if let urlString = Self.runScript("tell application \"Spotify\" to get artwork url of current track"),
                  let url = URL(string: urlString) {
            Task { @MainActor in
                guard let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data) else { return }
                self.applyArtwork(image, identity: identity)
            }
        }
    }

    private func applyArtwork(_ image: NSImage, identity: String) {
        guard var track, track.identity == identity else { return }
        track.artwork = Self.downsample(image)
        track.tint = Self.averageColor(of: image)
        setTrack(track)
    }

    @discardableResult
    private static func runScript(_ source: String) -> String? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result?.stringValue : nil
    }

    // MARK: - Publishing

    private func setTrack(_ newValue: NowPlayingTrack?) {
        guard newValue != track else { return }
        if newValue?.identity != track?.identity, IslandSettings.shared.config.nowPlaying.lyrics {
            LyricsSource.shared.load(for: newValue)
        }
        track = newValue
        publish()
    }

    private func publish() {
        hideTask?.cancel()
        guard let track else {
            coverTask?.cancel()
            coverTask = nil
            shownCover = nil
            IslandCenter.shared.end(kind: .nowPlaying)
            return
        }
        let options = IslandSettings.shared.config.nowPlaying
        var leading: IslandGlyph = .symbol("music.note", IslandTheme.legible(track.tint))
        if options.showArtwork {
            if let artwork = track.artwork {
                coverTask?.cancel()
                coverTask = nil
                shownCover = artwork
                leading = .image(artwork)
            } else if let shownCover {
                // The new cover comes a moment after the song: keep the last one until then.
                // One wait, however often the player reports meanwhile.
                leading = .image(shownCover)
                if coverTask == nil {
                    coverTask = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(1.5))
                        guard !Task.isCancelled, let self else { return }
                        self.coverTask = nil
                        self.shownCover = nil
                        self.publish()
                    }
                }
            }
        }
        // Paused is a pause sign: four still bars don't say anything.
        let trailing: IslandGlyph = options.waveform == .off || !track.isPlaying
            ? .symbol(track.isPlaying ? "play.fill" : "pause.fill", IslandTheme.ink)
            : .waveform(options.waveform == .tinted ? track.tint : .white, track.isPlaying)
        IslandCenter.shared.show(IslandActivity(
            kind: .nowPlaying, leading: leading, trailing: trailing,
            title: track.title, subtitle: track.artist,
            actions: [IslandAction(id: "playPause", title: track.isPlaying ? "Pause" : "Play",
                                   symbol: track.isPlaying ? "pause.fill" : "play.fill") { NowPlayingSource.shared.playPause() }]))

        if !track.isPlaying, options.hideAfterPausedMinutes > 0 {
            let minutes = options.hideAfterPausedMinutes
            hideTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled, NowPlayingSource.shared.track?.isPlaying == false else { return }
                IslandCenter.shared.end(kind: .nowPlaying)
            }
        }
    }

    // MARK: - Controls

    func playPause() {
        if usesAdapter {
            adapterCommand(["send", "2"])
        } else if let player {
            Self.runScript("tell application \"\(player)\" to playpause")
        }
        optimisticToggle()
    }

    func next() {
        if usesAdapter { adapterCommand(["send", "4"]) }
        else if let player { Self.runScript("tell application \"\(player)\" to next track") }
    }

    func previous() {
        if usesAdapter { adapterCommand(["send", "5"]) }
        else if let player { Self.runScript("tell application \"\(player)\" to previous track") }
    }

    func skip(by seconds: Double) {
        guard let track else { return }
        seek(to: track.position(at: Date()) + seconds)
    }

    func seek(to position: Double) {
        guard var track else { return }
        let target = max(0, track.duration > 0 ? min(track.duration, position) : position)
        if usesAdapter {
            adapterCommand(["seek", String(Int(target * 1_000_000))])
        } else if let player {
            Self.runScript("tell application \"\(player)\" to set player position to \(target)")
        }
        track.elapsed = target
        track.timestamp = Date()
        self.track = track
    }

    /// Flips the play state right away so the button responds; the next update corrects it.
    private func optimisticToggle() {
        guard var track else { return }
        track.elapsed = track.position(at: Date())
        track.timestamp = Date()
        track.isPlaying.toggle()
        self.track = track
        publish()
    }

    // MARK: - Images

    /// A square copy, big enough for the record. Wide pictures (video covers) are cropped, not squashed.
    private static func downsample(_ image: NSImage, to side: CGFloat = 256) -> NSImage {
        let size = NSSize(width: side, height: side)
        let output = NSImage(size: size)
        output.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        let scale = side / max(1, min(image.size.width, image.size.height))
        let drawn = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: NSRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2, width: drawn.width, height: drawn.height),
                   from: .zero, operation: .copy, fraction: 1)
        output.unlockFocus()
        return output
    }

    /// Average colour of the artwork, brightened so it reads on black.
    private static func averageColor(of image: NSImage) -> Color {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .white }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .white }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        var color = NSColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                            blue: CGFloat(pixel[2]) / 255, alpha: 1)
        if let hsb = color.usingColorSpace(.deviceRGB) {
            color = NSColor(hue: hsb.hueComponent, saturation: min(1, hsb.saturationComponent * 1.2),
                            brightness: max(0.75, hsb.brightnessComponent), alpha: 1)
        }
        return Color(nsColor: color)
    }
}
