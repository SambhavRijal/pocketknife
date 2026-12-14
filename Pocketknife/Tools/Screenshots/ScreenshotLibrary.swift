import AppKit
import Observation
import UniformTypeIdentifiers
import PocketknifeKit

/// One screenshot or screen recording found in the screenshot folder.
struct ScreenshotItem: Identifiable, Hashable, Sendable {
    let url: URL
    /// When it was taken (creation date, falling back to modification date).
    let date: Date
    let isMovie: Bool

    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// Screenshots: finds where macOS saves screenshots, lists the newest ones and watches the
/// folder so new captures show up while the tab is open.
@Observable
@MainActor
final class ScreenshotLibrary {
    static let shared = ScreenshotLibrary()

    /// How many captures the tab shows.
    nonisolated static let limit = 30

    enum Status: Equatable {
        case idle
        case loading
        case ready
        /// Privacy settings (Desktop / Documents / Files and Folders) block the folder.
        case denied
        /// The folder doesn't exist or isn't readable for another reason.
        case failed(String)
    }

    private(set) var folder: URL = ScreenshotLibrary.screenshotFolder()
    private(set) var items: [ScreenshotItem] = []
    private(set) var status: Status = .idle

    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var rescanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private var watchers = 0

    private init() {}

    // MARK: Watching

    /// Call when the tab appears: re-reads the screenshot location, scans and starts watching.
    /// Balanced by `stopWatching()`.
    func startWatching() {
        watchers += 1
        let current = Self.screenshotFolder()
        if current != folder || watcher == nil {
            folder = current
            installWatcher()
        }
        refresh()
    }

    /// Call when the tab disappears. The folder stops being watched once nobody shows it.
    func stopWatching() {
        watchers = max(watchers - 1, 0)
        guard watchers == 0 else { return }
        watcher?.cancel()
        watcher = nil
        rescanTask?.cancel()
        rescanTask = nil
    }

    private func installWatcher() {
        watcher?.cancel()
        watcher = nil

        let descriptor = Darwin.open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return } // Not readable yet; `refresh()` reports why.

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.scheduleRescan() }
        }
        source.setCancelHandler {
            Darwin.close(descriptor)
        }
        source.resume()
        watcher = source
    }

    /// screencapture writes a hidden temp file and renames it, often in several steps, so
    /// wait for the folder to settle before scanning.
    private func scheduleRescan(after delay: Duration = .milliseconds(450)) {
        rescanTask?.cancel()
        rescanTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    // MARK: Scanning

    /// Rescans the folder in the background and publishes the newest captures.
    func refresh() {
        if items.isEmpty { status = .loading }
        scanGeneration += 1
        let generation = scanGeneration
        let folder = folder
        let prefixes = Self.namePrefixes()

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.scan(folder: folder, prefixes: prefixes)
            }.value
            guard let self, generation == self.scanGeneration else { return }
            switch result {
            case .success(let found):
                self.items = found
                self.status = .ready
                if self.watcher == nil, self.watchers > 0 { self.installWatcher() }
            case .failure(let error):
                self.items = []
                self.status = Self.isPermissionError(error) ? .denied : .failed(error.localizedDescription)
            }
        }
    }

    private nonisolated static func scan(folder: URL, prefixes: [String]) -> Result<[ScreenshotItem], Error> {
        let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey, .contentModificationDateKey, .contentTypeKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants]
            )
        } catch {
            return .failure(error)
        }

        var found: [ScreenshotItem] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }

            let type = values.contentType ?? UTType(filenameExtension: url.pathExtension)
            let isMovie = type?.conforms(to: .movie) ?? false
            let isImage = type?.conforms(to: .image) ?? false
            guard isMovie || isImage else { continue }

            let name = url.lastPathComponent
            let named = prefixes.contains { name.hasPrefix($0) }
            guard named || isMarkedAsScreenCapture(url) else { continue }

            let date = values.creationDate ?? values.contentModificationDate ?? .distantPast
            found.append(ScreenshotItem(url: url, date: date, isMovie: isMovie))
        }

        found.sort { $0.date > $1.date }
        return .success(Array(found.prefix(limit)))
    }

    /// macOS tags captures with the `kMDItemIsScreenCapture` extended attribute, which
    /// catches renamed files and languages whose prefix we don't know.
    private nonisolated static func isMarkedAsScreenCapture(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return getxattr(path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, XATTR_NOFOLLOW) >= 0
        }
    }

    private nonisolated static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoPermissionError { return true }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain,
           underlying.code == Int(EPERM) || underlying.code == Int(EACCES) {
            return true
        }
        return false
    }

    // MARK: Screenshot settings

    /// The folder from `defaults read com.apple.screencapture location`, or ~/Desktop.
    nonisolated static func screenshotFolder() -> URL {
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        guard let stored = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"),
              !stored.trimmingCharacters(in: .whitespaces).isEmpty else { return desktop }

        let path = (stored as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return desktop
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The user's custom name (`defaults write com.apple.screencapture name …`), if any.
    private nonisolated static func customName() -> String? {
        guard let name = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "name"),
              !name.isEmpty else { return nil }
        return name
    }

    /// File-name prefixes macOS uses for captures, in common languages.
    private nonisolated static func namePrefixes() -> [String] {
        var prefixes = [
            "Screenshot", "Screen Shot", "Screen Recording",          // English
            "Bildschirmfoto", "Bildschirmaufnahme",                    // German
            "Capture d’écran", "Capture d'écran", "Enregistrement de l’écran", // French
            "Captura de pantalla", "Grabación de pantalla",           // Spanish
            "Istantanea schermo", "Registrazione schermo",            // Italian
            "Captura de Tela", "Gravação de Tela",                    // Portuguese
            "Schermafbeelding", "Schermopname",                       // Dutch
            "スクリーンショット", "画面収録",                              // Japanese
            "截屏", "屏幕录制", "螢幕快照", "螢幕錄影",                     // Chinese
            "스크린샷", "화면 기록",                                       // Korean
            "Снимок экрана", "Запись экрана",                         // Russian
        ]
        if let custom = customName() { prefixes.insert(custom, at: 0) }
        return prefixes
    }

    // MARK: Actions

    /// Hides the popover and runs the interactive capture (drag for an area, Space for a
    /// window, Esc to cancel). The file lands in the screenshot folder.
    func takeScreenshot() {
        MenuBarPopover.dismiss()

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let prefix = Self.customName() ?? "Screenshot"
        let destination = folder.appendingPathComponent("\(prefix) \(formatter.string(from: Date())).png")

        Task { @MainActor in
            // Let the popover finish closing so it isn't in the capture.
            try? await Task.sleep(for: .milliseconds(250))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-i", destination.path]
            process.terminationHandler = { _ in
                Task { @MainActor in ScreenshotLibrary.shared.refresh() }
            }
            do {
                try process.run()
            } catch {
                Toast.shared.show("Couldn't take a screenshot", message: error.localizedDescription,
                                  symbol: "exclamationmark.triangle.fill", duration: 4)
            }
        }
    }

    func openFolder() {
        MenuBarPopover.dismiss()
        NSWorkspace.shared.open(folder)
    }

    /// System Settings ▸ Privacy & Security ▸ Files and Folders.
    func openPrivacySettings() {
        MenuBarPopover.dismiss()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }

    func open(_ item: ScreenshotItem) {
        MenuBarPopover.dismiss()
        NSWorkspace.shared.open(item.url)
    }

    func reveal(_ item: ScreenshotItem) {
        MenuBarPopover.dismiss()
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func quickLook(_ item: ScreenshotItem) {
        MenuBarPopover.dismiss()
        let urls = items.map(\.url)
        ScreenshotQuickLook.shared.show(urls, selecting: item.url)
    }

    /// Images go on the clipboard as image data (pastes into chats and documents);
    /// recordings go on as the file.
    func copy(_ item: ScreenshotItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        if item.isMovie {
            pasteboard.writeObjects([item.url as NSURL])
            Toast.shared.show("Copied recording", message: item.name, symbol: "doc.on.doc")
            return
        }

        guard let data = try? Data(contentsOf: item.url) else {
            Toast.shared.show("Couldn't read the screenshot", symbol: "exclamationmark.triangle.fill")
            return
        }
        let pasteItem = NSPasteboardItem()
        if item.url.pathExtension.lowercased() == "png" {
            pasteItem.setData(data, forType: .png)
        }
        if let tiff = NSImage(data: data)?.tiffRepresentation {
            pasteItem.setData(tiff, forType: .tiff)
        }
        pasteboard.writeObjects([pasteItem])
        Toast.shared.show("Copied screenshot", message: item.name, symbol: "doc.on.doc")
    }

    /// Floats the screenshot above every window, like Pin to Screen.
    func pin(_ item: ScreenshotItem) {
        guard !item.isMovie else { return }
        MenuBarPopover.dismiss()
        if !ScreenshotPins.shared.pin(contentsOf: item.url) {
            Toast.shared.show("Couldn't pin the screenshot", symbol: "exclamationmark.triangle.fill")
        }
    }

    func moveToTrash(_ item: ScreenshotItem) {
        do {
            try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
            items.removeAll { $0.id == item.id }
            ScreenshotThumbnails.shared.forget(item.url)
            Toast.shared.show("Moved to Trash", message: item.name, symbol: "trash")
        } catch {
            Toast.shared.show("Couldn't move to Trash", message: error.localizedDescription,
                              symbol: "exclamationmark.triangle.fill", duration: 4)
        }
    }
}
