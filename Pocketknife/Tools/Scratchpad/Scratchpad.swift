import AppKit
import KeyboardShortcuts
import Observation
import SwiftUI
import UniformTypeIdentifiers
import PocketknifeKit

extension KeyboardShortcuts.Name {
    /// Shows or hides the Scratchpad window. No default.
    static let scratchpad = Self("scratchpad")
}

/// One tab of the scratchpad.
struct ScratchNote: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Empty means "use the first line of the text".
    var title = ""
    var text = ""
    var modified = Date()

    /// The tab's label: its title, else its first line, else "Untitled".
    var displayTitle: String {
        let custom = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var cleaned = firstLine.trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix("#") { cleaned.removeFirst() }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty { return "Untitled" }
        return cleaned.count > 24 ? String(cleaned.prefix(23)) + "…" : cleaned
    }
}

/// Autosaved notes in tabs, shown in the popover (compact) and in a floating, resizable window.
///
/// Everything is saved as JSON in ~/Library/Application Support/Pocketknife/Scratchpad.json,
/// shortly after each change. Call `save()` from `applicationWillTerminate` to flush the last edit
/// and `registerShortcut()` once at launch.
@Observable @MainActor
final class Scratchpad {
    static let shared = Scratchpad()

    /// Tabs, left to right. Never empty.
    private(set) var notes: [ScratchNote]
    var selectedID: UUID {
        didSet { if selectedID != oldValue { scheduleSave() } }
    }
    /// Show rendered Markdown instead of the editor.
    var showsPreview: Bool {
        didSet { if showsPreview != oldValue { scheduleSave() } }
    }
    /// Keep the window above other apps' windows, on every Space.
    var alwaysOnTop: Bool {
        didSet {
            guard alwaysOnTop != oldValue else { return }
            window?.apply(alwaysOnTop: alwaysOnTop)
            scheduleSave()
        }
    }

    private(set) var isWindowVisible = false

    @ObservationIgnored private var window: ScratchpadWindow?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var shortcutRegistered = false

    private struct Stored: Codable {
        var notes: [ScratchNote]
        var selectedID: UUID?
        var showsPreview: Bool?
        var alwaysOnTop: Bool?
    }

    /// ~/Library/Application Support/Pocketknife/Scratchpad.json
    static var fileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Pocketknife", directoryHint: .isDirectory)
            .appending(path: "Scratchpad.json", directoryHint: .notDirectory)
    }

    private init() {
        let stored = Self.load()
        var notes = stored?.notes ?? []
        if notes.isEmpty { notes = [ScratchNote()] }
        self.notes = notes
        let selected = stored?.selectedID
        self.selectedID = notes.contains(where: { $0.id == selected }) ? selected! : notes[0].id
        self.showsPreview = stored?.showsPreview ?? false
        self.alwaysOnTop = stored?.alwaysOnTop ?? false
    }

    // MARK: - Tabs

    var selectedNote: ScratchNote {
        notes.first { $0.id == selectedID } ?? notes[0]
    }

    func note(_ id: UUID) -> ScratchNote? {
        notes.first { $0.id == id }
    }

    /// Adds an empty tab after the current one and selects it.
    @discardableResult
    func addTab() -> UUID {
        let note = ScratchNote()
        let index = notes.firstIndex { $0.id == selectedID }.map { $0 + 1 } ?? notes.count
        notes.insert(note, at: index)
        selectedID = note.id
        scheduleSave()
        return note.id
    }

    /// Closes a tab, asking first if it has text. The last tab is emptied instead of removed.
    func closeTab(_ id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        let note = notes[index]
        if !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let alert = NSAlert()
            alert.messageText = "Close “\(note.displayTitle)”?"
            alert.informativeText = "Its text will be deleted. Export it first if you want to keep it."
            alert.addButton(withTitle: "Close Tab")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        guard let current = notes.firstIndex(where: { $0.id == id }) else { return }
        if notes.count == 1 {
            notes[0] = ScratchNote()
            selectedID = notes[0].id
        } else {
            notes.remove(at: current)
            if selectedID == id {
                selectedID = notes[min(current, notes.count - 1)].id
            }
        }
        scheduleSave()
    }

    func rename(_ id: UUID, to title: String) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[index].title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        scheduleSave()
    }

    /// Moves a tab left (negative) or right (positive).
    func move(_ id: UUID, by offset: Int) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        let target = min(max(index + offset, 0), notes.count - 1)
        guard target != index else { return }
        let note = notes.remove(at: index)
        notes.insert(note, at: target)
        scheduleSave()
    }

    /// Moves tab `id` to where `target` is (drag and drop).
    func move(_ id: UUID, before target: UUID) {
        guard id != target,
              let from = notes.firstIndex(where: { $0.id == id }),
              let to = notes.firstIndex(where: { $0.id == target })
        else { return }
        let note = notes.remove(at: from)
        notes.insert(note, at: to)
        scheduleSave()
    }

    func canMove(_ id: UUID, by offset: Int) -> Bool {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return false }
        return notes.indices.contains(index + offset)
    }

    func setText(_ text: String, for id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id }), notes[index].text != text else { return }
        notes[index].text = text
        notes[index].modified = Date()
        scheduleSave()
    }

    /// Selects the tab at `index` (Cmd-1…9).
    func selectTab(at index: Int) {
        guard notes.indices.contains(index) else { return }
        selectedID = notes[index].id
    }

    // MARK: - Export

    /// Saves the current tab as a Markdown file via a save panel.
    func exportSelected() {
        let note = selectedNote
        let panel = NSSavePanel()
        panel.title = "Export Note"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = Self.fileName(for: note)
        panel.level = .modalPanel
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try note.text.write(to: url, atomically: true, encoding: .utf8)
            Toast.shared.show("Exported", message: url.lastPathComponent, symbol: "square.and.arrow.up")
        } catch {
            Toast.shared.show("Couldn't export", message: error.localizedDescription, symbol: "exclamationmark.triangle")
        }
    }

    private static func fileName(for note: ScratchNote) -> String {
        let title = note.displayTitle.replacingOccurrences(of: "…", with: "")
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let safe = title.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return (safe.isEmpty ? "Scratchpad" : safe) + ".md"
    }

    // MARK: - Window

    /// Shows the floating Scratchpad window (and brings it to the front).
    func showWindow() {
        MenuBarPopover.dismiss()
        let window = window ?? makeWindow()
        self.window = window
        window.apply(alwaysOnTop: alwaysOnTop)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        isWindowVisible = true
    }

    /// Shows the window, or hides it if it's already the key window.
    func toggleWindow() {
        if let window, window.isVisible, window.isKeyWindow {
            window.performClose(nil)
        } else {
            showWindow()
        }
    }

    func windowDidClose() {
        isWindowVisible = false
        save()
    }

    /// Hooks up the optional global shortcut (`.scratchpad`). Call once at launch.
    func registerShortcut() {
        guard !shortcutRegistered else { return }
        shortcutRegistered = true
        KeyboardShortcuts.onKeyUp(for: .scratchpad) {
            Task { @MainActor in Scratchpad.shared.toggleWindow() }
        }
    }

    private func makeWindow() -> ScratchpadWindow {
        let size = NSSize(width: 460, height: 380)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let frame = NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        return ScratchpadWindow(frame: frame)
    }

    // MARK: - Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Writes everything to disk now. Call from `applicationWillTerminate`.
    func save() {
        saveTask?.cancel()
        saveTask = nil
        let stored = Stored(notes: notes, selectedID: selectedID, showsPreview: showsPreview, alwaysOnTop: alwaysOnTop)
        do {
            let url = Self.fileURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(stored).write(to: url, options: .atomic)
        } catch {
            NSLog("Pocketknife: couldn't save scratchpad: \(error.localizedDescription)")
        }
    }

    private static func load() -> Stored? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Stored.self, from: data)
        } catch {
            // Keep the unreadable file instead of overwriting it with an empty scratchpad.
            let backup = fileURL.deletingPathExtension().appendingPathExtension("corrupt.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: fileURL, to: backup)
            NSLog("Pocketknife: couldn't read scratchpad: \(error.localizedDescription)")
            return nil
        }
    }
}

// MARK: - Window

/// The Scratchpad's own window: titled, resizable, optionally floating. Routes the usual
/// editing shortcuts itself because Pocketknife has no Edit menu.
final class ScratchpadWindow: NSWindow, NSWindowDelegate {
    init(frame: NSRect) {
        super.init(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        title = "Scratchpad"
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        minSize = NSSize(width: 300, height: 220)
        isMovableByWindowBackground = false

        let hosting = NSHostingView(rootView: ScratchpadWindowView().pkAccent())
        hosting.sizingOptions = []
        contentView = hosting

        setFrame(frame, display: false)
        setFrameAutosaveName("PocketknifeScratchpad")
        delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func apply(alwaysOnTop: Bool) {
        level = alwaysOnTop ? .floating : .normal
        collectionBehavior = alwaysOnTop ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.managed, .fullScreenAuxiliary]
    }

    func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            Scratchpad.shared.windowDidClose()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let pad = Scratchpad.shared
        var action: Selector?
        switch key {
        case "x": action = #selector(NSText.cut(_:))
        case "c": action = #selector(NSText.copy(_:))
        case "v": action = #selector(NSText.paste(_:))
        case "a": action = #selector(NSText.selectAll(_:))
        case "z": action = flags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))
        case "t", "n":
            pad.addTab()
            return true
        case "w":
            if flags.contains(.shift) {
                performClose(nil)
            } else {
                pad.closeTab(pad.selectedID)
            }
            return true
        case "s":
            pad.exportSelected()
            return true
        case "e":
            pad.showsPreview.toggle()
            return true
        case "1", "2", "3", "4", "5", "6", "7", "8", "9":
            if let number = Int(key) {
                pad.selectTab(at: number == 9 ? pad.notes.count - 1 : number - 1)
            }
            return true
        default:
            break
        }
        if let action, NSApp.sendAction(action, to: nil, from: self) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
