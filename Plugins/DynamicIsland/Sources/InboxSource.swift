import AppKit
import Observation
import SwiftUI

/// Lets anything outside Pocketknife put a message in the island: a shell script, a Shortcut
/// ("Run Shell Script"), or a coding agent's hook (Claude Code, Codex). Each message is a small
/// JSON file dropped in the inbox folder; the island reads it, shows it and deletes it.
/// `island-notify` (in the tool's Resources) writes one for you.
///
///     {"title": "Claude Code", "message": "Needs your approval", "symbol": "sparkles",
///      "color": "purple", "app": "com.anthropic.claudefordesktop", "seconds": 8, "sticky": false}
@Observable
@MainActor
final class InboxSource: IslandSource {
    static let shared = InboxSource()

    let name = "Inbox"
    private(set) var status: SourceStatus = .off

    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pocketknife/Island/Inbox", isDirectory: true)
    }

    /// The bundled command-line helper.
    static var notifyScript: URL? {
        Bundle(for: InboxSource.self).url(forResource: "island-notify", withExtension: nil, subdirectory: "Island")
    }

    private struct Message: Decodable {
        var id: String?
        var title: String
        var message: String?
        var symbol: String?
        var color: String?
        var app: String?
        var seconds: Double?
        var sticky: Bool?
        var open: String?
    }

    private init() {}

    func start() {
        guard watcher == nil else { return }
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else {
            status = .unavailable("Couldn't open the inbox folder")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { InboxSource.shared.drain() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
        status = .running
        drain()
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        status = .off
        // Only its own messages: a waiting question from AskSource uses the same kind.
        for id in IslandCenter.shared.activities.keys.filter({ $0.hasPrefix("inbox:") }) { IslandCenter.shared.end(id: id) }
    }

    private func drain() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil) else { return }
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "json" {
            defer { try? fm.removeItem(at: file) }
            guard let data = try? Data(contentsOf: file),
                  let message = try? JSONDecoder().decode(Message.self, from: data) else { continue }
            show(message)
        }
    }

    private func show(_ message: Message) {
        let color = Self.color(named: message.color)
        let leading: IslandGlyph = message.app.map { IslandGlyph.appIcon($0) } ?? IslandGlyph.symbol(message.symbol ?? "sparkles", color)
        let sticky = message.sticky ?? false
        var actions: [IslandAction] = []
        if let open = message.open, let url = URL(string: open) {
            actions.append(IslandAction(id: "open", title: "Open", symbol: "arrow.up.right", isProminent: true) {
                NSWorkspace.shared.open(url)
            })
        }
        IslandCenter.shared.show(IslandActivity(
            id: "inbox:\(message.id ?? message.title)", kind: .inbox,
            leading: leading, trailing: .symbol(message.symbol ?? "bell.fill", color),
            title: message.title, subtitle: message.message, isTransient: !sticky, actions: actions),
            seconds: message.seconds)
        if IslandSettings.shared.config.inbox.autoExpand {
            IslandCenter.shared.expand(panel: .activities)
        }
    }

    private static func color(named name: String?) -> Color {
        switch name?.lowercased() {
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "blue": .blue
        case "pink": .pink
        case "white": .white
        case "gray", "grey": .gray
        default: .purple
        }
    }
}
