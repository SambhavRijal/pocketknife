import AppKit
import SwiftUI
import PocketknifeKit

/// Opens small, regular tool windows (Wi-Fi Password, QR scanner), one per id.
@MainActor
final class ToolWindows: NSObject, NSWindowDelegate {
    static let shared = ToolWindows()

    private var windows: [String: NSWindow] = [:]
    private var closeHandlers: [String: () -> Void] = [:]

    private override init() {}

    func show<Content: View>(id: String, title: String, content: Content, onClose: (() -> Void)? = nil) {
        if let existing = windows[id] {
            NSApp.activate()
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: content.pkAccent())
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(id)
        window.delegate = self
        window.level = .floating
        window.center()

        windows[id] = window
        closeHandlers[id] = onClose

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close(_ id: String) {
        windows[id]?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let id = window.identifier?.rawValue else { return }
        windows[id] = nil
        closeHandlers.removeValue(forKey: id)?()
    }
}
