import AppKit
import CoreGraphics
import Observation
import ScreenCaptureKit

/// One part of one window being watched.
struct Watcher: Identifiable {
    enum Mode: String, CaseIterable, Identifiable {
        case changes, finishes, text
        var id: String { rawValue }
        var title: String {
            switch self {
            case .changes: "Tell me when it changes"
            case .finishes: "Tell me when it stops changing"
            case .text: "Tell me when it shows a word"
            }
        }
    }

    let id = UUID()
    var name: String
    var appName: String
    var pid: pid_t
    var windowID: CGWindowID
    /// The watched part, in the window's own points (top-left origin).
    var rect: CGRect
    var mode: Mode = .changes
    var phrase = ""
    var preview: NSImage?
    var lastChange = Date()
    var isMoving = false
    var status = "Watching"
}

/// Turns any part of any window into a live activity. Every couple of seconds it takes a tiny
/// picture of that part (ScreenCaptureKit, the window can be covered), compares it with the last
/// one, and tells you when it changes, when it stops changing, or when a word shows up.
@Observable
@MainActor
final class WatchSource: IslandSource {
    static let shared = WatchSource()

    let name = "Watch"
    private(set) var status: SourceStatus = .off
    private(set) var watchers: [Watcher] = []

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var signatures: [UUID: [UInt8]] = [:]
    @ObservationIgnored private var windows: [CGWindowID: SCWindow] = [:]
    @ObservationIgnored private var tick = 0

    private init() {}

    func start() {
        if status == .off {
            // Watches kept over sleep start with a fresh look, so the gap itself isn't a change.
            for index in watchers.indices { watchers[index].lastChange = Date() }
        }
        status = .running
        startLoop()
    }

    /// Keeps the watches unless the feature is really off, so sleep doesn't lose them.
    func stop() {
        task?.cancel()
        task = nil
        if isReallyOff(.watch) { watchers = [] }
        signatures = [:]
        windows = [:]
        status = .off
        IslandCenter.shared.end(kind: .watch)
    }

    // MARK: - Adding

    /// Lets you drag over the part of a window to watch.
    func pickRegion() {
        IslandCenter.shared.collapse()
        RegionPicker.shared.pick { [weak self] rect in
            guard let self, let rect else { return }
            self.add(screenRect: rect)
        }
    }

    private func add(screenRect rect: CGRect) {
        if !IslandSettings.shared.isOn(.watch) {
            var config = IslandSettings.shared.config
            config[.watch].isOn = true
            IslandSettings.shared.config = config
        }
        // Window-server coordinates start at the top-left of the main display.
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let cgRect = CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
        let center = CGPoint(x: cgRect.midX, y: cgRect.midY)
        let me = ProcessInfo.processInfo.processIdentifier
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]) ?? []
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.contains(center) else { continue }
            let app = info[kCGWindowOwnerName as String] as? String ?? "App"
            let title = (info[kCGWindowName as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let local = cgRect.offsetBy(dx: -bounds.minX, dy: -bounds.minY).intersection(
                CGRect(origin: .zero, size: bounds.size))
            guard !local.isEmpty else { continue }
            watchers.append(Watcher(name: title ?? app, appName: app, pid: pid, windowID: number, rect: local))
            startLoop()
            IslandCenter.shared.expand(panel: .watch)
            return
        }
        IslandCenter.shared.show(IslandActivity(
            id: "watch.none", kind: .watch, leading: .symbol("eye.slash", .orange), trailing: .none,
            title: "No window there to watch", isTransient: true), seconds: 2.5)
    }

    func remove(_ id: UUID) {
        watchers.removeAll { $0.id == id }
        signatures[id] = nil
        IslandCenter.shared.end(id: "watch:\(id)")
    }

    func setMode(_ id: UUID, _ mode: Watcher.Mode, phrase: String = "") {
        guard let index = watchers.firstIndex(where: { $0.id == id }) else { return }
        watchers[index].mode = mode
        watchers[index].phrase = phrase
        watchers[index].status = "Watching"
    }

    func reveal(_ watcher: Watcher) {
        NSRunningApplication(processIdentifier: watcher.pid)?.activate()
    }

    // MARK: - Looking

    private func startLoop() {
        guard task == nil, !watchers.isEmpty else { return }
        task = Task { @MainActor in
            while !Task.isCancelled, !WatchSource.shared.watchers.isEmpty {
                await WatchSource.shared.lookOnce()
                try? await Task.sleep(for: .seconds(2))
            }
            // A cancelled loop may already have been replaced by a new one.
            if !Task.isCancelled { WatchSource.shared.task = nil }
        }
    }

    private func lookOnce() async {
        tick += 1
        let missing = watchers.contains { windows[$0.windowID] == nil }
        if missing || tick % 15 == 0 {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            } catch {
                status = .needsPermission("Screen Recording")
                return
            }
        }
        status = .running
        for watcher in watchers {
            guard let window = windows[watcher.windowID] else {
                update(watcher.id) { $0.status = "The window closed" }
                continue
            }
            let config = SCStreamConfiguration()
            config.sourceRect = watcher.rect
            config.width = max(8, Int(watcher.rect.width * 2))
            config.height = max(8, Int(watcher.rect.height * 2))
            config.showsCursor = false
            let filter = SCContentFilter(desktopIndependentWindow: window)
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { continue }
            await judge(watcher.id, image)
        }
    }

    private func judge(_ id: UUID, _ image: CGImage) async {
        guard let watcher = watchers.first(where: { $0.id == id }) else { return }
        let preview = NSImage(cgImage: image, size: NSSize(width: watcher.rect.width, height: watcher.rect.height))
        let signature = Self.signature(of: image)
        let previous = signatures[id]
        signatures[id] = signature
        let changed = previous.map { Self.difference($0, signature) > 5 } ?? false
        update(id) { $0.preview = preview }

        switch watcher.mode {
        case .changes:
            if changed {
                update(id) { $0.lastChange = Date(); $0.status = "Changed just now" }
                alert(watcher, "\(watcher.name) changed", preview)
            }
        case .finishes:
            if changed {
                update(id) { $0.lastChange = Date(); $0.isMoving = true; $0.status = "Still changing…" }
            } else if watcher.isMoving, Date().timeIntervalSince(watcher.lastChange) > 8 {
                update(id) { $0.isMoving = false; $0.status = "Settled" }
                alert(watcher, "\(watcher.name) looks finished", preview)
            }
        case .text:
            let phrase = watcher.phrase.trimmingCharacters(in: .whitespaces).lowercased()
            guard !phrase.isEmpty, changed || previous == nil else { break }
            let text = await Task.detached(priority: .utility) { ImageTools.recognize(image) }.value.lowercased()
            if text.contains(phrase), watcher.status != "Found “\(watcher.phrase)”" {
                update(id) { $0.status = "Found “\($0.phrase)”"; $0.lastChange = Date() }
                alert(watcher, "“\(watcher.phrase)” showed up in \(watcher.name)", preview)
            }
        }

        // A small live bubble beside the island for each watch.
        IslandCenter.shared.show(IslandActivity(
            id: "watch:\(id)", kind: .watch, leading: .image(preview), trailing: .symbol("eye", .orange),
            title: watcher.name, subtitle: watchers.first(where: { $0.id == id })?.status, isTransient: false,
            actions: [IslandAction(id: "show", title: "Show", symbol: "macwindow") { WatchSource.shared.reveal(watcher) }]))
    }

    private func alert(_ watcher: Watcher, _ title: String, _ preview: NSImage) {
        NSSound(named: "Glass")?.play()
        IslandCenter.shared.show(IslandActivity(
            id: "watch.alert:\(watcher.id)", kind: .watch, leading: .image(preview), trailing: .symbol("bell.fill", .orange),
            title: title, subtitle: watcher.appName, isTransient: true, isCritical: true,
            actions: [IslandAction(id: "show", title: "Show", symbol: "macwindow", isProminent: true) {
                WatchSource.shared.reveal(watcher)
            }]), seconds: 6)
    }

    private func update(_ id: UUID, _ change: (inout Watcher) -> Void) {
        guard let index = watchers.firstIndex(where: { $0.id == id }) else { return }
        change(&watchers[index])
    }

    /// A 24×24 grey picture: enough to notice a change, too small to care about noise.
    private static func signature(of image: CGImage) -> [UInt8] {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return pixels
    }

    private static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 255 }
        var total = 0
        for i in a.indices { total += abs(Int(a[i]) - Int(b[i])) }
        return Double(total) / Double(a.count)
    }
}

// MARK: - Picking a region

/// A dimmed overlay on every screen: drag a rectangle, or press Esc to cancel.
@MainActor
final class RegionPicker {
    static let shared = RegionPicker()
    private var windows: [NSWindow] = []
    private var completion: ((CGRect?) -> Void)?

    func pick(_ completion: @escaping (CGRect?) -> Void) {
        finish(nil)
        self.completion = completion
        for screen in NSScreen.screens {
            let window = PickerWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let view = PickerView(frame: CGRect(origin: .zero, size: screen.frame.size))
            let origin = screen.frame.origin
            view.onDone = { rect in
                RegionPicker.shared.finish(rect.map { $0.offsetBy(dx: origin.x, dy: origin.y) })
            }
            window.contentView = view
            window.setFrame(screen.frame, display: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            windows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        NSCursor.crosshair.push()
    }

    func finish(_ rect: CGRect?) {
        guard !windows.isEmpty || completion != nil else { return }
        if !windows.isEmpty { NSCursor.pop() }
        windows.forEach { $0.orderOut(nil) }
        windows = []
        let done = completion
        completion = nil
        done?(rect)
    }
}

private final class PickerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class PickerView: NSView {
    var onDone: ((CGRect?) -> Void)?
    private var start: CGPoint?
    private var selection: CGRect = .zero

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.32).setFill()
        bounds.fill()
        if selection.width > 0, selection.height > 0 {
            NSColor.clear.setFill()
            selection.fill(using: .copy)
            NSColor.systemOrange.setStroke()
            let outline = NSBezierPath(roundedRect: selection, xRadius: 6, yRadius: 6)
            outline.lineWidth = 2
            outline.stroke()
        }
        let hint = "Drag over what to watch  ·  Esc to cancel" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white,
        ]
        let size = hint.size(withAttributes: attributes)
        let pill = CGRect(x: bounds.midX - size.width / 2 - 16, y: bounds.maxY - 90, width: size.width + 32, height: size.height + 14)
        NSColor.black.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        hint.draw(at: CGPoint(x: pill.minX + 16, y: pill.minY + 7), withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        selection = .zero
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                           width: abs(point.x - start.x), height: abs(point.y - start.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        onDone?(selection.width > 12 && selection.height > 12 ? selection : nil)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onDone?(nil) } else { super.keyDown(with: event) }
    }
}
