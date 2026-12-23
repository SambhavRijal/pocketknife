import AppKit
import Darwin
import SwiftUI
import PocketknifeKit

// Shared plumbing for the Uninstaller and the Cleaner: measuring folders, the allow-list
// that decides what may ever be moved to the Trash, the move itself, and a few small views.
// Nothing here deletes permanently; everything goes through `FileManager.trashItem`.

/// File-system helpers. Not tied to the main actor: call the measuring and trashing
/// functions from a background task.
enum CleanupFS {
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var library: URL { home.appendingPathComponent("Library", isDirectory: true) }

    private static let sizeKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
    ]

    // MARK: Measuring

    /// Bytes on disk for a file or a whole folder (packages included). Symlinks are not followed.
    /// Unreadable parts are skipped, so the result can be an underestimate.
    static func allocatedSize(of url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: sizeKeys) else { return 0 }
        if values.isSymbolicLink == true { return 0 }
        if values.isDirectory != true {
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(sizeKeys),
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        var counter = 0
        for case let file as URL in enumerator {
            counter += 1
            if counter % 2000 == 0, Task.isCancelled { break }
            guard let fileValues = try? file.resourceValues(forKeys: sizeKeys),
                  fileValues.isRegularFile == true else { continue }
            total += Int64(fileValues.totalFileAllocatedSize ?? fileValues.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// The direct children of a folder (hidden files skipped). Empty when it's missing or unreadable.
    static func children(of folder: URL, includeHidden: Bool = false) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .contentModificationDateKey, .addedToDirectoryDateKey],
            options: includeHidden ? [] : [.skipsHiddenFiles]
        )) ?? []
    }

    /// Like `children(of:)`, but tells "empty" apart from "macOS wouldn't let us look".
    static func readableChildren(of folder: URL) -> [URL]? {
        try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
    }

    static func exists(_ url: URL) -> Bool {
        // lstat-style check so a dangling symlink still counts as "there".
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    // MARK: Safety

    /// Folders whose *contents* may be moved to the Trash. The folders themselves never are.
    static var allowedRoots: [URL] {
        let lib = library
        let xcode = lib.appendingPathComponent("Developer/Xcode", isDirectory: true)
        var roots: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
            home.appendingPathComponent("Downloads", isDirectory: true),
            home.appendingPathComponent(".npm/_cacache", isDirectory: true),
            home.appendingPathComponent(".yarn/berry/cache", isDirectory: true),
            xcode.appendingPathComponent("DerivedData", isDirectory: true),
            xcode.appendingPathComponent("Archives", isDirectory: true),
        ]
        for name in ["Application Support", "Caches", "Preferences", "Saved Application State",
                     "Containers", "Group Containers", "HTTPStorages", "WebKit", "Logs",
                     "Cookies", "LaunchAgents"] {
            roots.append(lib.appendingPathComponent(name, isDirectory: true))
        }
        for platform in ["iOS", "watchOS", "tvOS", "visionOS"] {
            roots.append(xcode.appendingPathComponent("\(platform) DeviceSupport", isDirectory: true))
        }
        return roots
    }

    private static let forbiddenPrefixes = ["/System", "/usr", "/bin", "/sbin", "/private", "/Library", "/cores", "/opt"]

    /// The last line of defence: true only for something strictly inside one of `allowedRoots`,
    /// never inside a system folder, and never an Apple item.
    static func isAllowedTarget(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        guard !path.contains("/../"), !path.hasSuffix("/..") else { return false }
        for prefix in forbiddenPrefixes where path == prefix || path.hasPrefix(prefix + "/") {
            return false
        }
        if standardized.lastPathComponent.lowercased().hasPrefix("com.apple.") { return false }

        // The containing folder, with symlinks resolved, must still sit inside the same root,
        // so a symlinked parent can't smuggle us somewhere else.
        let parentResolved = standardized.deletingLastPathComponent().resolvingSymlinksInPath().path
        for root in allowedRoots {
            let rootPath = root.standardizedFileURL.path
            let rootResolved = root.resolvingSymlinksInPath().path
            let inside = path.hasPrefix(rootPath + "/") && path.count > rootPath.count + 1
            let parentInside = parentResolved == rootResolved || parentResolved.hasPrefix(rootResolved + "/")
            if inside && parentInside { return true }
        }
        return false
    }

    // MARK: Trashing

    struct TrashResult: Sendable {
        var error: String?
        var needsAdmin = false
        var succeeded: Bool { error == nil }
    }

    /// Moves one item to the Trash after re-checking the allow-list. Something already gone counts as done.
    static func moveToTrash(_ url: URL) -> TrashResult {
        guard isAllowedTarget(url) else {
            return TrashResult(error: "Skipped: outside the folders Pocketknife cleans.")
        }
        guard exists(url) else { return TrashResult() }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return TrashResult()
        } catch {
            if isPermissionError(error) {
                return TrashResult(error: "Permission denied. It's owned by an administrator; drag it to the Trash in Finder.", needsAdmin: true)
            }
            return TrashResult(error: error.localizedDescription)
        }
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain,
           ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(EACCES) || ns.code == Int(EPERM) {
            return true
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain,
           underlying.code == Int(EACCES) || underlying.code == Int(EPERM) {
            return true
        }
        return false
    }

    // MARK: Formatting

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// "~/Library/Caches/foo" instead of the full path.
    static func displayPath(_ url: URL) -> String {
        let homePath = home.path
        let path = url.path
        return path.hasPrefix(homePath) ? "~" + String(path.dropFirst(homePath.count)) : path
    }
}

/// One thing that couldn't be moved to the Trash, for the summary card.
struct CleanupFailure: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let message: String
}

// MARK: - Shared views

/// A square checkbox in the accent colour.
struct CleanupCheckbox: View {
    let isOn: Bool
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "checkmark.square.fill" : "square")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isOn ? Appearance.shared.accentColor : Color.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(PKPressStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(isOn ? "Selected" : "Not selected")
    }
}

/// The gradient icon tile used at the top of both panels.
struct CleanupIconTile: View {
    let symbol: String
    let colors: [Color]
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
            )
    }
}

/// Green/orange card shown after an action: headline, detail and any failures.
struct CleanupSummaryCard: View {
    let title: String
    let detail: String
    let failures: [CleanupFailure]
    var onDismiss: (() -> Void)?

    var body: some View {
        PKCard {
            PKCardSection {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(failures.isEmpty ? Color.green : Color.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    if let onDismiss {
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(PKPressStyle())
                        .help("Dismiss")
                    }
                }

                if !failures.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(failures.prefix(6)) { failure in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(failure.url.lastPathComponent)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(failure.message)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .contextMenu {
                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([failure.url])
                                }
                            }
                        }
                        if failures.count > 6 {
                            Text("…and \(failures.count - 6) more")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
