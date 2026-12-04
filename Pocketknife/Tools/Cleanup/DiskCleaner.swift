import AppKit
import Observation
import SwiftUI

// The Cleaner's logic: measure a fixed set of cache/log/build folders, let the user pick,
// and move the picked items to the Trash. The Trash itself is only measured and, after a
// separate confirmation, emptied through Finder.

enum CleanerCategoryID: String, CaseIterable, Identifiable, Sendable {
    case userCaches, userLogs, derivedData, xcodeArchives, deviceSupport, homebrew, npm, yarn, pip, oldDownloads

    var id: String { rawValue }

    var title: String {
        switch self {
        case .userCaches: "App Caches"
        case .userLogs: "Logs"
        case .derivedData: "Xcode DerivedData"
        case .xcodeArchives: "Xcode Archives"
        case .deviceSupport: "Device Support"
        case .homebrew: "Homebrew Cache"
        case .npm: "npm Cache"
        case .yarn: "Yarn Cache"
        case .pip: "pip Cache"
        case .oldDownloads: "Old Downloads"
        }
    }

    var symbol: String {
        switch self {
        case .userCaches: "archivebox.fill"
        case .userLogs: "doc.text.fill"
        case .derivedData: "hammer.fill"
        case .xcodeArchives: "shippingbox.fill"
        case .deviceSupport: "iphone"
        case .homebrew: "mug.fill"
        case .npm, .yarn: "cube.box.fill"
        case .pip: "chevron.left.forwardslash.chevron.right"
        case .oldDownloads: "arrow.down.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .userCaches: .orange
        case .userLogs: .green
        case .derivedData: .blue
        case .xcodeArchives: .indigo
        case .deviceSupport: .gray
        case .homebrew: .yellow
        case .npm: .red
        case .yarn: .cyan
        case .pip: .teal
        case .oldDownloads: .purple
        }
    }

    /// Short explanation shown under the title.
    var note: String {
        switch self {
        case .userCaches: "Apps rebuild these as needed"
        case .userLogs: "Diagnostic logs from apps"
        case .derivedData: "Build products; Xcode rebuilds them"
        case .xcodeArchives: "Keep if you need old dSYMs"
        case .deviceSupport: "Symbols for devices you've plugged in"
        case .homebrew: "Downloaded bottles"
        case .npm: "~/.npm/_cacache"
        case .yarn: "Downloaded packages"
        case .pip: "Downloaded wheels"
        case .oldDownloads: "Added more than 30 days ago · review first"
        }
    }

    /// Ticked after a scan. Archives and Downloads hold things people may want to keep.
    var selectedByDefault: Bool {
        switch self {
        case .xcodeArchives, .oldDownloads: false
        default: true
        }
    }

    /// The folders whose children make up this category.
    var roots: [URL] {
        let home = CleanupFS.home
        let lib = CleanupFS.library
        let xcode = lib.appendingPathComponent("Developer/Xcode", isDirectory: true)
        switch self {
        case .userCaches: return [lib.appendingPathComponent("Caches", isDirectory: true)]
        case .userLogs: return [lib.appendingPathComponent("Logs", isDirectory: true)]
        case .derivedData: return [xcode.appendingPathComponent("DerivedData", isDirectory: true)]
        case .xcodeArchives: return [xcode.appendingPathComponent("Archives", isDirectory: true)]
        case .deviceSupport:
            return ["iOS", "watchOS", "tvOS", "visionOS"].map {
                xcode.appendingPathComponent("\($0) DeviceSupport", isDirectory: true)
            }
        case .homebrew: return [lib.appendingPathComponent("Caches/Homebrew", isDirectory: true)]
        case .npm: return [home.appendingPathComponent(".npm/_cacache", isDirectory: true)]
        case .yarn:
            return [lib.appendingPathComponent("Caches/Yarn", isDirectory: true),
                    home.appendingPathComponent(".yarn/berry/cache", isDirectory: true)]
        case .pip: return [lib.appendingPathComponent("Caches/pip", isDirectory: true)]
        case .oldDownloads: return [home.appendingPathComponent("Downloads", isDirectory: true)]
        }
    }

    /// Hidden when there's nothing there (no Xcode, no Homebrew…).
    var hidesWhenEmpty: Bool {
        switch self {
        case .userCaches, .userLogs, .oldDownloads: false
        default: true
        }
    }
}

struct CleanerItem: Identifiable, Sendable {
    let url: URL
    let size: Int64
    var isSelected: Bool
    /// Why it can't be cleaned right now (e.g. its app is running). Never selected.
    var lockedReason: String?

    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

struct CleanerCategory: Identifiable, Sendable {
    let kind: CleanerCategoryID
    var items: [CleanerItem]
    /// macOS refused to list the folder (e.g. Downloads without consent).
    var isUnreadable = false

    var id: String { kind.rawValue }
    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }
    var selectedBytes: Int64 { items.filter(\.isSelected).reduce(0) { $0 + $1.size } }
    var selectableItems: [CleanerItem] { items.filter { $0.lockedReason == nil } }
    var isFullySelected: Bool { !selectableItems.isEmpty && selectableItems.allSatisfy(\.isSelected) }
    var isPartlySelected: Bool { items.contains(where: \.isSelected) && !isFullySelected }
}

struct CleanerReport: Sendable {
    let movedCount: Int
    let movedBytes: Int64
    let failures: [CleanupFailure]
    let date: Date
}

@Observable
@MainActor
final class DiskCleaner {
    static let shared = DiskCleaner()

    private(set) var categories: [CleanerCategory] = []
    private(set) var isScanning = false
    private(set) var scanProgress: Double = 0
    private(set) var scanningTitle: String?
    private(set) var lastScan: Date?

    private(set) var trashBytes: Int64?
    private(set) var trashCount = 0
    private(set) var trashReadable = true
    private(set) var isEmptyingTrash = false

    private(set) var isCleaning = false
    private(set) var cleanProgress: Double = 0
    var lastReport: CleanerReport?

    @ObservationIgnored private var scanTask: Task<Void, Never>?

    private init() {}

    var selectedBytes: Int64 { categories.reduce(0) { $0 + $1.selectedBytes } }
    var totalBytes: Int64 { categories.reduce(0) { $0 + $1.totalBytes } }
    var selectedCount: Int { categories.reduce(0) { $0 + $1.items.filter(\.isSelected).count } }

    // MARK: Scanning

    func scanIfNeeded() {
        if lastScan == nil && !isScanning { scan() }
    }

    func scan() {
        guard !isCleaning else { return }
        scanTask?.cancel()
        isScanning = true
        scanProgress = 0
        lastReport = nil

        let running = Self.runningBundleIDs()
        let kinds = CleanerCategoryID.allCases
        scanTask = Task {
            var results: [CleanerCategory] = []
            for (index, kind) in kinds.enumerated() {
                if Task.isCancelled { return }
                scanningTitle = kind.title
                let category = await Task.detached(priority: .userInitiated) {
                    CleanerScanner.scan(kind, runningBundleIDs: running)
                }.value
                // A newer scan replaced this one while we waited: don't overwrite its results.
                if Task.isCancelled { return }
                if !(kind.hidesWhenEmpty && category.items.isEmpty && !category.isUnreadable) {
                    results.append(category)
                }
                categories = results  // show categories as they arrive
                scanProgress = Double(index + 1) / Double(kinds.count + 1)
            }
            scanningTitle = "Trash"
            let trash = await Task.detached(priority: .userInitiated) { CleanerScanner.measureTrash() }.value
            if Task.isCancelled { return }
            applyTrash(trash)
            scanProgress = 1
            scanningTitle = nil
            isScanning = false
            lastScan = .now
        }
    }

    private func applyTrash(_ trash: CleanerScanner.TrashInfo) {
        trashReadable = trash.readable
        trashBytes = trash.readable ? trash.bytes : nil
        trashCount = trash.count
    }

    private static func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
    }

    // MARK: Selection

    func toggleCategory(_ kind: CleanerCategoryID) {
        guard let index = categories.firstIndex(where: { $0.kind == kind }) else { return }
        let select = !categories[index].isFullySelected
        for item in categories[index].items.indices where categories[index].items[item].lockedReason == nil {
            categories[index].items[item].isSelected = select
        }
    }

    func toggleItem(_ itemID: String, in kind: CleanerCategoryID) {
        guard let index = categories.firstIndex(where: { $0.kind == kind }),
              let item = categories[index].items.firstIndex(where: { $0.id == itemID }),
              categories[index].items[item].lockedReason == nil else { return }
        categories[index].items[item].isSelected.toggle()
    }

    // MARK: Cleaning

    func cleanSelected() {
        guard !isCleaning, !isScanning else { return }
        let chosen = categories.flatMap { category in category.items.filter(\.isSelected).map { (category.kind, $0) } }
        guard !chosen.isEmpty else { return }

        let bytes = chosen.reduce(Int64(0)) { $0 + $1.1.size }
        let names = categories.filter { $0.selectedBytes > 0 }.map(\.kind.title).joined(separator: ", ")
        let choice = Alerts.show(
            "Move \(CleanupFS.format(bytes)) to the Trash?",
            message: "\(chosen.count) item\(chosen.count == 1 ? "" : "s") from \(names). Apps recreate caches as they need them. Everything stays in the Trash until you empty it.",
            buttons: ["Move to Trash", "Cancel"],
            style: .warning,
            symbol: "sparkles"
        )
        guard choice == 0 else { return }

        Task { await performClean(chosen.map(\.1)) }
    }

    private func performClean(_ chosen: [CleanerItem]) async {
        isCleaning = true
        cleanProgress = 0
        // Re-check running apps now: something may have launched since the scan.
        let running = Self.runningBundleIDs()
        let cachesPath = CleanupFS.library.appendingPathComponent("Caches").path

        var movedBytes: Int64 = 0
        var movedCount = 0
        var failures: [CleanupFailure] = []
        var moved: Set<String> = []

        for (index, item) in chosen.enumerated() {
            let url = item.url
            if url.deletingLastPathComponent().path == cachesPath,
               CleanerScanner.runningOwner(of: url.lastPathComponent, running: running) {
                failures.append(CleanupFailure(url: url, message: "Skipped: its app is running."))
            } else {
                let result = await Task.detached(priority: .userInitiated) { CleanupFS.moveToTrash(url) }.value
                if let error = result.error {
                    failures.append(CleanupFailure(url: url, message: error))
                } else {
                    movedBytes += item.size
                    movedCount += 1
                    moved.insert(url.path)
                }
            }
            cleanProgress = Double(index + 1) / Double(chosen.count)
        }

        for index in categories.indices {
            categories[index].items.removeAll { moved.contains($0.id) }
        }
        categories.removeAll { $0.kind.hidesWhenEmpty && $0.items.isEmpty && !$0.isUnreadable }

        isCleaning = false
        lastReport = CleanerReport(movedCount: movedCount, movedBytes: movedBytes, failures: failures, date: .now)
        if movedCount > 0 { CleanupReminder.shared.recordClean() }

        // The Trash just grew; measure it again.
        let trash = await Task.detached(priority: .utility) { CleanerScanner.measureTrash() }.value
        applyTrash(trash)

        if movedCount > 0 {
            Toast.shared.show("Moved \(CleanupFS.format(movedBytes)) to the Trash",
                              message: "Empty the Trash to free the space.", symbol: "sparkles")
        }
    }

    // MARK: Trash

    func emptyTrash() {
        guard !isEmptyingTrash else { return }
        let sizeText = trashBytes.map { "\(trashCount) item\(trashCount == 1 ? "" : "s"), \(CleanupFS.format($0))" }
            ?? "Everything in the Trash"
        let choice = Alerts.show(
            "Empty the Trash?",
            message: "\(sizeText) will be erased permanently. This can't be undone.",
            buttons: ["Empty Trash", "Cancel"],
            style: .critical,
            symbol: "trash"
        )
        guard choice == 0 else { return }

        isEmptyingTrash = true
        let before = trashBytes
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { SystemSettings.emptyTrash() }.value
            let trash = await Task.detached(priority: .utility) { CleanerScanner.measureTrash() }.value
            applyTrash(trash)
            isEmptyingTrash = false

            switch outcome {
            case .done:
                let freed = before.map { CleanupFS.format(max(0, $0 - (trash.readable ? trash.bytes : 0))) }
                Toast.shared.show("Trash emptied", message: freed.map { "\($0) freed" }, symbol: "trash.fill")
            case .needsAutomation:
                Alerts.show(
                    "Pocketknife can't ask Finder",
                    message: "Allow Pocketknife to control Finder in System Settings ▸ Privacy & Security ▸ Automation, or empty the Trash from the Dock.",
                    style: .warning
                )
            case .failed(let message):
                Alerts.show("Couldn't empty the Trash", message: message, style: .warning)
            }
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

// MARK: - Scanning (background)

enum CleanerScanner {
    struct TrashInfo: Sendable {
        var readable: Bool
        var bytes: Int64
        var count: Int
    }

    static func scan(_ kind: CleanerCategoryID, runningBundleIDs running: Set<String>) -> CleanerCategory {
        let ownID = Bundle.main.bundleIdentifier?.lowercased()
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        // Categories that live inside ~/Library/Caches are listed on their own.
        let separateCaches: Set<String> = ["homebrew", "yarn", "pip"]

        var items: [CleanerItem] = []
        var unreadable = false

        for root in kind.roots {
            if Task.isCancelled { break }
            guard CleanupFS.exists(root) else { continue }
            guard let children = CleanupFS.readableChildren(of: root) else {
                unreadable = true
                continue
            }
            for child in children {
                let name = child.lastPathComponent
                let lower = name.lowercased()
                // Never Apple's own caches/logs, never our own.
                if lower.hasPrefix("com.apple.") { continue }
                if let ownID, lower == ownID || lower.hasPrefix(ownID + ".") { continue }

                var locked: String?
                switch kind {
                case .userCaches:
                    if separateCaches.contains(lower) { continue }
                    if runningOwner(of: name, running: running) { locked = "App is running" }
                case .oldDownloads:
                    let values = try? child.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey])
                    guard let date = values?.addedToDirectoryDate ?? values?.contentModificationDate,
                          date < cutoff else { continue }
                default:
                    break
                }

                guard CleanupFS.isAllowedTarget(child) else { continue }
                let size = CleanupFS.allocatedSize(of: child)
                if size == 0 && kind != .oldDownloads { continue }
                items.append(CleanerItem(url: child, size: size,
                                         isSelected: locked == nil && kind.selectedByDefault,
                                         lockedReason: locked))
            }
        }

        items.sort { $0.size > $1.size }
        return CleanerCategory(kind: kind, items: items, isUnreadable: unreadable)
    }

    /// Whether a cache folder named like a bundle ID belongs to an app that's running.
    static func runningOwner(of folderName: String, running: Set<String>) -> Bool {
        let lower = folderName.lowercased()
        if running.contains(lower) { return true }
        return running.contains { lower.hasPrefix($0 + ".") }
    }

    /// Size of ~/.Trash. Without Full Disk Access macOS may refuse to list it.
    static func measureTrash() -> TrashInfo {
        let trash = CleanupFS.home.appendingPathComponent(".Trash", isDirectory: true)
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: trash, includingPropertiesForKeys: nil, options: []
        ) else {
            return TrashInfo(readable: false, bytes: 0, count: 0)
        }
        let visible = children.filter { $0.lastPathComponent != ".DS_Store" && $0.lastPathComponent != ".localized" }
        let bytes = visible.reduce(Int64(0)) { $0 + CleanupFS.allocatedSize(of: $1) }
        return TrashInfo(readable: true, bytes: bytes, count: visible.count)
    }
}

// MARK: - Weekly reminder

/// "Remind me to clean weekly": a date in UserDefaults and a check at launch (plus a light
/// in-app timer while Pocketknife stays open). No background daemons or notifications.
@Observable
@MainActor
final class CleanupReminder {
    static let shared = CleanupReminder()

    private enum Keys {
        static let enabled = "cleaner.weeklyReminder"
        static let lastCleaned = "cleaner.lastCleaned"
        static let lastReminded = "cleaner.lastReminded"
    }

    private static let interval: TimeInterval = 7 * 24 * 3600

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            // Start counting from now rather than nagging straight away.
            if isEnabled && lastCleaned == nil { recordClean() }
        }
    }

    private(set) var lastCleaned: Date?
    @ObservationIgnored private var timerTask: Task<Void, Never>?

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: Keys.enabled)
        lastCleaned = defaults.object(forKey: Keys.lastCleaned) as? Date
    }

    var nextDue: Date? {
        guard isEnabled, let lastCleaned else { return nil }
        return lastCleaned.addingTimeInterval(Self.interval)
    }

    var isDue: Bool {
        guard let nextDue else { return false }
        return nextDue <= .now
    }

    func recordClean() {
        lastCleaned = .now
        UserDefaults.standard.set(lastCleaned, forKey: Keys.lastCleaned)
    }

    /// Call once from `applicationDidFinishLaunching`. Toasts when a clean is due
    /// (at most once a day), then re-checks every few hours while the app runs.
    func checkOnLaunch() {
        remindIfDue()
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6 * 3600))
                guard !Task.isCancelled else { return }
                self?.remindIfDue()
            }
        }
    }

    private func remindIfDue() {
        guard isDue else { return }
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: Keys.lastReminded) as? Date,
           Date.now.timeIntervalSince(last) < 24 * 3600 { return }
        defaults.set(Date.now, forKey: Keys.lastReminded)
        Toast.shared.show(
            "Time for a cleanup",
            message: "It's been a week. Open Pocketknife ▸ Utilities ▸ Cleaner to clear caches and logs.",
            symbol: "sparkles",
            duration: 5
        )
    }
}
