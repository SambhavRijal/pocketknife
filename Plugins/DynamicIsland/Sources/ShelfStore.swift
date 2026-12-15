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

    private static let key = "island.shelf"

    private init() {}

    func start() {
        guard status == .off else { return }
        status = .running
        let options = IslandSettings.shared.config.shelf
        if options.keepHours > 0, let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([ShelfItem].self, from: data) {
            items = saved
            prune()
        }
        publish()
    }

    func stop() {
        guard status != .off else { return }
        save()
        items = []
        status = .off
        IslandCenter.shared.end(kind: .shelf)
    }

    func add(_ urls: [URL]) {
        let options = IslandSettings.shared.config.shelf
        for url in urls where url.isFileURL && !items.contains(where: { $0.path == url.path }) {
            items.append(ShelfItem(path: url.path, added: Date()))
        }
        let limit = max(1, Int(options.maxItems))
        if items.count > limit { items.removeFirst(items.count - limit) }
        save()
        publish()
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
