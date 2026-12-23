import AppKit
import Observation
import UniformTypeIdentifiers

struct ShelfItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var path: String
    var added: Date

    var url: URL { URL(fileURLWithPath: path) }
}

/// Files dropped on the island, waiting to be dragged out somewhere else or AirDropped.
/// Holds paths only; the files themselves aren't copied or moved.
@Observable
@MainActor
final class ShelfStore: IslandSource {
    static let shared = ShelfStore()

    let name = "File shelf"
    private(set) var status: SourceStatus = .off
    private(set) var items: [ShelfItem] = []
    /// True while files are being dragged anywhere on screen; the island opens as a drop zone.
    private(set) var isDraggingFiles = false

    @ObservationIgnored private var dragMonitors: [Any] = []
    @ObservationIgnored private var dragChangeCount = 0
    @ObservationIgnored private var openedForDrag = false
    /// The drag going on now carries files (known before the island opens for it).
    @ObservationIgnored private var dragHasFiles = false

    private static let key = "island.shelf"

    private init() {}

    func start() {
        guard status == .off else { return }
        status = .running
        let options = IslandSettings.shared.config.shelf
        if items.isEmpty, options.keepHours > 0, let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([ShelfItem].self, from: data) {
            items = saved
            prune() // only here: after sleep, an external drive may not be back yet
        }
        publish()
        startDragWatch()
    }

    /// Keeps the files unless the feature is really off, so sleep doesn't lose them.
    func stop() {
        guard status != .off else { return }
        stopDragWatch()
        save()
        if isReallyOff(.shelf) { items = [] }
        status = .off
        IslandCenter.shared.end(kind: .shelf)
    }

    func add(_ urls: [URL]) {
        guard urls.contains(where: \.isFileURL) else { return }
        ensureOn()
        let options = IslandSettings.shared.config.shelf
        for url in urls where url.isFileURL && !items.contains(where: { $0.path == url.path }) {
            items.append(ShelfItem(path: url.path, added: Date()))
        }
        let limit = max(1, Int(options.maxItems))
        if items.count > limit { items.removeFirst(items.count - limit) }
        save()
        publish()
        // Pressed from an alert, so say it worked; a drop on the open shelf shows by itself.
        if !IslandCenter.shared.isExpanded {
            IslandCenter.shared.show(IslandActivity(
                id: "shelf.added", kind: .shelf, leading: .symbol("tray.full.fill", .blue), trailing: .symbol("checkmark", .green),
                title: "On the shelf", subtitle: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files",
                isTransient: true,
                actions: [IslandAction(id: "open", title: "Show", symbol: "tray.full") {
                    IslandCenter.shared.expand(panel: .shelf)
                }]), seconds: 3, evenIfOff: true)
        }
    }

    /// Putting something on the shelf is a clear wish to have one.
    private func ensureOn() {
        if !IslandSettings.shared.isOn(.shelf) {
            var config = IslandSettings.shared.config
            config[.shelf].isOn = true
            IslandSettings.shared.config = config
        }
    }

    func add(providers: [NSItemProvider]) {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { ShelfStore.shared.add([url]) }
                }
            }
        }
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
        save()
        publish()
    }

    func clear() {
        items = []
        save()
        publish()
    }

    func airDrop(_ items: [ShelfItem]) {
        guard !items.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        service.perform(withItems: items.map(\.url))
    }

    // MARK: - Drag anywhere

    /// Watches for a file drag starting anywhere (Finder, Desktop, a browser download) and opens the
    /// island as a drop zone once the drag comes near it. Event monitors are pushed by
    /// the system; the drag pasteboard is only read when its change count moves.
    private func startDragWatch() {
        guard dragMonitors.isEmpty else { return }
        let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
            MainActor.assumeIsolated {
                ShelfStore.shared.dragChangeCount = NSPasteboard(name: .drag).changeCount
                ShelfStore.shared.dragHasFiles = false
            }
        }
        let dragged = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { _ in
            MainActor.assumeIsolated { ShelfStore.shared.dragMoved() }
        }
        let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
            MainActor.assumeIsolated { ShelfStore.shared.dragEnded() }
        }
        dragMonitors = [down, dragged, up].compactMap { $0 }
    }

    private func stopDragWatch() {
        for monitor in dragMonitors { NSEvent.removeMonitor(monitor) }
        dragMonitors = []
        isDraggingFiles = false
        openedForDrag = false
        dragHasFiles = false
    }

    private func dragMoved() {
        guard !isDraggingFiles else { return }
        let board = NSPasteboard(name: .drag)
        if board.changeCount != dragChangeCount {
            dragChangeCount = board.changeCount
            dragHasFiles = board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        }
        guard dragHasFiles, let display = Self.islandNearPointer() else { return }
        isDraggingFiles = true
        let center = IslandCenter.shared
        openedForDrag = !center.isExpanded
        center.expand(on: display, panel: .shelf)
    }

    /// The display whose island is within about 120 points of the pointer.
    private static func islandNearPointer() -> CGDirectDisplayID? {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }),
              IslandController.shared.hasWindow(on: screen.displayID) else { return nil }
        // The closed island is roughly 200 wide, at the top centre.
        let dx = max(0, abs(pointer.x - screen.frame.midX) - 100)
        let dy = screen.frame.maxY - pointer.y
        return hypot(dx, dy) <= 120 ? screen.displayID : nil
    }

    private func dragEnded() {
        dragHasFiles = false
        guard isDraggingFiles else { return }
        let countBefore = items.count
        let shouldClose = openedForDrag
        openedForDrag = false
        // Give a drop on the island a moment to land before deciding.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            let shelf = ShelfStore.shared
            shelf.isDraggingFiles = false
            if shouldClose, shelf.items.count == countBefore {
                IslandCenter.shared.collapse()
            }
        }
    }

    private func prune() {
        let hours = IslandSettings.shared.config.shelf.keepHours
        let fm = FileManager.default
        items.removeAll { item in
            !fm.fileExists(atPath: item.path) || (hours > 0 && Date().timeIntervalSince(item.added) > hours * 3600)
        }
    }

    private func save() {
        if IslandSettings.shared.config.shelf.keepHours > 0, let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.key)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.key)
        }
    }

    private func publish() {
        guard !items.isEmpty else {
            IslandCenter.shared.end(kind: .shelf)
            return
        }
        IslandCenter.shared.show(IslandActivity(
            kind: .shelf, leading: .symbol("tray.full.fill", .blue), trailing: .text("\(items.count)", .white),
            title: "\(items.count) file\(items.count == 1 ? "" : "s") on the shelf",
            actions: [IslandAction(id: "open", title: "Show", symbol: "tray.full") {
                IslandCenter.shared.expand(panel: .shelf)
            }]))
    }
}
