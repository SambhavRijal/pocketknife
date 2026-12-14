import AppKit
import CoreServices
import Observation
import Security
import SwiftUI
import PocketknifeKit

// The Uninstaller's logic: list the apps, find what an app left in ~/Library, and move the
// checked items to the Trash after the user confirms. Apple's apps are never listed, and
// every path is re-checked against `CleanupFS.isAllowedTarget` right before it's moved.

/// An app in /Applications or ~/Applications.
struct UninstallApp: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let bundleID: String
    let executable: String?
    let version: String?
    var size: Int64?
    var lastUsed: Date?
    /// The bundle isn't writable by this user (installed by another account or root),
    /// so moving it to the Trash will probably fail without an administrator.
    var isAdminOwned: Bool

    var id: String { url.path }
}

/// What kind of leftover an item is; also the order of the checklist groups.
enum LeftoverKind: Int, CaseIterable, Identifiable, Sendable {
    case app, appSupport, caches, preferences, savedState, containers, groupContainers, webData, logs, launchAgents

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .app: "Application"
        case .appSupport: "Application Support"
        case .caches: "Caches"
        case .preferences: "Preferences"
        case .savedState: "Saved State"
        case .containers: "Containers"
        case .groupContainers: "Group Containers"
        case .webData: "Web Data & Cookies"
        case .logs: "Logs"
        case .launchAgents: "Launch Agents"
        }
    }

    var symbol: String {
        switch self {
        case .app: "app.fill"
        case .appSupport: "folder.fill"
        case .caches: "archivebox.fill"
        case .preferences: "slider.horizontal.3"
        case .savedState: "rectangle.stack.fill"
        case .containers: "shippingbox.fill"
        case .groupContainers: "square.stack.3d.up.fill"
        case .webData: "globe"
        case .logs: "doc.text.fill"
        case .launchAgents: "gearshape.2.fill"
        }
    }

    var color: Color {
        switch self {
        case .app: .blue
        case .appSupport: .indigo
        case .caches: .orange
        case .preferences: .gray
        case .savedState: .teal
        case .containers: .brown
        case .groupContainers: .purple
        case .webData: .cyan
        case .logs: .green
        case .launchAgents: .pink
        }
    }
}

/// One line of the checklist.
struct UninstallItem: Identifiable, Sendable {
    let url: URL
    let kind: LeftoverKind
    /// Matched the bundle ID exactly (checked by default); otherwise a looser name match.
    let isExactMatch: Bool
    var size: Int64
    var isSelected: Bool

    var id: String { url.path }
}

/// What happened on the last "Move to Trash".
struct UninstallReport: Sendable {
    let appName: String
    let movedCount: Int
    let movedBytes: Int64
    let failures: [CleanupFailure]
    let appRemoved: Bool
}

@Observable
@MainActor
final class AppUninstaller {
    static let shared = AppUninstaller()

    enum SortOrder: String, CaseIterable, Identifiable {
        case size, name, lastUsed
        var id: String { rawValue }
        var title: String {
            switch self {
            case .size: "Size"
            case .name: "Name"
            case .lastUsed: "Last Used"
            }
        }
    }

    private(set) var apps: [UninstallApp] = []
    private(set) var isLoadingApps = false
    private(set) var isSizingApps = false
    private(set) var hasLoaded = false
    var searchText = ""
    var sortOrder: SortOrder = .size

    private(set) var selectedApp: UninstallApp?
    private(set) var items: [UninstallItem] = []
    private(set) var isScanningLeftovers = false
    private(set) var isWorking = false
    private(set) var workProgress: Double = 0
    var lastReport: UninstallReport?
    /// A message for a dropped file we couldn't use.
    var dropMessage: String?

    @ObservationIgnored private var iconCache: [String: NSImage] = [:]
    @ObservationIgnored private var sizingTask: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    private init() {}

    // MARK: App list

    var visibleApps: [UninstallApp] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let filtered = query.isEmpty ? apps : apps.filter {
            $0.name.lowercased().contains(query) || $0.bundleID.lowercased().contains(query)
        }
        switch sortOrder {
        case .name:
            return filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size:
            return filtered.sorted { ($0.size ?? -1, $1.name) > ($1.size ?? -1, $0.name) }
        case .lastUsed:
            // Never-opened apps sort last (they're the most likely candidates, but they read oddly on top).
            return filtered.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
        }
    }

    var totalAppsSize: Int64 { apps.reduce(0) { $0 + ($1.size ?? 0) } }

    func loadApps(force: Bool = false) {
        guard !isLoadingApps, force || !hasLoaded else { return }
        isLoadingApps = true
        sizingTask?.cancel()
        let ownID = Bundle.main.bundleIdentifier
        let previousSizes = Dictionary(apps.map { ($0.id, $0.size) }, uniquingKeysWith: { first, _ in first })

        Task {
            var found = await Task.detached(priority: .userInitiated) {
                UninstallScanner.discoverApps(excluding: ownID)
            }.value
            if !force {
                for index in found.indices { found[index].size = previousSizes[found[index].id] ?? nil }
            }
            apps = found
            isLoadingApps = false
            hasLoaded = true
            startSizing()
        }
    }

    /// Fills in app sizes in the background, a few at a time.
    private func startSizing() {
        let pending = apps.filter { $0.size == nil }.map(\.url)
        guard !pending.isEmpty else { return }
        isSizingApps = true
        sizingTask = Task {
            var batch: [String: Int64] = [:]
            for url in pending {
                if Task.isCancelled { break }
                let size = await Task.detached(priority: .utility) { CleanupFS.allocatedSize(of: url) }.value
                batch[url.path] = size
                if batch.count >= 8 {
                    apply(sizes: batch)
                    batch.removeAll()
                }
            }
            apply(sizes: batch)
            isSizingApps = false
        }
    }

    private func apply(sizes: [String: Int64]) {
        guard !sizes.isEmpty else { return }
        for index in apps.indices {
            if let size = sizes[apps[index].id] { apps[index].size = size }
        }
        if let selected = selectedApp, let size = sizes[selected.id] {
            selectedApp?.size = size
        }
    }

    func icon(for app: UninstallApp) -> NSImage {
        if let cached = iconCache[app.id] { return cached }
        let image = NSWorkspace.shared.icon(forFile: app.url.path)
        iconCache[app.id] = image
        return image
    }

    func isRunning(_ app: UninstallApp) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty
    }

    // MARK: Selection

    func select(_ app: UninstallApp) {
        selectedApp = app
        items = []
        lastReport = nil
        scanLeftovers(for: app)
    }

    /// An `.app` dropped onto the panel. Only apps in the Applications folders can be removed.
    @discardableResult
    func selectDropped(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        guard standardized.pathExtension.lowercased() == "app" else {
            dropMessage = "Drop an app (.app) to uninstall it."
            return false
        }
        if let existing = apps.first(where: { $0.url.standardizedFileURL.path == standardized.path }) {
            dropMessage = nil
            select(existing)
            return true
        }
        let inApplications = [URL(fileURLWithPath: "/Applications"), CleanupFS.home.appendingPathComponent("Applications")]
            .contains { standardized.path.hasPrefix($0.path + "/") }
        guard inApplications else {
            dropMessage = "Only apps in /Applications or ~/Applications can be uninstalled here."
            return false
        }
        guard var app = UninstallScanner.makeApp(at: standardized, excluding: Bundle.main.bundleIdentifier) else {
            dropMessage = "That's a built-in macOS app or isn't a valid app bundle."
            return false
        }
        app.lastUsed = UninstallScanner.lastUsedDate(of: standardized)
        dropMessage = nil
        apps.append(app)
        select(app)
        if app.size == nil { startSizing() }
        return true
    }

    func closeSelection() {
        scanTask?.cancel()
        selectedApp = nil
        items = []
        isScanningLeftovers = false
    }

    private func scanLeftovers(for app: UninstallApp) {
        scanTask?.cancel()
        isScanningLeftovers = true
        scanTask = Task {
            let found = await Task.detached(priority: .userInitiated) {
                UninstallScanner.leftovers(for: app)
            }.value
            guard !Task.isCancelled, selectedApp?.id == app.id else { return }
            items = found
            isScanningLeftovers = false
            if let appItem = found.first(where: { $0.kind == .app }), selectedApp?.size == nil {
                selectedApp?.size = appItem.size
            }
        }
    }

    // MARK: Checklist

    func toggle(_ item: UninstallItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].isSelected.toggle()
    }

    func setSelected(_ selected: Bool, kind: LeftoverKind) {
        for index in items.indices where items[index].kind == kind {
            items[index].isSelected = selected
        }
    }

    func items(of kind: LeftoverKind) -> [UninstallItem] {
        items.filter { $0.kind == kind }
    }

    var selectedItems: [UninstallItem] { items.filter(\.isSelected) }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.size } }

    // MARK: Move to Trash

    func moveSelectedToTrash() {
        guard let app = selectedApp, !isWorking else { return }
        let chosen = selectedItems
        guard !chosen.isEmpty else { return }

        // Belt and braces: never touch Apple's apps, whatever got into the list.
        guard !app.bundleID.lowercased().hasPrefix("com.apple.") else { return }

        let includesApp = chosen.contains { $0.kind == .app }
        let leftovers = chosen.count - (includesApp ? 1 : 0)
        var message = "\(chosen.count) item\(chosen.count == 1 ? "" : "s"), \(CleanupFS.format(selectedBytes)) in total"
        if includesApp {
            message += " — the app and \(leftovers) leftover\(leftovers == 1 ? "" : "s")"
        }
        message += ". You can put them back from the Trash until you empty it."
        if app.isAdminOwned && includesApp {
            message += "\n\n\(app.name) belongs to an administrator, so the app itself may need to be removed in Finder."
        }

        let choice = Alerts.show(
            "Move \(app.name) to the Trash?",
            message: message,
            buttons: ["Move to Trash", "Cancel"],
            style: .warning,
            symbol: "trash"
        )
        guard choice == 0 else { return }

        Task { await performTrash(app: app, items: chosen, includesApp: includesApp) }
    }

    private func performTrash(app: UninstallApp, items chosen: [UninstallItem], includesApp: Bool) async {
        // Mark busy before the quit prompt/wait (up to ~6 s) so a second click can't start a
        // parallel run over the same items.
        isWorking = true
        workProgress = 0
        // Quit the app first (asking), so it doesn't recreate what we remove.
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
        if !running.isEmpty {
            let choice = Alerts.show(
                "\(app.name) is open",
                message: "Quit \(app.name) before moving it to the Trash? Unsaved work in it may be lost if it doesn't ask.",
                buttons: ["Quit \(app.name)", "Cancel"],
                style: .warning
            )
            guard choice == 0 else { isWorking = false; return }
            running.forEach { $0.terminate() }
            for _ in 0..<40 where running.contains(where: { !$0.isTerminated }) {
                try? await Task.sleep(for: .milliseconds(150))
            }
            if running.contains(where: { !$0.isTerminated }) {
                Alerts.show(
                    "\(app.name) didn't quit",
                    message: "Quit it yourself (or Force Quit it with ⌥⌘⎋), then try again. Nothing was moved.",
                    style: .warning
                )
                isWorking = false
                return
            }
        }

        var movedBytes: Int64 = 0
        var movedCount = 0
        var failures: [CleanupFailure] = []
        var appRemoved = false

        // Leftovers first, the app last, so a failure on the app still cleans the rest.
        let ordered = chosen.filter { $0.kind != .app } + chosen.filter { $0.kind == .app }
        for (index, item) in ordered.enumerated() {
            let url = item.url
            let result = await Task.detached(priority: .userInitiated) { CleanupFS.moveToTrash(url) }.value
            if let error = result.error {
                failures.append(CleanupFailure(url: url, message: error))
            } else {
                movedBytes += item.size
                movedCount += 1
                if item.kind == .app { appRemoved = true }
            }
            workProgress = Double(index + 1) / Double(ordered.count)
        }

        isWorking = false
        lastReport = UninstallReport(appName: app.name, movedCount: movedCount, movedBytes: movedBytes,
                                     failures: failures, appRemoved: appRemoved)

        if appRemoved {
            apps.removeAll { $0.id == app.id }
            iconCache[app.id] = nil
            selectedApp = nil
            items = []
        } else {
            let movedPaths = Set(ordered.map(\.url.path)).subtracting(failures.map(\.url.path))
            items.removeAll { movedPaths.contains($0.url.path) }
        }

        if movedCount > 0 {
            Toast.shared.show(
                appRemoved ? "\(app.name) moved to the Trash" : "Leftovers moved to the Trash",
                message: "\(CleanupFS.format(movedBytes)) will be freed when you empty the Trash.",
                symbol: "trash.fill"
            )
        } else if !failures.isEmpty {
            Toast.shared.show("Nothing was moved", message: failures.first?.message, symbol: "exclamationmark.triangle.fill")
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

// MARK: - Scanning (background)

/// Pure functions that read the disk; run them off the main thread.
enum UninstallScanner {
    static func discoverApps(excluding ownID: String?) -> [UninstallApp] {
        let roots = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                     CleanupFS.home.appendingPathComponent("Applications", isDirectory: true)]
        var found: [String: UninstallApp] = [:]

        func consider(_ url: URL) {
            guard found[url.path] == nil, var app = makeApp(at: url, excluding: ownID) else { return }
            app.lastUsed = lastUsedDate(of: url)
            found[url.path] = app
        }

        for root in roots {
            for url in CleanupFS.children(of: root) {
                if url.pathExtension.lowercased() == "app" {
                    consider(url)
                } else if CleanupFS.isDirectory(url) {
                    // One level of vendor folders, e.g. /Applications/Adobe Photoshop/….app
                    for inner in CleanupFS.children(of: url) where inner.pathExtension.lowercased() == "app" {
                        consider(inner)
                    }
                }
            }
        }
        return Array(found.values)
    }

    /// Nil for Apple's apps, Pocketknife itself, and anything without a bundle ID.
    static func makeApp(at url: URL, excluding ownID: String?) -> UninstallApp? {
        // Skip symlinks/aliases: the real app lives somewhere else.
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return nil }
        guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier, !bundleID.isEmpty else { return nil }
        if bundleID.lowercased().hasPrefix("com.apple.") || bundleID == ownID { return nil }

        let fm = FileManager.default
        var name = fm.displayName(atPath: url.path)
        if name.lowercased().hasSuffix(".app") { name = String(name.dropLast(4)) }
        let info = bundle.infoDictionary ?? [:]
        let adminOwned = !fm.isWritableFile(atPath: url.path)
            || !fm.isWritableFile(atPath: url.deletingLastPathComponent().path)

        return UninstallApp(
            url: url,
            name: name,
            bundleID: bundleID,
            executable: info["CFBundleExecutable"] as? String,
            version: info["CFBundleShortVersionString"] as? String,
            size: nil,
            lastUsed: nil,
            isAdminOwned: adminOwned
        )
    }

    /// Spotlight's "Last opened" date, when Spotlight has one.
    static func lastUsedDate(of url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// The developer team ID from the code signature, used to find Group Containers.
    static func teamIdentifier(of url: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any] else { return nil }
        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// The app itself plus everything in ~/Library that looks like it belongs to it.
    static func leftovers(for app: UninstallApp) -> [UninstallItem] {
        let lib = CleanupFS.library
        let team = teamIdentifier(of: app.url)
        var results: [UninstallItem] = [
            UninstallItem(url: app.url, kind: .app, isExactMatch: true,
                          size: app.size ?? CleanupFS.allocatedSize(of: app.url), isSelected: true),
        ]
        var seen: Set<String> = [app.url.path]

        let spots: [(LeftoverKind, String)] = [
            (.appSupport, "Application Support"),
            (.caches, "Caches"),
            (.preferences, "Preferences"),
            (.preferences, "Preferences/ByHost"),
            (.savedState, "Saved Application State"),
            (.containers, "Containers"),
            (.groupContainers, "Group Containers"),
            (.webData, "HTTPStorages"),
            (.webData, "WebKit"),
            (.webData, "Cookies"),
            (.logs, "Logs"),
        ]

        for (kind, folder) in spots {
            if Task.isCancelled { return [] }
            let directory = lib.appendingPathComponent(folder, isDirectory: true)
            for child in CleanupFS.children(of: directory, includeHidden: false) {
                guard !seen.contains(child.path) else { continue }
                // ByHost is its own spot; don't list it as a Preferences leftover.
                if folder == "Preferences" && child.lastPathComponent == "ByHost" { continue }
                guard let exact = match(child.lastPathComponent, app: app, team: team, kind: kind) else { continue }
                seen.insert(child.path)
                results.append(UninstallItem(url: child, kind: kind, isExactMatch: exact,
                                             size: CleanupFS.allocatedSize(of: child), isSelected: exact))
            }
        }

        // Launch agents: match on the file name, or on a Label/Program that mentions the app.
        let agents = lib.appendingPathComponent("LaunchAgents", isDirectory: true)
        for plist in CleanupFS.children(of: agents) where plist.pathExtension.lowercased() == "plist" {
            guard !seen.contains(plist.path),
                  let exact = launchAgentMatch(plist, app: app, team: team) else { continue }
            seen.insert(plist.path)
            results.append(UninstallItem(url: plist, kind: .launchAgents, isExactMatch: exact,
                                         size: CleanupFS.allocatedSize(of: plist), isSelected: exact))
        }

        return results.filter { $0.kind == .app || CleanupFS.isAllowedTarget($0.url) }
    }

    /// True for an exact bundle-ID match, false for a looser (name) match, nil for no match.
    static func match(_ fileName: String, app: UninstallApp, team: String?, kind: LeftoverKind) -> Bool? {
        let lower = fileName.lowercased()
        if lower.hasPrefix("com.apple.") { return nil }

        var base = lower
        for suffix in [".plist", ".savedstate", ".binarycookies", ".lockfile"] where base.hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
        }
        let id = app.bundleID.lowercased()

        if base == id { return true }

        if base.hasPrefix(id + ".") {
            let rest = base.dropFirst(id.count + 1)
            // ByHost files: "<bundle id>.<host UUID>.plist"
            let hostLike = rest.count >= 8 && rest.allSatisfy { $0.isHexDigit || $0 == "-" }
            return hostLike ? true : false
        }

        if kind == .groupContainers {
            if let team {
                let teamLower = team.lowercased()
                let teamID = teamLower + "." + id
                if base == teamID || base.hasPrefix(teamID + ".") { return true }
                if base.hasPrefix(teamLower + ".") { return false }
            }
            if base == "group." + id || base.hasPrefix("group." + id + ".") { return true }
        }

        let names = [app.name, app.executable].compactMap { $0?.lowercased() }.filter { $0.count >= 3 }
        if names.contains(base) { return false }
        return nil
    }

    private static func launchAgentMatch(_ plist: URL, app: UninstallApp, team: String?) -> Bool? {
        if let byName = match(plist.lastPathComponent, app: app, team: team, kind: .launchAgents) {
            return byName
        }
        guard let data = try? Data(contentsOf: plist),
              let dictionary = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return nil }

        let id = app.bundleID.lowercased()
        let label = (dictionary["Label"] as? String)?.lowercased() ?? ""
        if label.hasPrefix("com.apple.") { return nil }
        if label == id || label.hasPrefix(id + ".") { return true }

        var programs: [String] = []
        if let program = dictionary["Program"] as? String { programs.append(program) }
        if let arguments = dictionary["ProgramArguments"] as? [String] { programs.append(contentsOf: arguments) }
        let text = programs.joined(separator: " ").lowercased()
        if text.contains(app.url.path.lowercased() + "/") { return true }
        if label.contains(id) || text.contains(id) { return false }
        return nil
    }
}
