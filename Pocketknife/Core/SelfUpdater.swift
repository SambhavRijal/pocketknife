import AppKit
import Foundation
import Observation
import PocketknifeKit

/// Checks GitHub Releases for newer versions of Pocketknife, displays release notes,
/// and upgrades the app either through Homebrew (when installed via cask) or by downloading
/// and swapping the app bundle directly.
@Observable
@MainActor
final class SelfUpdater {
    static let shared = SelfUpdater()

    struct Release: Equatable, Sendable {
        let version: String
        let tagName: String
        let title: String
        let notes: String
        let publishedAt: Date?
        let pageURL: URL
        let downloadURL: URL?
        let assetSize: Int64?
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(progress: Double?)
        case installing(String)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var latestRelease: Release?
    private(set) var lastChecked: Date?

    var automaticallyChecks: Bool {
        didSet {
            UserDefaults.standard.set(automaticallyChecks, forKey: Keys.autoCheck)
        }
    }

    var skippedVersion: String? {
        get { UserDefaults.standard.string(forKey: Keys.skippedVersion) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.skippedVersion) }
    }

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var githubRepo: String {
        (Bundle.main.infoDictionary?["PocketknifeGitHubRepo"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "SambhavRijal/pocketknife"
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    /// Non-nil when a newer release has been found (used for badges in Settings).
    var availableRelease: Release? {
        if case .available(let release) = state { return release }
        return latestRelease.flatMap { UpdateVersion.isNewer($0.version, than: currentVersion) ? $0 : nil }
    }

    private enum Keys {
        static let autoCheck = "selfUpdater.automaticallyChecks"
        static let lastCheck = "selfUpdater.lastChecked"
        static let skippedVersion = "selfUpdater.skippedVersion"
    }

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Keys.autoCheck) == nil {
            automaticallyChecks = true
        } else {
            automaticallyChecks = defaults.bool(forKey: Keys.autoCheck)
        }
        lastChecked = defaults.object(forKey: Keys.lastCheck) as? Date
    }

    // MARK: - Checking

    /// Checks once a day shortly after launch when automatic checking is enabled.
    func checkOnLaunchIfDue() {
        guard automaticallyChecks else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < 86_400 {
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(8))
            await check(userInitiated: false)
        }
    }

    func check(userInitiated: Bool) async {
        guard !isBusy else { return }
        state = .checking

        do {
            guard let release = try await Self.fetchLatestRelease(repo: githubRepo, userAgentVersion: currentVersion) else {
                recordChecked()
                latestRelease = nil
                state = userInitiated ? .failed("No published releases found on GitHub yet.") : .idle
                if userInitiated { UpdateWindowController.shared.show() }
                return
            }

            recordChecked()

            guard UpdateVersion.isNewer(release.version, than: currentVersion) else {
                latestRelease = nil
                state = .upToDate
                if userInitiated {
                    Toast.shared.show(
                        "Pocketknife is up to date",
                        message: "Version \(currentVersion) is the latest version.",
                        symbol: "checkmark.circle.fill"
                    )
                }
                return
            }

            latestRelease = release
            if !userInitiated && release.version == skippedVersion {
                state = .idle
                return
            }

            state = .available(release)
            UpdateWindowController.shared.show()
        } catch {
            if userInitiated {
                state = .failed(error.localizedDescription)
                UpdateWindowController.shared.show()
            } else {
                state = .idle
            }
        }
    }

    func skip(_ release: Release) {
        skippedVersion = release.version
        if case .available = state {
            state = .idle
        }
        UpdateWindowController.shared.close()
    }

    private func recordChecked() {
        let now = Date()
        lastChecked = now
        UserDefaults.standard.set(now, forKey: Keys.lastCheck)
    }

    // MARK: - Installing

    func install(_ release: Release) async {
        guard !isBusy else { return }

        // If the user runs Pocketknife from Xcode/DerivedData, still allow installing to /Applications
        // instead of mutating DerivedData.
        let runningURL = Bundle.main.bundleURL.standardizedFileURL
        let isDevBuild = runningURL.path.contains("/DerivedData/") || runningURL.path.contains("/build/")
        let targetURL = isDevBuild
            ? URL(fileURLWithPath: "/Applications/Pocketknife.app")
            : runningURL

        if Self.isManagedByHomebrew(appURL: targetURL), let brew = BrewShell.brewURL {
            state = .installing("Checking Homebrew tap…")
            _ = await BrewShell.run(brew, ["update", "--quiet"], environment: BrewShell.environment(for: brew, readOnly: false))
            if await Self.homebrewHasVersion(release.version, brew: brew) {
                state = .installing("Upgrading via Homebrew…")
                let upgrade = await BrewShell.run(
                    brew,
                    ["upgrade", "--cask", "pocketknife"],
                    environment: BrewShell.environment(for: brew, readOnly: false)
                )
                if upgrade.succeeded {
                    state = .installing("Relaunching Pocketknife…")
                    relaunchAndQuit(appURL: targetURL)
                    return
                }
            }
        }

        // Direct download fallback (works for manual installs and whenever the tap lags behind the release).
        guard let downloadURL = release.downloadURL else {
            NSWorkspace.shared.open(release.pageURL)
            state = .failed("This release has no downloadable zip archive. Opened the release page in your browser.")
            return
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketknifeUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            let zipURL = workDir.appendingPathComponent("Pocketknife.zip")

            state = .downloading(progress: release.assetSize != nil ? 0 : nil)
            try await download(from: downloadURL, to: zipURL, expectedBytes: release.assetSize)

            state = .installing("Extracting Pocketknife \(release.version)…")
            let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

            let ditto = await runTool("/usr/bin/ditto", ["-xk", zipURL.path, extractDir.path])
            guard ditto.status == 0 else {
                throw UpdaterError.message("Couldn't extract the downloaded archive.")
            }

            guard let newAppURL = Self.findAppBundle(in: extractDir) else {
                throw UpdaterError.message("Pocketknife.app wasn't found inside the downloaded archive.")
            }

            // Strip quarantine so un-notarized GitHub builds launch cleanly without Gatekeeper blocking.
            _ = await runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newAppURL.path])

            state = .installing("Installing & relaunching…")
            try installAndRelaunch(newAppURL: newAppURL, targetURL: targetURL, cleanupDir: workDir)
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            state = .failed(error.localizedDescription)
        }
    }

    private func download(from url: URL, to destination: URL, expectedBytes: Int64?) async throws {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.setValue("Pocketknife/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UpdaterError.message("Download failed (HTTP \(http.statusCode)).")
        }

        let total = response.expectedContentLength > 0 ? response.expectedContentLength : (expectedBytes ?? 0)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var received: Int64 = 0
        var lastReported = Date.distantPast

        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if total > 0 && Date().timeIntervalSince(lastReported) >= 0.08 {
                    lastReported = Date()
                    state = .downloading(progress: min(1, Double(received) / Double(total)))
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
        }
        if total > 0 {
            state = .downloading(progress: 1)
        }
    }

    private func installAndRelaunch(newAppURL: URL, targetURL: URL, cleanupDir: URL) throws {
        let parent = targetURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdaterError.message("Pocketknife doesn't have permission to write to \(parent.path). Move Pocketknife to /Applications or update via Homebrew.")
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        #!/bin/sh
        PID="$1"
        NEW_APP="$2"
        TARGET_APP="$3"
        WORK_DIR="$4"
        BACKUP_APP="$WORK_DIR/Pocketknife.old.app"

        while kill -0 "$PID" 2>/dev/null; do
            sleep 0.2
        done

        if [ -e "$TARGET_APP" ]; then
            mv "$TARGET_APP" "$BACKUP_APP" || exit 1
        fi

        if mv "$NEW_APP" "$TARGET_APP"; then
            rm -rf "$BACKUP_APP"
            /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true
            open -n "$TARGET_APP"
            rm -rf "$WORK_DIR"
        else
            [ -e "$BACKUP_APP" ] && mv "$BACKUP_APP" "$TARGET_APP"
            open -n "$TARGET_APP"
            rm -rf "$WORK_DIR"
            exit 1
        fi
        """

        let scriptURL = cleanupDir.appendingPathComponent("install.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [scriptURL.path, "\(pid)", newAppURL.path, targetURL.path, cleanupDir.path]
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()

        NSApp.terminate(nil)
    }

    private func relaunchAndQuit(appURL: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [
            "-c",
            "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open -n \"$2\"",
            "sh",
            "\(pid)",
            appURL.path,
        ]
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try? launcher.run()
        NSApp.terminate(nil)
    }

    // MARK: - Helpers

    private enum UpdaterError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self {
            case .message(let text): text
            }
        }
    }

    nonisolated private static func isManagedByHomebrew(appURL: URL) -> Bool {
        guard appURL.path == "/Applications/Pocketknife.app" else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: "/opt/homebrew/Caskroom/pocketknife")
            || fm.fileExists(atPath: "/usr/local/Caskroom/pocketknife")
    }

    nonisolated private static func homebrewHasVersion(_ version: String, brew: URL) async -> Bool {
        let env = BrewShell.environment(for: brew, readOnly: true)
        let info = await BrewShell.run(brew, ["info", "--json=v2", "--cask", "pocketknife"], environment: env)
        guard info.succeeded,
              let root = (try? JSONSerialization.jsonObject(with: info.stdout)) as? [String: Any],
              let cask = (root["casks"] as? [[String: Any]])?.first,
              let caskVersion = cask["version"] as? String else {
            return false
        }
        let normalized = UpdateVersion.caskDisplayVersion(caskVersion)
        return UpdateVersion.compare(normalized, version) != .orderedAscending
    }

    nonisolated private static func findAppBundle(in directory: URL) -> URL? {
        let direct = directory.appendingPathComponent("Pocketknife.app")
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for case let url as URL in enumerator {
            if url.pathExtension == "app" { return url }
        }
        return nil
    }

    private func runTool(_ path: String, _ arguments: [String]) async -> (status: Int32, output: String) {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            guard (try? process.run()) != nil else { return (-1, "") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
    }

    nonisolated private static func fetchLatestRelease(repo: String, userAgentVersion: String) async throws -> Release? {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw UpdaterError.message("Invalid GitHub repository setting: \(repo)")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Pocketknife/\(userAgentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { return nil }
            // 403/429: GitHub's API allows 60 unauthenticated requests an hour per network.
            // The regular release pages have no such limit, so read the release from those.
            if http.statusCode == 403 || http.statusCode == 429 {
                return try await fetchLatestReleaseWithoutAPI(repo: repo, userAgentVersion: userAgentVersion)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw UpdaterError.message("GitHub returned HTTP \(http.statusCode).")
            }
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            throw UpdaterError.message("Couldn't read the release details from GitHub.")
        }

        let version = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        let title = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBody = (json["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pageURL = (json["html_url"] as? String).flatMap(URL.init(string:))
            ?? URL(string: "https://github.com/\(repo)/releases/tag/\(tag)")!

        let publishedAt: Date? = (json["published_at"] as? String).flatMap {
            ISO8601DateFormatter().date(from: $0)
        }

        let assets = json["assets"] as? [[String: Any]] ?? []
        let zipAsset = assets.first {
            let name = ($0["name"] as? String ?? "").lowercased()
            return name.hasSuffix(".zip") && name.contains("pocketknife")
        } ?? assets.first {
            ($0["name"] as? String ?? "").lowercased().hasSuffix(".zip")
        }

        let downloadURL = (zipAsset?["browser_download_url"] as? String).flatMap(URL.init(string:))
        let assetSize = (zipAsset?["size"] as? NSNumber)?.int64Value

        return Release(
            version: version,
            tagName: tag,
            title: (title?.isEmpty == false ? title! : "Pocketknife \(version)"),
            notes: rawBody.isEmpty ? "No release notes were included for this release." : rawBody,
            publishedAt: publishedAt,
            pageURL: pageURL,
            downloadURL: downloadURL,
            assetSize: assetSize
        )
    }

    /// Finds the latest release without GitHub's API: `releases/latest` redirects to the
    /// latest tag's page, the app zip has a fixed name, and the notes are that version's
    /// section of CHANGELOG.md (the same text the release workflow publishes).
    nonisolated private static func fetchLatestReleaseWithoutAPI(repo: String, userAgentVersion: String) async throws -> Release? {
        guard let latestURL = URL(string: "https://github.com/\(repo)/releases/latest") else { return nil }
        var request = URLRequest(url: latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "HEAD"
        request.setValue("Pocketknife/\(userAgentVersion)", forHTTPHeaderField: "User-Agent")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let finalURL = response.url, finalURL.pathComponents.contains("tag"),
              let tag = finalURL.pathComponents.last, tag != "latest" else {
            if (response as? HTTPURLResponse)?.statusCode == 404 { return nil }
            throw UpdaterError.message("GitHub is limiting update checks right now. Try again in a little while.")
        }
        let version = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag

        var notes = "No release notes were included for this release."
        if let changelogURL = URL(string: "https://raw.githubusercontent.com/\(repo)/\(tag)/CHANGELOG.md"),
           let (data, changelogResponse) = try? await URLSession.shared.data(from: changelogURL),
           (changelogResponse as? HTTPURLResponse)?.statusCode == 200 {
            let section = changelogSection(String(decoding: data, as: UTF8.self), version: version)
            if !section.isEmpty { notes = section }
        }

        return Release(
            version: version,
            tagName: tag,
            title: "Pocketknife \(version)",
            notes: notes,
            publishedAt: nil,
            pageURL: finalURL,
            downloadURL: URL(string: "https://github.com/\(repo)/releases/download/\(tag)/Pocketknife-\(version).zip"),
            assetSize: nil
        )
    }

    /// The text under `## <version>` in a changelog, up to the next `## ` heading.
    nonisolated private static func changelogSection(_ changelog: String, version: String) -> String {
        var lines: [Substring] = []
        var inside = false
        for line in changelog.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") {
                if inside { break }
                inside = line.dropFirst(3).trimmingCharacters(in: .whitespaces) == version
                continue
            }
            if inside { lines.append(line) }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
