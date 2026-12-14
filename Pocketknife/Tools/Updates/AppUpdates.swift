import AppKit
import Foundation
import Observation
import PocketknifeKit

/// An app with a newer version available.
struct AppUpdate: Identifiable, Hashable, Sendable {
    enum Source: String, Sendable, CaseIterable {
        case homebrew, appStore, developer

        var title: String {
            switch self {
            case .homebrew: return "Homebrew"
            case .appStore: return "App Store"
            case .developer: return "Developer"
            }
        }
    }

    var source: Source
    /// Cask token, App Store ID or bundle identifier.
    var identifier: String
    var name: String
    var currentVersion: String
    var newVersion: String
    var appURL: URL?

    var id: String { "\(source.rawValue):\(identifier)" }
    /// Homebrew and App Store updates can be installed from here; developer (Sparkle) ones open the app.
    var isManaged: Bool { source != .developer }
}

/// Finds app updates from Homebrew casks, the Mac App Store (via `mas`) and Sparkle appcasts.
/// Results are kept in memory until the next check.
@Observable @MainActor
final class AppUpdates {
    static let shared = AppUpdates()

    private(set) var updates: [AppUpdate] = []
    private(set) var isChecking = false
    private(set) var lastChecked: Date?
    private(set) var hasBrew = BrewShell.brewURL != nil
    private(set) var hasMas = BrewShell.masURL != nil
    /// Per-source problems from the last check ("Homebrew: …").
    private(set) var notes: [String] = []
    private(set) var updatingIDs: Set<String> = []

    /// Check once a day when Pocketknife launches (see `checkOnLaunchIfDue()`).
    var checkOnLaunch: Bool {
        didSet { UserDefaults.standard.set(checkOnLaunch, forKey: AppUpdatesKeys.checkOnLaunch) }
    }

    var managedUpdates: [AppUpdate] { updates.filter(\.isManaged) }

    private init() {
        checkOnLaunch = UserDefaults.standard.bool(forKey: AppUpdatesKeys.checkOnLaunch)
    }

    // MARK: Checking

    /// Call once at app launch. If "check on launch" is on and the last check was over a day ago,
    /// checks in the background shortly after launch and shows a toast when updates are found.
    func checkOnLaunchIfDue() {
        guard checkOnLaunch else { return }
        if let last = UserDefaults.standard.object(forKey: AppUpdatesKeys.lastCheck) as? Date,
           Date().timeIntervalSince(last) < 86_400 {
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(20))
            await check()
            let found = updates
            guard !found.isEmpty else { return }
            let names = found.prefix(3).map(\.name).joined(separator: ", ")
            let more = found.count > 3 ? " and \(found.count - 3) more" : ""
            Toast.shared.show(found.count == 1 ? "1 app update available" : "\(found.count) app updates available",
                              message: names + more,
                              symbol: "arrow.down.app.fill",
                              duration: 5)
        }
    }

    /// Checks the panel opening: only if nothing has been checked yet this session.
    func checkIfNeeded() {
        guard lastChecked == nil, !isChecking else { return }
        Task { await check() }
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true

        let brew = BrewShell.brewURL
        let mas = BrewShell.masURL
        hasBrew = brew != nil
        hasMas = mas != nil

        async let caskRun = Self.caskUpdates(brew: brew)
        async let masRun = Self.masUpdates(mas: mas)
        async let sparkleRun = Self.sparkleUpdates()
        let (casks, store, sparkle) = await (caskRun, masRun, sparkleRun)

        // An app found through Homebrew or the App Store isn't listed again from its appcast.
        let managed = casks.updates + store.updates
        let managedPaths = Set(managed.compactMap { $0.appURL?.standardizedFileURL.path })
        let managedNames = Set(managed.map { $0.name.lowercased() })
        let developer = sparkle.filter { item in
            if let path = item.appURL?.standardizedFileURL.path, managedPaths.contains(path) { return false }
            return !managedNames.contains(item.name.lowercased())
        }

        let order: [AppUpdate.Source: Int] = [.homebrew: 0, .appStore: 1, .developer: 2]
        updates = (managed + developer).sorted {
            if $0.source != $1.source { return order[$0.source, default: 0] < order[$1.source, default: 0] }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        notes = [casks.note, store.note].compactMap { $0 }
        lastChecked = Date()
        UserDefaults.standard.set(Date(), forKey: AppUpdatesKeys.lastCheck)
        isChecking = false
    }

    // MARK: Updating

    func update(_ item: AppUpdate) {
        switch item.source {
        case .developer:
            openApp(item)
        case .homebrew, .appStore:
            Task { await installManaged([item]) }
        }
    }

    func updateAllManaged() {
        let items = managedUpdates
        Task { await installManaged(items) }
    }

    func openAppStoreUpdates() {
        if let url = URL(string: "macappstore://showUpdatesPage") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Developer updates: open the app so its own updater can take over.
    func openApp(_ item: AppUpdate) {
        guard let url = item.appURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        Toast.shared.show("Opening \(item.name)",
                          message: "Use its “Check for Updates…” command to install \(item.newVersion).",
                          symbol: "arrow.up.forward.app")
    }

    private func installManaged(_ items: [AppUpdate]) async {
        let casks = items.filter { $0.source == .homebrew }
        let storeApps = items.filter { $0.source == .appStore }
        guard !casks.isEmpty || !storeApps.isEmpty else { return }

        let manager = HomebrewManager.shared
        guard !manager.isBusy else {
            Toast.shared.show("Homebrew is busy", message: manager.operation?.title, symbol: "hourglass")
            return
        }

        let ids = Set(items.map(\.id))
        updatingIDs.formUnion(ids)
        var finished: Set<String> = []

        if !casks.isEmpty {
            let title = casks.count == 1 ? "Updating \(casks[0].name)" : "Updating \(casks.count) apps"
            if let result = await manager.perform(title, ["upgrade", "--cask"] + casks.map(\.identifier)), result.succeeded {
                finished.formUnion(casks.map(\.id))
            }
        }

        if !storeApps.isEmpty {
            if let mas = BrewShell.masURL {
                let title = storeApps.count == 1 ? "Updating \(storeApps[0].name)" : "Updating \(storeApps.count) App Store apps"
                let result = await manager.perform(title, ["upgrade"] + storeApps.map(\.identifier), executable: mas)
                if let result, result.succeeded {
                    finished.formUnion(storeApps.map(\.id))
                } else if let result, !result.wasCancelled {
                    // mas can't always install (e.g. not signed in): let the App Store do it.
                    openAppStoreUpdates()
                }
            } else {
                openAppStoreUpdates()
            }
        }

        updatingIDs.subtract(ids)
        updates.removeAll { finished.contains($0.id) }
        if !finished.isEmpty {
            Toast.shared.show(finished.count == 1 ? "1 app updated" : "\(finished.count) apps updated",
                              symbol: "checkmark.circle.fill")
        }
    }

    // MARK: Homebrew casks

    nonisolated private static func caskUpdates(brew: URL?) async -> (updates: [AppUpdate], note: String?) {
        guard let brew else { return ([], nil) }
        await refreshBrewDataIfStale(brew)

        let env = BrewShell.environment(for: brew, readOnly: true)
        let run = await BrewShell.run(brew, ["outdated", "--cask", "--greedy", "--json=v2"], environment: env)
        guard run.succeeded else { return ([], "Homebrew: \(run.failureSummary)") }

        // `latest` casks always look outdated with --greedy; skip them (and skip Pocketknife
        // itself, which has its own updater with release notes).
        let entries = BrewJSON.outdatedEntries(from: run.stdout)
            .filter { $0.kind == .cask && ($0.currentVersion ?? "latest") != "latest" && $0.name != "pocketknife" }
        guard !entries.isEmpty else { return ([], nil) }

        let info = await BrewShell.run(brew, ["info", "--json=v2", "--cask"] + entries.map(\.name), environment: env)
        let metadata = info.succeeded ? caskMetadata(info.stdout) : [:]

        var result: [AppUpdate] = []
        for entry in entries {
            let meta = metadata[entry.name]
            let appURL = meta?.appName.flatMap(locateApp)
            let newVersion = UpdateVersion.caskDisplayVersion(entry.currentVersion ?? "?")
            var current = UpdateVersion.caskDisplayVersion(entry.installedVersion ?? "?")

            // Self-updating apps may already be newer than Homebrew's record; trust the bundle.
            if let appURL, let actual = bundleInfo(appURL)?["CFBundleShortVersionString"] as? String {
                if !UpdateVersion.isNewer(newVersion, than: actual) { continue }
                current = actual
            }

            result.append(AppUpdate(
                source: .homebrew,
                identifier: entry.name,
                name: meta?.name ?? entry.name,
                currentVersion: current,
                newVersion: newVersion,
                appURL: appURL
            ))
        }
        return (result, nil)
    }

    /// `brew outdated` reads Homebrew's cached package data, which only `brew update` (or an
    /// install) refreshes. Refresh it first when the cache is over a day old.
    nonisolated private static func refreshBrewDataIfStale(_ brew: URL) async {
        let cache = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Homebrew/api/cask.jws.json")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: cache.path),
              let modified = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) > 86_400 else { return }
        _ = await BrewShell.run(brew, ["update", "--quiet"], environment: BrewShell.environment(for: brew, readOnly: false))
    }

    /// Cask token → (human name, app bundle file name) from `brew info --json=v2 --cask`.
    nonisolated private static func caskMetadata(_ data: Data) -> [String: (name: String?, appName: String?)] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        var result: [String: (name: String?, appName: String?)] = [:]
        for cask in root["casks"] as? [[String: Any]] ?? [] {
            guard let token = cask["token"] as? String else { continue }
            let name = (cask["name"] as? [String])?.first
            var appName: String?
            for artifact in cask["artifacts"] as? [[String: Any]] ?? [] {
                guard let app = artifact["app"] as? [Any] else { continue }
                let target = app.compactMap { ($0 as? [String: Any])?["target"] as? String }.first
                let source = app.compactMap { $0 as? String }.first
                if let file = target ?? source {
                    appName = (file as NSString).lastPathComponent
                    break
                }
            }
            result[token] = (name, appName)
        }
        return result
    }

    nonisolated private static func locateApp(_ fileName: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            URL(fileURLWithPath: "/Applications").appendingPathComponent(fileName),
            home.appendingPathComponent("Applications").appendingPathComponent(fileName),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    nonisolated private static func bundleInfo(_ appURL: URL) -> [String: Any]? {
        NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
    }

    // MARK: Mac App Store (mas)

    nonisolated private static func masUpdates(mas: URL?) async -> (updates: [AppUpdate], note: String?) {
        guard let mas else { return ([], nil) }
        let run = await BrewShell.run(mas, ["outdated"], environment: BrewShell.environment(for: mas, readOnly: true))
        guard run.succeeded else { return ([], "App Store: \(run.failureSummary)") }
        return (parseMasOutdated(run.output), nil)
    }

    /// Parses lines like "497799835  Xcode  (15.0 -> 15.1)" or "497799835 Xcode (15.1)".
    nonisolated static func parseMasOutdated(_ output: String) -> [AppUpdate] {
        guard let withBoth = try? NSRegularExpression(pattern: #"^\s*(\d+)\s+(.+?)\s+\(([^()]*?)\s*->\s*([^()]*?)\)\s*$"#),
              let newOnly = try? NSRegularExpression(pattern: #"^\s*(\d+)\s+(.+?)\s+\(([^()]+)\)\s*$"#) else { return [] }

        var result: [AppUpdate] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let range = NSRange(line.startIndex..., in: line)
            func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
                Range(match.range(at: index), in: line).map { String(line[$0]).trimmingCharacters(in: .whitespaces) }
            }

            var id: String?, name: String?, current: String?, latest: String?
            if let match = withBoth.firstMatch(in: line, range: range) {
                id = group(match, 1); name = group(match, 2); current = group(match, 3); latest = group(match, 4)
            } else if let match = newOnly.firstMatch(in: line, range: range) {
                id = group(match, 1); name = group(match, 2); latest = group(match, 3)
            }
            guard let id, let name, let latest else { continue }

            let appURL = locateApp("\(name).app")
            let installed = current ?? appURL.flatMap { bundleInfo($0)?["CFBundleShortVersionString"] as? String } ?? "?"
            result.append(AppUpdate(source: .appStore, identifier: id, name: name,
                                    currentVersion: installed, newVersion: latest, appURL: appURL))
        }
        return result
    }

    // MARK: Sparkle appcasts

    struct SparkleApp: Sendable {
        var url: URL
        var name: String
        var bundleID: String
        var shortVersion: String?
        var build: String?
        var feedURL: URL
    }

    /// Apps in /Applications (and ~/Applications, one folder deep) whose Info.plist names a Sparkle feed.
    nonisolated static func sparkleApps() -> [SparkleApp] {
        let fm = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ]
        var bundles: [URL] = []
        for root in roots {
            let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for item in items {
                if item.pathExtension == "app" {
                    bundles.append(item)
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    let nested = (try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                    bundles += nested.filter { $0.pathExtension == "app" }
                }
            }
        }

        var seen = Set<String>()
        var apps: [SparkleApp] = []
        for bundle in bundles {
            guard let info = bundleInfo(bundle),
                  let feedString = (info["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let feed = URL(string: feedString),
                  let scheme = feed.scheme?.lowercased(), scheme == "https" || scheme == "http" else { continue }
            // App Store copies update through the store, not their feed.
            if fm.fileExists(atPath: bundle.appendingPathComponent("Contents/_MASReceipt/receipt").path) { continue }

            let bundleID = info["CFBundleIdentifier"] as? String ?? bundle.path
            guard !seen.contains(bundleID) else { continue }
            seen.insert(bundleID)

            let name = info["CFBundleDisplayName"] as? String
                ?? info["CFBundleName"] as? String
                ?? bundle.deletingPathExtension().lastPathComponent
            apps.append(SparkleApp(
                url: bundle,
                name: name,
                bundleID: bundleID,
                shortVersion: info["CFBundleShortVersionString"] as? String,
                build: info["CFBundleVersion"] as? String,
                feedURL: feed
            ))
        }
        return apps
    }

    nonisolated private static func sparkleUpdates() async -> [AppUpdate] {
        let apps = sparkleApps()
        guard !apps.isEmpty else { return [] }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let maxConcurrent = 6
        return await withTaskGroup(of: AppUpdate?.self, returning: [AppUpdate].self) { group in
            var next = 0
            while next < min(maxConcurrent, apps.count) {
                let app = apps[next]
                group.addTask { await AppUpdates.sparkleUpdate(for: app, session: session) }
                next += 1
            }
            var found: [AppUpdate] = []
            while let result = await group.next() {
                if let result { found.append(result) }
                if next < apps.count {
                    let app = apps[next]
                    group.addTask { await AppUpdates.sparkleUpdate(for: app, session: session) }
                    next += 1
                }
            }
            return found
        }
    }

    nonisolated private static func sparkleUpdate(for app: SparkleApp, session: URLSession) async -> AppUpdate? {
        guard let items = await fetchAppcast(app.feedURL, session: session) else { return nil }

        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let eligible = items.filter { item in
            guard item.channel == nil || item.channel?.isEmpty == true else { return false }
            guard item.version != nil || item.shortVersion != nil else { return false }
            if let minimum = item.minimumSystemVersion, UpdateVersion.isNewer(minimum, than: osVersion) { return false }
            return true
        }
        guard let newest = eligible.max(by: {
            UpdateVersion.compare($0.version ?? $0.shortVersion ?? "", $1.version ?? $1.shortVersion ?? "") == .orderedAscending
        }) else { return nil }

        var isNewer = false
        if let newBuild = newest.version, let build = app.build, !build.isEmpty {
            // Sparkle itself compares sparkle:version with CFBundleVersion.
            isNewer = UpdateVersion.isNewer(newBuild, than: build)
            if isNewer, let newShort = newest.shortVersion, let short = app.shortVersion {
                switch UpdateVersion.compare(newShort, short) {
                case .orderedAscending:
                    isNewer = false
                case .orderedSame:
                    // Same marketing version: only trust the build if both use the same scheme.
                    isNewer = componentCount(newBuild) == componentCount(build)
                case .orderedDescending:
                    break
                }
            }
        } else if let newShort = newest.shortVersion ?? newest.version, let short = app.shortVersion ?? app.build {
            isNewer = UpdateVersion.isNewer(newShort, than: short)
        }
        guard isNewer else { return nil }

        let current = app.shortVersion ?? app.build ?? "?"
        var display = newest.shortVersion ?? newest.version ?? "?"
        if display == current, let build = newest.version, build != display {
            display += " (\(build))"
        }
        return AppUpdate(source: .developer, identifier: app.bundleID, name: app.name,
                         currentVersion: current, newVersion: display, appURL: app.url)
    }

    nonisolated private static func componentCount(_ version: String) -> Int {
        version.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count
    }

    /// Downloads and parses an appcast. Plain-http feeds are tried over https first.
    nonisolated private static func fetchAppcast(_ url: URL, session: URLSession) async -> [AppcastParser.Item]? {
        var candidates = [url]
        if url.scheme?.lowercased() == "http",
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = "https"
            if let secure = components.url { candidates.insert(secure, at: 0) }
        }

        for candidate in candidates {
            var request = URLRequest(url: candidate, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("Pocketknife (update check)", forHTTPHeaderField: "User-Agent")
            guard let response = try? await session.data(for: request) else { continue }
            if let http = response.1 as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { continue }
            let items = AppcastParser.parse(response.0)
            if !items.isEmpty { return items }
        }
        return nil
    }
}

private enum AppUpdatesKeys {
    static let checkOnLaunch = "appUpdates.checkOnLaunch"
    static let lastCheck = "appUpdates.lastCheck"
}

// MARK: - Appcast parsing

/// Reads the `<item>`s of a Sparkle appcast: versions from `sparkle:*` elements or from the
/// enclosure's attributes (older feeds), plus channel and minimum macOS version.
final class AppcastParser: NSObject, XMLParserDelegate {
    struct Item: Sendable {
        var version: String?
        var shortVersion: String?
        var channel: String?
        var minimumSystemVersion: String?
    }

    private var items: [Item] = []
    private var current: Item?
    private var text = ""

    static func parse(_ data: Data) -> [Item] {
        let delegate = AppcastParser()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        parser.parse()
        if let pending = delegate.current { delegate.items.append(pending) }
        return delegate.items
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        if elementName == "item" {
            current = Item()
        } else if elementName == "enclosure", current != nil {
            if current?.version == nil, let version = attributeDict["sparkle:version"] {
                current?.version = version.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if current?.shortVersion == nil, let short = attributeDict["sparkle:shortVersionString"] {
                current?.shortVersion = short.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        guard current != nil else { return }
        switch elementName {
        case "item":
            if let item = current { items.append(item) }
            current = nil
        case "sparkle:version":
            if !value.isEmpty { current?.version = value }
        case "sparkle:shortVersionString":
            if !value.isEmpty { current?.shortVersion = value }
        case "sparkle:channel":
            current?.channel = value
        case "sparkle:minimumSystemVersion":
            if !value.isEmpty { current?.minimumSystemVersion = value }
        default:
            break
        }
    }
}
