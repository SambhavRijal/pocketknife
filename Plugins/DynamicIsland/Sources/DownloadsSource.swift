import AppKit
import Observation

/// Downloads in progress and when they finish, from file-system events on the watched folders
/// (Safari's `.download`, Chrome's `.crdownload`, Firefox's `.part` and others). Safari also
/// reports progress inside its `.download` package.
@Observable
@MainActor
final class DownloadsSource: IslandSource {
    static let shared = DownloadsSource()

    let name = "Downloads"
    private(set) var status: SourceStatus = .off

    private struct Watch {
        let folder: URL
        let source: DispatchSourceFileSystemObject
    }

    @ObservationIgnored private var watches: [Watch] = []
    /// In-progress file path → its folder.
    @ObservationIgnored private var inProgress: [String: URL] = [:]

    private static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial", "opdownload", "tmp"]

    private init() {}

    func start() {
        guard watches.isEmpty else { return }
        for path in IslandSettings.shared.config.downloads.folders {
            let folder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            let descriptor = open(folder.path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { DownloadsSource.shared.scan(folder, announce: true) }
            }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            watches.append(Watch(folder: folder, source: source))
            scan(folder, announce: false)
        }
        status = watches.isEmpty ? .needsPermission("Downloads folder") : .running
    }

    func stop() {
        for watch in watches { watch.source.cancel() }
        watches = []
        inProgress = [:]
        status = .off
        IslandCenter.shared.end(kind: .download)
    }

    private func scan(_ folder: URL, announce: Bool) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        let partials = Set(names.filter { Self.partialExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .map { folder.appendingPathComponent($0).path })

        // New and still-running downloads.
        for path in partials {
            let isNew = inProgress[path] == nil
            inProgress[path] = folder
            guard announce else { continue }
            let url = URL(fileURLWithPath: path)
            let display = Self.finalName(for: url)
            let progress = Self.safariProgress(url)
            let id = "download:\(path)"
            if isNew || IslandCenter.shared.activities[id] != nil {
                IslandCenter.shared.show(IslandActivity(
                    id: id, kind: .download, leading: .symbol("arrow.down.circle.fill", .blue),
                    trailing: progress.map { IslandGlyph.ring($0, .blue) } ?? IslandGlyph.symbol("ellipsis", .white),
                    title: "Downloading \(display)", isTransient: false))
            }
        }

        // Finished or cancelled.
        for (path, owner) in inProgress where owner == folder && !partials.contains(path) {
            inProgress[path] = nil
            let id = "download:\(path)"
            IslandCenter.shared.end(id: id)
            let finished = owner.appendingPathComponent(Self.finalName(for: URL(fileURLWithPath: path)))
            guard announce, fm.fileExists(atPath: finished.path) else { continue }
            IslandCenter.shared.show(IslandActivity(
                id: "downloaded:\(finished.path)", kind: .download,
                leading: .symbol("checkmark.circle.fill", .green), trailing: .text("Done", .green),
                title: finished.lastPathComponent, subtitle: "Downloaded", isTransient: true,
                actions: [
                    IslandAction(id: "show", title: "Show", symbol: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([finished])
                    },
                    IslandAction(id: "shelf", title: "Shelf", symbol: "tray.and.arrow.down") {
                        ShelfStore.shared.add([finished])
                    },
                ]), seconds: 5)
        }
    }

    private static func finalName(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        let base = url.deletingPathExtension().lastPathComponent
        // Chrome names in-progress files "Unconfirmed 1234.crdownload" until it knows the name.
        return ext == "crdownload" && base.hasPrefix("Unconfirmed") ? url.lastPathComponent : base
    }

    private static func safariProgress(_ url: URL) -> Double? {
        guard url.pathExtension.lowercased() == "download",
              let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist")),
              let done = info["DownloadEntryProgressBytesSoFar"] as? Double,
              let total = info["DownloadEntryProgressTotalToLoad"] as? Double, total > 0 else { return nil }
        return done / total
    }
}
