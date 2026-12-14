import AppKit
import ImageIO
import Quartz
import QuickLookThumbnailing
import PocketknifeKit

// Helpers for the Screenshots tab: cached thumbnails, Quick Look and pinning a saved file.

/// Thumbnails from Quick Look, cached in memory so switching tabs doesn't regenerate them.
@MainActor
final class ScreenshotThumbnails {
    static let shared = ScreenshotThumbnails()

    private let cache = NSCache<NSString, NSImage>()
    /// Cache keys per file, so a trashed file's thumbnails can be dropped.
    private var keys: [URL: Set<NSString>] = [:]

    private init() {
        // About what the tab shows at once; NSCache also drops them under memory pressure.
        cache.countLimit = 48
    }

    /// The thumbnail if it's already been made.
    func cached(_ url: URL, size: CGSize) -> NSImage? {
        cache.object(forKey: cacheKey(url, size))
    }

    /// Makes (or returns the cached) thumbnail fitting `size` points.
    func thumbnail(for url: URL, size: CGSize) async -> NSImage? {
        let key = cacheKey(url, size)
        if let hit = cache.object(forKey: key) { return hit }

        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
        do {
            let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            let image = representation.nsImage
            cache.setObject(image, forKey: key)
            keys[url, default: []].insert(key)
            return image
        } catch {
            return nil
        }
    }

    func forget(_ url: URL) {
        for key in keys[url] ?? [] {
            cache.removeObject(forKey: key)
        }
        keys[url] = nil
    }

    private func cacheKey(_ url: URL, _ size: CGSize) -> NSString {
        "\(url.path)|\(Int(size.width))x\(Int(size.height))" as NSString
    }
}

/// Shows captures in the system Quick Look panel (arrow keys step through the list).
final class ScreenshotQuickLook: NSObject, QLPreviewPanelDataSource {
    static let shared = ScreenshotQuickLook()

    private var urls: [URL] = []

    @MainActor
    func show(_ urls: [URL], selecting selected: URL) {
        self.urls = urls.isEmpty ? [selected] : urls
        // A menu bar app has to be active for the panel to take key focus.
        NSApp.activate()
        guard let panel = QLPreviewPanel.shared() else {
            NSWorkspace.shared.open(selected)
            return
        }
        panel.dataSource = self
        panel.reloadData()
        panel.currentPreviewItemIndex = self.urls.firstIndex(of: selected) ?? 0
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        urls.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard urls.indices.contains(index) else { return nil }
        return urls[index] as NSURL
    }
}

/// Pins a saved screenshot above every window, using Pin to Screen's `PinPanel`
/// (drag to move, scroll to resize, double-click to close).
@MainActor
final class ScreenshotPins {
    static let shared = ScreenshotPins()

    private var panels: [PinPanel] = []

    private init() {}

    /// Opens the image centred on the screen under the mouse, at its natural size (or
    /// smaller if it would cover more than 60% of the screen). Returns false if unreadable.
    func pin(contentsOf url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0, image.height > 0,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { return false }

        let pixelScale = max(screen.backingScaleFactor, 1)
        let natural = NSSize(width: CGFloat(image.width) / pixelScale, height: CGFloat(image.height) / pixelScale)
        let visible = screen.visibleFrame
        let fit = min(1, visible.width * 0.6 / natural.width, visible.height * 0.6 / natural.height)
        let size = NSSize(width: max((natural.width * fit).rounded(), 40), height: max((natural.height * fit).rounded(), 40))
        let frame = NSRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
                           width: size.width, height: size.height)

        let panel = PinPanel(image: image, frame: frame) { [weak self] closed in
            self?.panels.removeAll { $0 === closed }
        }
        panels.append(panel)
        panel.orderFrontRegardless()
        panel.makeKey()
        return true
    }

    func closeAll() {
        for panel in panels {
            panel.close()
        }
    }
}
