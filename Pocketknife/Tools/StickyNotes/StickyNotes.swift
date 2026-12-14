import AppKit
import Observation
import PocketknifeKit

/// Pocketknife's own sticky notes: small floating windows that remember their text, colour,
/// position and size. Everything is saved as JSON in Application Support and reopened on launch.
///
/// Call `restore()` once at launch and `save()` when the app quits (edits are also saved
/// shortly after every change).
@Observable @MainActor
final class StickyNotes {
    static let shared = StickyNotes()

    /// Every saved note, oldest first.
    private(set) var notes: [StickyNote] = []

    @ObservationIgnored private var panels: [UUID: StickyNotePanel] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var didRestore = false

    static let defaultSize = CGSize(width: 240, height: 220)

    /// ~/Library/Application Support/Pocketknife/StickyNotes.json
    static var fileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Pocketknife", directoryHint: .isDirectory)
            .appending(path: "StickyNotes.json", directoryHint: .notDirectory)
    }

    private init() {}

    var visibleCount: Int { notes.filter(\.isVisible).count }

    func note(_ id: UUID) -> StickyNote? {
        notes.first { $0.id == id }
    }

    // MARK: - Launch and quit

    /// Loads the saved notes and reopens the ones that were on screen. Safe to call more than once.
    func restore() {
        guard !didRestore else { return }
        didRestore = true
        notes = Self.load()
        for note in notes where note.isVisible {
            open(note, focus: false)
        }
    }

    /// Writes all notes to disk now. Call from `applicationWillTerminate`.
    func save() {
        saveTask?.cancel()
        saveTask = nil
        guard didRestore else { return } // never overwrite the file with an empty list before loading it
        do {
            let url = Self.fileURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(notes).write(to: url, options: .atomic)
        } catch {
            NSLog("Pocketknife: couldn't save sticky notes: \(error.localizedDescription)")
        }
    }

    private static func load() -> [StickyNote] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode([StickyNote].self, from: data)
        } catch {
            // Keep the unreadable file next to the new one instead of silently losing it.
            let backup = fileURL.deletingPathExtension().appendingPathExtension("corrupt.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: fileURL, to: backup)
            NSLog("Pocketknife: couldn't read sticky notes: \(error.localizedDescription)")
            return []
        }
    }

    /// Saves half a second after the last change, so typing doesn't write on every key.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    // MARK: - Notes

    /// Creates a note near the top-right of the screen under the pointer and focuses it.
    @discardableResult
    func newNote(color: StickyColor? = nil) -> UUID {
        restore()
        let note = StickyNote(color: color ?? notes.last?.color ?? .yellow, frame: nextFrame())
        notes.append(note)
        open(note, focus: true)
        save()
        return note.id
    }

    /// Shows a hidden note (or brings a visible one to the front) and focuses it.
    func show(_ id: UUID) {
        update(id, touch: false) { $0.isVisible = true }
        if let note = self.note(id) { open(note, focus: true) }
    }

    /// Hides a note's window; the note stays saved. Empty notes are deleted instead.
    func close(_ id: UUID) {
        guard let note = self.note(id) else { return }
        if note.isEmpty {
            delete(id)
            return
        }
        panels[id]?.orderOut(nil)
        update(id, touch: false) { $0.isVisible = false }
    }

    func toggleVisibility(_ id: UUID) {
        guard let note = self.note(id) else { return }
        if note.isVisible {
            close(id)
        } else {
            show(id)
        }
    }

    func showAll() {
        for note in notes where !note.isVisible {
            update(note.id, touch: false) { $0.isVisible = true }
        }
        for note in notes { open(note, focus: false) }
    }

    func hideAll() {
        for note in notes { close(note.id) }
    }

    /// Asks first when the note has text, then deletes it for good.
    func confirmDelete(_ id: UUID) {
        guard let note = self.note(id) else { return }
        if !note.isEmpty {
            let choice = Alerts.show(
                "Delete this note?",
                message: "“\(note.title)” will be deleted. This can't be undone.",
                buttons: ["Delete", "Cancel"],
                style: .warning,
                symbol: "note.text"
            )
            guard choice == 0 else { return }
        }
        delete(id)
    }

    func delete(_ id: UUID) {
        if let panel = panels.removeValue(forKey: id) {
            panel.orderOut(nil)
            panel.close()
        }
        notes.removeAll { $0.id == id }
        save()
    }

    func setText(_ id: UUID, _ text: String) {
        guard note(id)?.text != text else { return }
        update(id) { $0.text = text }
    }

    func setColor(_ id: UUID, _ color: StickyColor) {
        update(id) { $0.color = color }
    }

    func togglePinned(_ id: UUID) {
        update(id, touch: false) { $0.isPinned.toggle() }
        if let note = self.note(id) { panels[id]?.apply(pinned: note.isPinned) }
    }

    /// Called by the note's window when it's moved or resized.
    func frameDidChange(_ id: UUID, _ frame: CGRect) {
        guard let note = self.note(id), note.frame != frame else { return }
        update(id, touch: false) { $0.frame = frame }
    }

    private func update(_ id: UUID, touch: Bool = true, _ change: (inout StickyNote) -> Void) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        change(&notes[index])
        if touch { notes[index].modified = Date() }
        scheduleSave()
    }

    // MARK: - Windows

    private func open(_ note: StickyNote, focus: Bool) {
        let panel: StickyNotePanel
        if let existing = panels[note.id] {
            panel = existing
        } else {
            panel = StickyNotePanel(noteID: note.id, frame: onScreen(note.frame))
            panels[note.id] = panel
        }
        panel.apply(pinned: note.isPinned)
        panel.orderFrontRegardless()
        if focus { panel.makeKey() }
    }

    /// Below and left of the last note, starting at the top-right of the screen under the pointer.
    private func nextFrame() -> CGRect {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = Self.defaultSize
        let step = CGFloat(visibleCount % 8) * 26
        return CGRect(
            x: visible.maxX - size.width - 40 - step,
            y: visible.maxY - size.height - 40 - step,
            width: size.width,
            height: size.height
        )
    }

    /// A saved frame from a display that's no longer attached is moved back on screen.
    private func onScreen(_ frame: CGRect) -> CGRect {
        let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(frame.insetBy(dx: 30, dy: 30)) }
        guard !visible else { return frame }
        var moved = nextFrame()
        moved.size = CGSize(width: max(frame.width, 170), height: max(frame.height, 120))
        return moved
    }
}
