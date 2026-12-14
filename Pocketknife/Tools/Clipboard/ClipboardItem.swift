import AppKit
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import PocketknifeKit

/// One entry in the clipboard history. Text lives in the JSON; images and rich-text
/// representations live next to it as files named after the item's id (see `ClipboardStore`).
struct ClipboardItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case text
        case image
        case files
    }

    let id: UUID
    var kind: Kind
    var date: Date
    var isPinned: Bool = false
    /// The plain text of a text item.
    var text: String?
    /// Paths of a files item.
    var filePaths: [String]?
    /// An RTF / HTML version was saved alongside (pasted unless "plain text" is asked for).
    var hasRTF: Bool = false
    var hasHTML: Bool = false
    var imageWidth: Int?
    var imageHeight: Int?
    var imageBytes: Int?
    /// SHA-256 of the stored PNG, used to spot the same image copied twice.
    var imageHash: String?
    var sourceName: String?
    var sourceBundleID: String?

    // MARK: - Display

    var isLink: Bool {
        guard kind == .text, let text else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count < 4_000, !trimmed.contains(where: \.isWhitespace) else { return false }
        let lower = trimmed.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:")
    }

    /// One-line summary: whitespace collapsed, so multi-line text still reads well in a row.
    var title: String {
        switch kind {
        case .text:
            let prefix = (text ?? "").prefix(600)
            let collapsed = prefix.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return collapsed.isEmpty ? "Empty text" : collapsed
        case .image:
            if let imageWidth, let imageHeight {
                return "Image \(imageWidth) × \(imageHeight)"
            }
            return "Image"
        case .files:
            let names = (filePaths ?? []).map { ($0 as NSString).lastPathComponent }
            return names.isEmpty ? "Files" : names.joined(separator: ", ")
        }
    }

    /// Short secondary detail: size, file count, kind of text.
    var detail: String {
        switch kind {
        case .text:
            if isLink { return "Link" }
            let count = text?.count ?? 0
            let lines = (text ?? "").reduce(into: 1) { if $1.isNewline { $0 += 1 } }
            if lines > 1 { return "\(lines) lines · \(count) chars" }
            return count == 1 ? "1 char" : "\(count) chars"
        case .image:
            if let imageBytes {
                return ByteCountFormatter.string(fromByteCount: Int64(imageBytes), countStyle: .file)
            }
            return "Image"
        case .files:
            let count = filePaths?.count ?? 0
            if count == 1, let path = filePaths?.first {
                return ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
            }
            return "\(count) files"
        }
    }

    var symbol: String {
        switch kind {
        case .text: isLink ? "link" : "text.alignleft"
        case .image: "photo"
        case .files: "doc.on.doc"
        }
    }

    var tint: Color {
        switch kind {
        case .text: isLink ? .teal : .blue
        case .image: .purple
        case .files: .orange
        }
    }

    /// Text placed on the clipboard when pasting as plain text.
    var plainText: String? {
        switch kind {
        case .text: text
        case .files: filePaths?.joined(separator: "\n")
        case .image: nil
        }
    }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        if let text, text.localizedCaseInsensitiveContains(query) { return true }
        if let filePaths, filePaths.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        if let sourceName, sourceName.localizedCaseInsensitiveContains(query) { return true }
        if kind == .image, "image".localizedCaseInsensitiveContains(query) { return true }
        return false
    }

    func hasSameContent(as other: ClipboardItem) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .text: return text == other.text
        case .files: return filePaths == other.filePaths
        case .image: return imageHash != nil && imageHash == other.imageHash
        }
    }
}

extension Date {
    /// "Just now", "5 min. ago", "yesterday"…
    var clipboardAge: String {
        if Date.now.timeIntervalSince(self) < 60 { return "Just now" }
        return formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }
}

// MARK: - Storage

/// ~/Library/Application Support/Pocketknife/Clipboard/
///   History.json        the item list
///   Data/<id>.png       full image (size-capped)
///   Data/<id>.thumb.png small preview
///   Data/<id>.rtf/.html rich text versions
enum ClipboardStore {
    static var directory: URL {
        URL.applicationSupportDirectory
            .appending(path: "Pocketknife", directoryHint: .isDirectory)
            .appending(path: "Clipboard", directoryHint: .isDirectory)
    }

    static var historyURL: URL {
        directory.appending(path: "History.json", directoryHint: .notDirectory)
    }

    static var dataDirectory: URL {
        directory.appending(path: "Data", directoryHint: .isDirectory)
    }

    static func url(_ id: UUID, _ suffix: String) -> URL {
        dataDirectory.appending(path: "\(id.uuidString).\(suffix)", directoryHint: .notDirectory)
    }

    static func ensureDirectories() {
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
    }

    static func removeFiles(for id: UUID) {
        for suffix in ["png", "thumb.png", "rtf", "html"] {
            try? FileManager.default.removeItem(at: url(id, suffix))
        }
    }

    /// Removes data files that no item refers to any more (e.g. after a crash mid-save).
    static func removeOrphans(keeping ids: Set<UUID>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: dataDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            let idString = file.lastPathComponent.components(separatedBy: ".").first ?? ""
            if let id = UUID(uuidString: idString), ids.contains(id) { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Bytes used on disk by the history (JSON + data files).
    static func diskUsage() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}

// MARK: - Images

/// Turns copied image data into a stored PNG (capped in size) and a small thumbnail.
/// Runs off the main thread.
enum ClipboardImageProcessor {
    struct Result: Sendable {
        var png: Data
        var thumbnail: Data?
        var width: Int
        var height: Int
        var hash: String
    }

    /// Larger images are scaled down to `downscaledPixels` on their long edge before storing.
    static let maxStoredBytes = 15 * 1024 * 1024
    static let downscaledPixels = 2560
    static let thumbnailPixels = 320

    static func process(_ raw: Data, isPNG: Bool) -> Result? {
        guard let source = CGImageSourceCreateWithData(raw as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0

        var png: Data?
        if isPNG, raw.count <= maxStoredBytes {
            png = raw
        } else if raw.count <= maxStoredBytes * 4,
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let encoded = pngData(image),
                  encoded.count <= maxStoredBytes {
            png = encoded
        }
        if png == nil, let scaled = thumbnail(source, maxPixels: downscaledPixels) {
            png = pngData(scaled)
            width = scaled.width
            height = scaled.height
        }
        guard let png else { return nil }

        let thumb = thumbnail(source, maxPixels: thumbnailPixels).flatMap(pngData)
        let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        return Result(png: png, thumbnail: thumb, width: width, height: height, hash: hash)
    }

    private static func thumbnail(_ source: CGImageSource, maxPixels: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

// MARK: - App icons

/// Icons and names of source / ignored apps, looked up once per bundle id.
@MainActor
enum ClipboardAppInfo {
    private static var icons: [String: NSImage] = [:]
    private static var names: [String: String] = [:]

    static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let cached = icons[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleID] = icon
        return icon
    }

    static func name(for bundleID: String) -> String {
        if let cached = names[bundleID] { return cached }
        var name = bundleID
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        }
        names[bundleID] = name
        return name
    }
}
