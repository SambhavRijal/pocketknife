import AppKit
import CryptoKit
import Observation
import PocketknifeKit
import Security
import SwiftUI

// MARK: - Catalog

/// `catalog.json`, published with every release next to the tool zips.
struct StoreCatalog: Decodable {
    let schema: Int
    let tools: [StoreTool]
}

/// One installable tool as listed in the catalog.
struct StoreTool: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let summary: String
    let description: String?
    /// SF Symbol for its icon.
    let symbol: String
    /// Colour name: blue, orange, pink, …
    let color: String
    let category: String?
    let version: String
    /// `PocketknifeKitInfo.apiVersion` it was built against.
    let kitAPI: Int
    /// Download size in bytes.
    let size: Int
    let sha256: String
    let url: URL
    /// `Permission` raw values the tool asks for.
    let permissions: [String]?
    var developer: String? = nil
    /// Short lines for the detail page's feature list.
    var features: [String]? = nil
    /// Notes for this version, shown under "What's New".
    var whatsNew: String? = nil
    /// Icon image URL (a squircle-shaped PNG). Without one, the symbol and colour are drawn.
    var icon: String? = nil
    /// Screenshot URLs, shown on the detail page.
    var screenshots: [String]? = nil
    /// Release date of this version (yyyy-MM-dd).
    var released: String? = nil

    var tint: Color { Self.colors[color.lowercased()] ?? .accentColor }
    var iconURL: URL? { icon.flatMap(URL.init(string:)) }
    var screenshotURLs: [URL] { (screenshots ?? []).compactMap(URL.init(string:)) }
    var developerName: String { developer ?? "Pocketknife" }
    var permissionList: [Permission] { (permissions ?? []).compactMap(Permission.init(rawValue:)) }
    var isCompatible: Bool { kitAPI == PocketknifeKitInfo.apiVersion }

    private static let colors: [String: Color] = [
        "blue": .blue, "orange": .orange, "pink": .pink, "red": .red, "green": .green,
        "teal": .teal, "mint": .mint, "cyan": .cyan, "indigo": .indigo, "purple": .purple,
        "yellow": .yellow, "brown": .brown, "gray": .gray,
    ]
}

/// A tool installed on this Mac (persisted in `installed.json`).
struct InstalledTool: Codable, Hashable {
    /// What the store showed when it was installed, so it can still be listed offline.
    var listing: StoreTool
    var version: String
    /// Path of the `.bundle`, relative to `ToolStore.rootURL`.
    var bundlePath: String
    var installedAt: Date
}

// MARK: - Store

/// Browses the tool catalog and installs, updates, loads and removes tool bundles.
///
/// Tools live in `~/Library/Application Support/Pocketknife/Tools/<id>/<version>/<Name>.bundle`.
/// A bundle is only loaded if its SHA-256 matches the catalog, its code signature is valid, and
/// it's signed by the same certificate as Pocketknife itself (any valid signature in Debug builds).
@Observable
@MainActor
final class ToolStore {
    static let shared = ToolStore()

    enum CatalogState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    enum Phase: Equatable {
        case downloading
        case verifying
        case installing

        var label: String {
            switch self {
            case .downloading: "Downloading…"
            case .verifying: "Verifying…"
            case .installing: "Installing…"
            }
        }
    }

    enum Status: Equatable {
        case notInstalled
        case installed
        case updateAvailable
        /// Built for a different PocketknifeKit; needs a Pocketknife update first.
        case incompatible
        /// Already part of this build of Pocketknife.
        case included
    }

    private(set) var catalogState: CatalogState = .idle
    private(set) var catalog: [StoreTool] = []
    private(set) var installed: [String: InstalledTool] = [:]
    private(set) var busy: [String: Phase] = [:]
    private(set) var errors: [String: String] = [:]
    /// Tools whose new code only takes over after a relaunch (updates, reinstalls).
    private(set) var pendingRelaunch: Set<String> = []

    /// Plugin entry classes loaded this session, by tool id. Loaded code can't be unloaded.
    @ObservationIgnored private var loadedEntries: [String: (version: String, entry: PocketknifePluginEntry.Type)] = [:]
    /// Module ids each tool registered, so Remove can take them out again.
    @ObservationIgnored private var moduleIDs: [String: [String]] = [:]
    @ObservationIgnored private var lastRefresh: Date?
    /// Listings read from installed bundles' own store.json, for tools the catalog doesn't list.
    private(set) var bundleListings: [String: StoreTool] = [:]

    private init() {
        installed = Self.readInstalled()
    }

    // MARK: Locations

    static var rootURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Pocketknife/Tools", isDirectory: true)
    }

    private static var installedFileURL: URL { rootURL.appendingPathComponent("installed.json") }

    /// The latest release's catalog. `defaults write com.sambhavrijal.Pocketknife store.catalogURL <url>`
    /// points it somewhere else (a file:// URL works for testing).
    static var catalogURL: URL {
        if let custom = UserDefaults.standard.string(forKey: "store.catalogURL"), let url = URL(string: custom) {
            return url
        }
        let repo = (Bundle.main.infoDictionary?["PocketknifeGitHubRepo"] as? String) ?? "SambhavRijal/pocketknife"
        return URL(string: "https://github.com/\(repo)/releases/latest/download/catalog.json")!
    }

    // MARK: Listing

    /// Catalog tools, plus installed tools the catalog doesn't list (installed from a file).
    var listings: [StoreTool] {
        let ids = Set(catalog.map(\.id))
        let extra = installed.values
            .filter { !ids.contains($0.listing.id) }
            .map { bundleListings[$0.listing.id] ?? $0.listing }
        return catalog + extra.sorted { $0.name < $1.name }
    }

    func listing(id: String) -> StoreTool? {
        listings.first { $0.id == id }
    }

    var categories: [String] {
        Array(Set(listings.compactMap(\.category))).sorted()
    }

    /// Where an installed tool's bundle is on disk.
    func bundleURL(for id: String) -> URL? {
        installed[id].map { Self.rootURL.appendingPathComponent($0.bundlePath) }
    }

    /// What an installed tool added to Pocketknife, for its detail page.
    func contributions(for id: String) -> [(symbol: String, text: String)] {
        var lines: [(symbol: String, text: String)] = []
        for moduleID in moduleIDs[id] ?? [] {
            guard let module = ModuleRegistry.shared.module(id: moduleID) else { continue }
            for tool in module.tools {
                lines.append(("square.grid.2x2", "\(tool.title) tile in the \(tool.group.rawValue) tab"))
            }
            for item in module.utilities {
                lines.append(("list.bullet.rectangle", "\(item.title) in the Utilities tab"))
            }
            for pane in module.settingsPanes {
                lines.append(("gearshape", "\(pane.title) page in Settings"))
            }
            for item in module.quickPanelItems {
                lines.append(("rectangle.stack", "\(item.title) action for the Quick Panel"))
            }
        }
        return lines
    }

    /// Reads the listing a tool ships inside its bundle (`store.json`, `icon.png`, `screenshot-*.png`).
    nonisolated static func bundledListing(at url: URL) -> StoreTool? {
        guard let bundle = Bundle(url: url), let info = bundle.infoDictionary,
              let id = info["PKPluginID"] as? String else { return nil }
        let version = info["CFBundleShortVersionString"] as? String ?? "0"
        let kitAPI = info["PKKitAPI"] as? Int ?? 0
        var listing: [String: Any] = [:]
        if let file = bundle.url(forResource: "store", withExtension: "json"),
           let data = try? Data(contentsOf: file),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            listing = object
        }
        let screenshots = (bundle.urls(forResourcesWithExtension: "png", subdirectory: nil) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("screenshot") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map(\.absoluteString)
        return StoreTool(
            id: id,
            name: listing["name"] as? String ?? info["CFBundleName"] as? String ?? id,
            summary: listing["summary"] as? String ?? "",
            description: listing["description"] as? String,
            symbol: listing["symbol"] as? String ?? "shippingbox.fill",
            color: listing["color"] as? String ?? "gray",
            category: listing["category"] as? String,
            version: version,
            kitAPI: kitAPI,
            size: 0,
            sha256: "",
            url: url,
            permissions: listing["permissions"] as? [String],
            developer: listing["developer"] as? String,
            features: listing["features"] as? [String],
            whatsNew: listing["whatsNew"] as? String,
            icon: bundle.url(forResource: "icon", withExtension: "png")?.absoluteString,
            screenshots: screenshots.isEmpty ? nil : screenshots,
            released: listing["released"] as? String
        )
    }

    var updateCount: Int {
        catalog.filter { status(of: $0) == .updateAvailable }.count
    }

    func status(of tool: StoreTool) -> Status {
        if let mine = installed[tool.id] {
            if Self.isVersion(tool.version, newerThan: mine.version) {
                return tool.isCompatible ? .updateAvailable : .installed
            }
            return .installed
        }
        if ModuleRegistry.shared.module(id: tool.id) != nil { return .included }
        return tool.isCompatible ? .notInstalled : .incompatible
    }

    /// Settings page of an installed tool, if it has one.
    func settingsPane(for toolID: String) -> SettingsPane? {
        for id in moduleIDs[toolID] ?? [toolID] {
            if let pane = ModuleRegistry.shared.module(id: id)?.settingsPanes.first { return pane }
        }
        return nil
    }

    func refreshCatalog(force: Bool = true) async {
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < 30 * 60 { return }
        if catalogState == .loading { return }
        catalogState = .loading
        do {
            var request = URLRequest(url: Self.catalogURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw StoreError("The store answered with HTTP \(http.statusCode).")
            }
            let decoded = try JSONDecoder().decode(StoreCatalog.self, from: data)
            catalog = decoded.tools.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            catalogState = .loaded
            lastRefresh = Date()
        } catch let error as StoreError {
            catalogState = .failed(error.message)
        } catch is DecodingError {
            catalogState = .failed("The store's catalog couldn't be read.")
        } catch {
            catalogState = .failed("Couldn't reach the store. \(error.localizedDescription)")
        }
    }

    #if DEBUG
    /// Tool bundles Xcode built next to this app (Debug only), for trying a tool before publishing.
    var localBuilds: [URL] {
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "bundle" && Bundle(url: $0)?.infoDictionary?["PKPluginID"] != nil }
    }
    #endif

    // MARK: Launch

    /// Loads every installed tool. Call after the built-in modules register, before they start.
    func loadInstalled() {
        cleanUpOldVersions()
        for (id, tool) in installed {
            do {
                try load(bundleAt: Self.rootURL.appendingPathComponent(tool.bundlePath), id: id, version: tool.version)
            } catch {
                errors[id] = (error as? StoreError)?.message ?? error.localizedDescription
            }
        }
    }

    // MARK: Install

    func install(_ tool: StoreTool) async {
        guard busy[tool.id] == nil else { return }
        errors[tool.id] = nil
        busy[tool.id] = .downloading
        defer { busy[tool.id] = nil }

        do {
            guard tool.isCompatible else {
                throw StoreError("This version needs a newer Pocketknife. Update Pocketknife first.")
            }
            let (downloaded, response) = try await URLSession.shared.download(from: tool.url)
            defer { try? FileManager.default.removeItem(at: downloaded) }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw StoreError("Download failed (HTTP \(http.statusCode)).")
            }

            busy[tool.id] = .verifying
            let digest = try await Task.detached(priority: .userInitiated) {
                SHA256.hash(data: try Data(contentsOf: downloaded)).map { String(format: "%02x", $0) }.joined()
            }.value
            guard digest == tool.sha256.lowercased() else {
                throw StoreError("The download didn't match the store's checksum, so it wasn't installed.")
            }

            busy[tool.id] = .installing
            let bundleURL = try await unpack(zip: downloaded, id: tool.id, version: tool.version)
            try activate(bundleURL: bundleURL, id: tool.id, version: tool.version, listing: tool)
            Toast.shared.show("\(tool.name) installed", message: pendingRelaunch.contains(tool.id) ? "Relaunch Pocketknife to finish." : nil, symbol: "bag.fill")
        } catch {
            errors[tool.id] = (error as? StoreError)?.message ?? error.localizedDescription
        }
    }

    /// Installs a tool from a `.zip` or `.bundle` on disk (for testing builds before publishing).
    func installFromFile(_ url: URL) async {
        do {
            let source: URL
            var scratch: URL?
            if url.pathExtension == "zip" {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try await Self.ditto(["-x", "-k", url.path, temp.path])
                scratch = temp
                guard let found = Self.firstBundle(in: temp) else { throw StoreError("No .bundle inside that zip.") }
                source = found
            } else {
                source = url
            }
            defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }

            guard let info = Bundle(url: source)?.infoDictionary,
                  let id = info["PKPluginID"] as? String else {
                throw StoreError("That isn't a Pocketknife tool bundle (no PKPluginID).")
            }
            let version = info["CFBundleShortVersionString"] as? String ?? "0"
            let name = info["CFBundleName"] as? String ?? id
            let listing = catalog.first { $0.id == id } ?? Self.bundledListing(at: source) ?? StoreTool(
                id: id, name: name, summary: "Installed from a file", description: nil,
                symbol: "shippingbox.fill", color: "gray", category: nil, version: version,
                kitAPI: info["PKKitAPI"] as? Int ?? 0, size: 0, sha256: "", url: url, permissions: nil
            )

            let destination = Self.rootURL.appendingPathComponent("\(id)/\(version)", isDirectory: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let bundleURL = destination.appendingPathComponent(source.lastPathComponent)
            try await Self.ditto([source.path, bundleURL.path])

            try activate(bundleURL: bundleURL, id: id, version: version, listing: listing)
            Toast.shared.show("\(name) installed", message: pendingRelaunch.contains(id) ? "Relaunch Pocketknife to finish." : nil, symbol: "bag.fill")
        } catch {
            Toast.shared.show("Couldn't install", message: (error as? StoreError)?.message ?? error.localizedDescription, symbol: "xmark.octagon.fill")
        }
    }

    /// Records the install and brings the tool in, or asks for a relaunch if older code is loaded.
    private func activate(bundleURL: URL, id: String, version: String, listing: StoreTool) throws {
        try Self.verifySignature(of: bundleURL)
        let relative = String(bundleURL.path.dropFirst(Self.rootURL.path.count + 1))

        if let loaded = loadedEntries[id] {
            if loaded.version == version {
                // Same code is already in memory (removed earlier this session): register it again.
                if moduleIDs[id] == nil { registerModules(from: loaded.entry, id: id) }
            } else {
                pendingRelaunch.insert(id)
            }
        } else {
            try load(bundleAt: bundleURL, id: id, version: version)
        }

        installed[id] = InstalledTool(listing: listing, version: version, bundlePath: relative, installedAt: Date())
        saveInstalled()
    }

    // MARK: Remove

    func remove(_ id: String) {
        for moduleID in moduleIDs[id] ?? [] {
            ModuleRegistry.shared.unregister(id: moduleID)
        }
        moduleIDs[id] = nil
        bundleListings[id] = nil
        installed[id] = nil
        pendingRelaunch.remove(id)
        errors[id] = nil
        saveInstalled()
        try? FileManager.default.removeItem(at: Self.rootURL.appendingPathComponent(id, isDirectory: true))
    }

    func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open -n \"$2\"",
                              "sh", "\(pid)", Bundle.main.bundleURL.path]
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try? launcher.run()
        NSApp.terminate(nil)
    }

    // MARK: Loading

    private func load(bundleAt url: URL, id: String, version: String) throws {
        try Self.verifySignature(of: url)
        guard let bundle = Bundle(url: url) else { throw StoreError("The tool's files are missing.") }
        let api = bundle.infoDictionary?["PKKitAPI"] as? Int ?? 0
        guard api == PocketknifeKitInfo.apiVersion else {
            throw StoreError("Built for a different version of Pocketknife (kit \(api), this app has \(PocketknifeKitInfo.apiVersion)).")
        }
        do {
            try bundle.loadAndReturnError()
        } catch {
            throw StoreError("macOS wouldn't load the tool: \(error.localizedDescription)")
        }
        guard let entry = bundle.principalClass as? PocketknifePluginEntry.Type else {
            throw StoreError("The tool bundle has no Pocketknife entry point.")
        }
        loadedEntries[id] = (version, entry)
        if let listing = Self.bundledListing(at: url) {
            bundleListings[id] = listing
        }
        registerModules(from: entry, id: id)
    }

    private func registerModules(from entry: PocketknifePluginEntry.Type, id: String) {
        let modules = entry.makeModules()
        for module in modules {
            ModuleRegistry.shared.register(module)
        }
        moduleIDs[id] = modules.map { $0.id }
    }

    // MARK: Files

    private func unpack(zip: URL, id: String, version: String) async throws -> URL {
        let destination = Self.rootURL.appendingPathComponent("\(id)/\(version)", isDirectory: true)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try await Self.ditto(["-x", "-k", zip.path, destination.path])
        guard let bundle = Self.firstBundle(in: destination) else {
            throw StoreError("The download didn't contain a tool bundle.")
        }
        return bundle
    }

    /// Removes version folders that are no longer the installed one (left by updates).
    private func cleanUpOldVersions() {
        let fm = FileManager.default
        for (id, tool) in installed {
            let folder = Self.rootURL.appendingPathComponent(id, isDirectory: true)
            for version in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where version != tool.version {
                try? fm.removeItem(at: folder.appendingPathComponent(version))
            }
        }
    }

    private static func firstBundle(in folder: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.pathExtension == "bundle" }
    }

    /// `ditto` keeps code signatures, extended attributes and symlinks intact.
    private static func ditto(_ arguments: [String]) async throws {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw StoreError("Couldn't unpack the tool.") }
        }.value
    }

    private static func readInstalled() -> [String: InstalledTool] {
        guard let data = try? Data(contentsOf: installedFileURL) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: InstalledTool].self, from: data)) ?? [:]
    }

    private func saveInstalled() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(installed) else { return }
        try? FileManager.default.createDirectory(at: Self.rootURL, withIntermediateDirectories: true)
        try? data.write(to: Self.installedFileURL, options: .atomic)
    }

    // MARK: Signatures

    /// The bundle's signature must be intact, and made with the same certificate as this app.
    /// Debug builds accept any valid signature, so locally built tools load in Xcode runs.
    nonisolated static func verifySignature(of url: URL) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess, let code else {
            throw StoreError("The tool isn't signed.")
        }
        // kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate
        let flags = SecCSFlags(rawValue: (1 << 0) | (1 << 3) | (1 << 4))
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else {
            throw StoreError("The tool's signature is broken; it may have been changed after it was built.")
        }
        #if !DEBUG
        if let mine = appSigningCertificate, leafCertificate(of: code) != mine {
            throw StoreError("The tool isn't signed by the Pocketknife developer, so it wasn't loaded.")
        }
        #endif
    }

    /// Leaf certificate of the running app, or nil for an ad-hoc signed build.
    nonisolated private static var appSigningCertificate: Data? {
        var running: SecCode?
        var code: SecStaticCode?
        guard SecCodeCopySelf(SecCSFlags(), &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, SecCSFlags(), &code) == errSecSuccess, let code else { return nil }
        return leafCertificate(of: code)
    }

    nonisolated private static func leafCertificate(of code: SecStaticCode) -> Data? {
        var info: CFDictionary?
        // kSecCSSigningInformation
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: 1 << 1), &info) == errSecSuccess,
              let dict = info as NSDictionary?,
              let certificates = dict[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else { return nil }
        return SecCertificateCopyData(leaf) as Data
    }

    // MARK: Versions

    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0
            let r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

struct StoreError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
