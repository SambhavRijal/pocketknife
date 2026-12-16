import AppKit
import Observation

/// Catches every screenshot the moment it's saved and offers what you'd do next: copy the text
/// in it (read on this Mac), ask Claude about it, keep it on the shelf, or AirDrop it.
/// Pushed by file-system events on the screenshot folder; nothing polls.
@Observable
@MainActor
final class ScreenshotSource: IslandSource {
    static let shared = ScreenshotSource()

    let name = "Screenshots"
    private(set) var status: SourceStatus = .off

    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var folder: URL?

    private init() {}

    /// Where macOS saves screenshots (Screenshot app ▸ Options ▸ Save to), Desktop by default.
    static var screenshotFolder: URL {
        if let custom = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    func start() {
        guard watcher == nil else { return }
        let folder = Self.screenshotFolder
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else {
            status = .needsPermission("Desktop folder")
            return
        }
        self.folder = folder
        known = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { ScreenshotSource.shared.scan() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
        status = .running
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        known = []
        status = .off
        IslandCenter.shared.end(kind: .screenshot)
    }

    private static func isCapture(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard !name.hasPrefix(".") else { return false }
        let prefixes = ["screenshot", "screen shot", "screen recording", "cleanshot", "スクリーンショット"]
        return prefixes.contains { lower.hasPrefix($0) }
    }

    private func scan() {
        guard let folder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let fresh = names.filter { !known.contains($0) && Self.isCapture($0) }
        known = Set(names)
        guard let newest = fresh.last else { return }
        let url = folder.appendingPathComponent(newest)
        let ext = url.pathExtension.lowercased()
        if ["mov", "mp4"].contains(ext) {
            announce(recording: url)
        } else if ["png", "jpg", "jpeg", "heic", "tiff"].contains(ext) {
            announce(screenshot: url)
        }
    }

    private func announce(screenshot url: URL) {
        let thumb = ImageTools.thumbnail(url, maxPixel: 120)
        IslandCenter.shared.show(IslandActivity(
            id: "screenshot", kind: .screenshot,
            leading: thumb.map(IslandGlyph.image) ?? .symbol("camera.viewfinder", .white),
            trailing: .symbol("camera.viewfinder", .white),
            title: "Screenshot", subtitle: url.lastPathComponent, isTransient: true,
            actions: [
                IslandAction(id: "text", title: "Copy Text", symbol: "text.viewfinder", isProminent: true) {
                    Task { @MainActor in LiveText.deliver(await ImageTools.recognizeText(at: url)) }
                },
                IslandAction(id: "ask", title: "Ask Claude", symbol: "sparkle") {
                    ClaudeChat.shared.attach(url)
                    IslandCenter.shared.expand(panel: .claude)
                },
                IslandAction(id: "shelf", title: "Shelf", symbol: "tray.and.arrow.down") {
                    ShelfStore.shared.add([url])
                },
            ]), seconds: IslandSettings.shared.options(.screenshot).seconds)
    }

    private func announce(recording url: URL) {
        IslandCenter.shared.show(IslandActivity(
            id: "screenshot", kind: .screenshot, leading: .symbol("record.circle", .red),
            trailing: .symbol("checkmark", .white), title: "Screen recording saved",
            subtitle: url.lastPathComponent, isTransient: true,
            actions: [
                IslandAction(id: "open", title: "Play", symbol: "play.fill", isProminent: true) { NSWorkspace.shared.open(url) },
                IslandAction(id: "shelf", title: "Shelf", symbol: "tray.and.arrow.down") { ShelfStore.shared.add([url]) },
                IslandAction(id: "airdrop", title: "AirDrop", symbol: "square.and.arrow.up") {
                    NSSharingService(named: .sendViaAirDrop)?.perform(withItems: [url])
                },
            ]), seconds: IslandSettings.shared.options(.screenshot).seconds)
    }
}
