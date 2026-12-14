import AppKit
import ApplicationServices
import CoreGraphics
import PocketknifeKit

/// Puts content on the clipboard and pastes it into another app by synthesising ⌘V.
/// Synthesising key presses needs Accessibility; without it the content is only copied.
@MainActor
enum ClipboardPaster {
    /// ANSI "V" key. Layouts that move V (e.g. Dvorak) still map ⌘ shortcuts by key position
    /// for most apps, but see the limitation note in the report.
    private static let vKeyCode: CGKeyCode = 9

    static var canPaste: Bool { AXIsProcessTrusted() }

    /// Copies `item` and pastes it into `app` (the app that was frontmost before the history window).
    static func paste(_ item: ClipboardItem, plainText: Bool, into app: NSRunningApplication?) {
        guard ClipboardHistory.shared.copy(item, plainText: plainText) else {
            Toast.shared.show("Couldn't copy", message: item.kind == .files ? "The files no longer exist." : nil,
                              symbol: "exclamationmark.triangle.fill")
            return
        }
        guard canPaste else {
            activate(app)
            Toast.shared.show("Copied — press ⌘V", message: "Allow Accessibility for Pocketknife to paste automatically.",
                              symbol: "doc.on.clipboard.fill")
            return
        }
        activate(app)
        Task {
            // Give the app a moment to take focus before the keystroke arrives.
            try? await Task.sleep(for: .milliseconds(app == nil ? 40 : 140))
            postCommandV()
        }
    }

    /// Replaces the clipboard with its plain text, pastes, then puts the original back.
    static func pastePlainText() {
        let pasteboard = NSPasteboard.general
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            Toast.shared.show("Nothing to paste", message: "The clipboard has no text.", symbol: "doc.on.clipboard")
            return
        }
        let original = snapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        ClipboardHistory.shared.adoptPasteboardChange()

        guard canPaste else {
            // Can't paste for the user, so leave the plain version for them.
            Toast.shared.show("Plain text copied — press ⌘V", message: "Allow Accessibility for Pocketknife to paste automatically.",
                              symbol: "textformat")
            return
        }

        let plainCount = pasteboard.changeCount
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            postCommandV()
            // Apps read the pasteboard asynchronously; wait before restoring.
            try? await Task.sleep(for: .milliseconds(600))
            guard NSPasteboard.general.changeCount == plainCount else { return } // something new was copied
            restore(original, to: NSPasteboard.general)
            ClipboardHistory.shared.adoptPasteboardChange()
        }
    }

    // MARK: - Helpers

    private static func activate(_ app: NSRunningApplication?) {
        guard let app, !app.isTerminated, !ClipboardHistory.isOwn(app) else { return }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            app.activate(options: [])
        }
    }

    static func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        // Set the flags explicitly so modifiers still held from the shortcut (⌃⌥…) don't leak in.
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }

    private typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]

    private static func snapshot(_ pasteboard: NSPasteboard) -> Snapshot {
        (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            }
        }
    }

    private static func restore(_ snapshot: Snapshot, to pasteboard: NSPasteboard) {
        let items: [NSPasteboardItem] = snapshot.compactMap { entries in
            guard !entries.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in entries {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.clearContents()
        if !items.isEmpty {
            pasteboard.writeObjects(items)
        }
    }
}
