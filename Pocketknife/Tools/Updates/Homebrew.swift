import AppKit
import Foundation
import Observation
import PocketknifeKit

/// One Homebrew formula or cask, installed or found by search.
struct BrewPackage: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case formula, cask

        var flag: String { self == .formula ? "--formula" : "--cask" }
    }

    var kind: Kind
    /// Formula name or cask token, as passed to brew.
    var name: String
    /// A cask's human name ("Visual Studio Code"); the formula name otherwise.
    var displayName: String
    /// Installed version, or the latest version for packages that aren't installed.
    var version: String
    var latestVersion: String?
    var desc: String?
    var homepage: String?
    var isInstalled: Bool
    var isOutdated: Bool
    /// False for formulae that were only pulled in as dependencies.
    var installedOnRequest: Bool
    var isPinned: Bool

    var id: String { "\(kind.rawValue):\(name)" }
}

/// A `brew search` hit, before its details are loaded.
struct BrewSearchResult: Identifiable, Hashable, Sendable {
    var kind: BrewPackage.Kind
    var name: String
    var id: String { "\(kind.rawValue):\(name)" }
}

/// One line in the live log.
struct BrewLogLine: Identifiable, Hashable {
    enum Style { case command, heading, output, warning, error, success }
    let id: Int
    let text: String
    let style: Style
}

/// Homebrew state for the panel: installed packages, search, and the one brew command that may
/// run at a time (brew holds a lock, so mutations are serialised here and share one log).
@Observable @MainActor
final class HomebrewManager {
    static let shared = HomebrewManager()

    enum LoadState: Equatable {
        case idle, loading, loaded, failed(String)
    }

    struct Operation: Equatable {
        var title: String
        var started: Date
    }

    // Installed packages
    private(set) var isInstalled = BrewShell.brewURL != nil
    private(set) var packages: [BrewPackage] = []
    private(set) var loadState: LoadState = .idle
    private(set) var lastRefreshed: Date?

    // Search
    private(set) var searchResults: [BrewSearchResult] = []
    private(set) var isSearching = false
    private(set) var searchedQuery = ""
    private(set) var details: [String: BrewPackage] = [:]
    private(set) var loadingDetails: Set<String> = []
    private(set) var detailErrors: [String: String] = [:]

    // Running command + log
    private(set) var operation: Operation?
    private(set) var lastOperationTitle: String?
    private(set) var lastOperationSucceeded: Bool?
    private(set) var log: [BrewLogLine] = []
    var isLogExpanded = true

    var isBusy: Bool { operation != nil }
    var outdated: [BrewPackage] { packages.filter(\.isOutdated) }
    var installedIDs: Set<String> { Set(packages.map(\.id)) }

    @ObservationIgnored private var handle: BrewShell.Handle?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var latestQuery = ""
    @ObservationIgnored private var nextLogID = 0
    private let maxLogLines = 1500

    private init() {}

    // MARK: Loading

    /// Loads the installed list unless it was loaded in the last 10 minutes.
    func refreshIfNeeded() {
        isInstalled = BrewShell.brewURL != nil
        guard isInstalled, loadState != .loading else { return }
        if let lastRefreshed, Date().timeIntervalSince(lastRefreshed) < 600, loadState == .loaded { return }
        Task { await refresh() }
    }

    func refresh() async {
        isInstalled = BrewShell.brewURL != nil
        guard isInstalled, loadState != .loading else { return }
        loadState = .loading

        async let infoRun = BrewShell.brew(["info", "--json=v2", "--installed"], readOnly: true)
        async let outdatedRun = BrewShell.brew(["outdated", "--json=v2"], readOnly: true)
        let (info, outdated) = await (infoRun, outdatedRun)

        guard let info else {
            isInstalled = false
            loadState = .idle
            return
        }
        guard info.succeeded else {
            loadState = .failed(info.failureSummary)
            return
        }

        let infoData = info.stdout
        let outdatedData = outdated?.succeeded == true ? outdated?.stdout : nil
        let parsed = await Task.detached(priority: .userInitiated) {
            var list = BrewJSON.packages(from: infoData, installed: true)
            if let outdatedData {
                BrewJSON.applyOutdated(outdatedData, to: &list)
            }
            return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }.value

        packages = parsed
        lastRefreshed = Date()
        loadState = .loaded
    }

    // MARK: Search

    /// Debounced remote search (`brew search --formula` and `--cask`). Empty or 1-letter queries clear it.
    func search(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        latestQuery = query
        searchTask?.cancel()
        guard query.count >= 2 else {
            searchResults = []
            searchedQuery = ""
            isSearching = false
            return
        }

        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self else { return }
            self.isSearching = true

            async let formulaRun = BrewShell.brew(["search", "--formula", query], readOnly: true)
            async let caskRun = BrewShell.brew(["search", "--cask", query], readOnly: true)
            let (formulae, casks) = await (formulaRun, caskRun)

            guard query == self.latestQuery else { return }
            var results: [BrewSearchResult] = []
            results += BrewJSON.searchNames(formulae?.output ?? "").map { BrewSearchResult(kind: .formula, name: $0) }
            results += BrewJSON.searchNames(casks?.output ?? "").map { BrewSearchResult(kind: .cask, name: $0) }
            self.searchResults = results
            self.searchedQuery = query
            self.isSearching = false
        }
    }

    /// Loads `brew info --json=v2` for a search result (once).
    func loadDetails(for result: BrewSearchResult) {
        guard details[result.id] == nil, !loadingDetails.contains(result.id) else { return }
        loadingDetails.insert(result.id)
        detailErrors[result.id] = nil
        Task {
            let run = await BrewShell.brew(["info", "--json=v2", result.kind.flag, result.name], readOnly: true)
            loadingDetails.remove(result.id)
            guard let run, run.succeeded else {
                detailErrors[result.id] = run?.failureSummary ?? "Homebrew isn't installed"
                return
            }
            let installedIDs = self.installedIDs
            if var package = BrewJSON.packages(from: run.stdout, installed: false).first {
                package.isInstalled = installedIDs.contains(package.id)
                details[result.id] = package
            } else {
                detailErrors[result.id] = "No details found"
            }
        }
    }

    // MARK: Commands

    func install(_ kind: BrewPackage.Kind, _ name: String) {
        Task { await perform("Installing \(name)", ["install", kind.flag, name]) }
    }

    func uninstall(_ package: BrewPackage) {
        Task { await perform("Uninstalling \(package.name)", ["uninstall", package.kind.flag, package.name]) }
    }

    func upgrade(_ package: BrewPackage) {
        Task { await perform("Upgrading \(package.name)", ["upgrade", package.kind.flag, package.name]) }
    }

    func upgradeAll() {
        Task {
            if let result = await perform("Upgrading all", ["upgrade"]), result.succeeded {
                Toast.shared.show("Homebrew upgraded", message: "All outdated packages are up to date.", symbol: "shippingbox.fill")
            }
        }
    }

    func update() {
        Task {
            if let result = await perform("Updating Homebrew", ["update"], refreshAfter: true), result.succeeded {
                let count = outdated.count
                Toast.shared.show("Homebrew updated",
                                  message: count == 0 ? "Everything is up to date." : "\(count) outdated package\(count == 1 ? "" : "s").",
                                  symbol: "arrow.triangle.2.circlepath")
            }
        }
    }

    func cleanup() {
        Task {
            guard let result = await perform("Cleaning up", ["cleanup"], refreshAfter: false), result.succeeded else { return }
            if let freed = Self.freedSpace(in: result.combinedText) {
                Toast.shared.show("Cleanup done", message: "Freed \(freed).", symbol: "sparkles")
            } else {
                Toast.shared.show("Cleanup done", message: "Nothing to remove.", symbol: "sparkles")
            }
        }
    }

    /// Runs a command (brew by default) with live output in the shared log.
    /// Returns nil if another command is running or the tool is missing.
    @discardableResult
    func perform(_ title: String, _ arguments: [String], executable: URL? = nil, refreshAfter: Bool = true) async -> BrewShell.Result? {
        guard operation == nil else {
            Toast.shared.show("Homebrew is busy", message: operation?.title, symbol: "hourglass")
            return nil
        }
        let usesBrew = executable == nil
        guard let tool = executable ?? BrewShell.brewURL else {
            isInstalled = false
            return nil
        }

        let handle = BrewShell.Handle()
        self.handle = handle
        operation = Operation(title: title, started: Date())
        isLogExpanded = true
        appendLog("$ \(tool.lastPathComponent) \(arguments.joined(separator: " "))", style: .command)

        let result = await BrewShell.run(
            tool,
            arguments,
            environment: BrewShell.environment(for: tool, readOnly: false),
            handle: handle
        ) { line, stream in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    HomebrewManager.shared.appendLog(line, style: Self.style(for: line, stream: stream))
                }
            }
        }

        // Let queued log lines land before the summary line.
        await Task.yield()
        if result.wasCancelled {
            appendLog("Cancelled", style: .warning)
        } else if result.succeeded {
            appendLog("Done", style: .success)
        } else {
            appendLog("Failed: \(result.failureSummary)", style: .error)
        }

        lastOperationTitle = title
        lastOperationSucceeded = result.succeeded
        operation = nil
        self.handle = nil

        if !result.succeeded && !result.wasCancelled {
            Toast.shared.show("\(title) failed", message: result.failureSummary, symbol: "exclamationmark.triangle.fill", duration: 4)
        }
        if usesBrew && refreshAfter {
            lastRefreshed = nil
            await refresh()
            details = [:]
        }
        return result
    }

    func cancelOperation() {
        handle?.cancel()
    }

    func clearLog() {
        guard operation == nil else { return }
        log = []
        lastOperationTitle = nil
        lastOperationSucceeded = nil
    }

    var logText: String { log.map(\.text).joined(separator: "\n") }

    func appendLog(_ text: String, style: BrewLogLine.Style) {
        log.append(BrewLogLine(id: nextLogID, text: text, style: style))
        nextLogID += 1
        if log.count > maxLogLines {
            log.removeFirst(log.count - maxLogLines)
        }
    }

    nonisolated private static func style(for line: String, stream: BrewShell.Stream) -> BrewLogLine.Style {
        if line.hasPrefix("==>") { return .heading }
        if line.hasPrefix("Error") { return .error }
        if line.hasPrefix("Warning") { return .warning }
        return .output
    }

    /// "This operation has freed approximately 1.2GB of disk space." → "1.2GB".
    nonisolated static func freedSpace(in text: String) -> String? {
        guard let range = text.range(of: #"freed approximately ([0-9.,]+\s?[KMGT]?B)"#, options: .regularExpression) else { return nil }
        return String(text[range]).replacingOccurrences(of: "freed approximately ", with: "")
    }
}

// MARK: - JSON parsing

/// Lenient readers for brew's JSON (schemas shift between versions, so no strict Codable).
enum BrewJSON {
    /// Parses `brew info --json=v2` output into packages.
    static func packages(from data: Data, installed: Bool) -> [BrewPackage] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var result: [BrewPackage] = []

        for formula in root["formulae"] as? [[String: Any]] ?? [] {
            guard let name = formula["name"] as? String else { continue }
            let versions = formula["versions"] as? [String: Any]
            let stable = versions?["stable"] as? String
            let installs = formula["installed"] as? [[String: Any]] ?? []
            let installedVersion = installs.last?["version"] as? String
            result.append(BrewPackage(
                kind: .formula,
                name: name,
                displayName: name,
                version: installedVersion ?? stable ?? "?",
                latestVersion: stable,
                desc: formula["desc"] as? String,
                homepage: formula["homepage"] as? String,
                isInstalled: !installs.isEmpty,
                isOutdated: installed && (formula["outdated"] as? Bool ?? false),
                installedOnRequest: installs.isEmpty ? true : (installs.first?["installed_on_request"] as? Bool ?? true),
                isPinned: formula["pinned"] as? Bool ?? false
            ))
        }

        for cask in root["casks"] as? [[String: Any]] ?? [] {
            guard let token = cask["token"] as? String else { continue }
            let latest = cask["version"] as? String
            let installedVersion = cask["installed"] as? String
            let names = cask["name"] as? [String] ?? []
            result.append(BrewPackage(
                kind: .cask,
                name: token,
                displayName: names.first ?? token,
                version: UpdateVersion.caskDisplayVersion(installedVersion ?? latest ?? "?"),
                latestVersion: latest.map(UpdateVersion.caskDisplayVersion),
                desc: cask["desc"] as? String,
                homepage: cask["homepage"] as? String,
                isInstalled: installedVersion != nil,
                isOutdated: installed && (cask["outdated"] as? Bool ?? false),
                installedOnRequest: true,
                isPinned: false
            ))
        }
        return result
    }

    /// One entry of `brew outdated --json=v2`.
    struct OutdatedEntry: Sendable {
        var kind: BrewPackage.Kind
        var name: String
        var installedVersion: String?
        var currentVersion: String?
        var pinned: Bool
    }

    static func outdatedEntries(from data: Data) -> [OutdatedEntry] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var entries: [OutdatedEntry] = []
        for (key, kind) in [("formulae", BrewPackage.Kind.formula), ("casks", BrewPackage.Kind.cask)] {
            for item in root[key] as? [[String: Any]] ?? [] {
                guard let name = item["name"] as? String ?? item["token"] as? String else { continue }
                let installed: String?
                if let list = item["installed_versions"] as? [String] {
                    installed = list.last
                } else {
                    installed = item["installed_versions"] as? String
                }
                entries.append(OutdatedEntry(
                    kind: kind,
                    name: name,
                    installedVersion: installed,
                    currentVersion: item["current_version"] as? String,
                    pinned: item["pinned"] as? Bool ?? false
                ))
            }
        }
        return entries
    }

    static func applyOutdated(_ data: Data, to packages: inout [BrewPackage]) {
        let entries = outdatedEntries(from: data)
        guard !entries.isEmpty else { return }
        var byID: [String: OutdatedEntry] = [:]
        for entry in entries { byID["\(entry.kind.rawValue):\(entry.name)"] = entry }
        for index in packages.indices {
            guard let entry = byID[packages[index].id] else { continue }
            packages[index].isOutdated = true
            if let current = entry.currentVersion {
                packages[index].latestVersion = packages[index].kind == .cask ? UpdateVersion.caskDisplayVersion(current) : current
            }
        }
    }

    /// Names from plain `brew search` output (one per line when not on a terminal).
    static func searchNames(_ output: String) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("==>") || trimmed.contains(" ") && !trimmed.contains("✔") {
                continue
            }
            for token in trimmed.split(separator: " ") {
                let name = token.replacingOccurrences(of: "✔", with: "")
                guard !name.isEmpty,
                      name.range(of: #"^[A-Za-z0-9@+._/-]+$"#, options: .regularExpression) != nil,
                      !seen.contains(name) else { continue }
                seen.insert(name)
                names.append(name)
            }
        }
        return names
    }
}
