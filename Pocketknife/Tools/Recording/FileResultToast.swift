import AppKit
import SwiftUI
import PocketknifeKit

/// A toast for a finished file (recording, converted media) with Reveal and Copy buttons.
/// Unlike `Toast`, it takes clicks; it never activates the app or steals focus.
@MainActor
final class FileResultToast {
    static let shared = FileResultToast()

    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    private init() {}

    /// `urls` are revealed/copied together (a batch conversion, say); the first is the main one.
    func show(_ title: String, message: String? = nil, symbol: String = "checkmark.circle.fill", color: Color = .green, urls: [URL], duration: TimeInterval = 7) {
        let panel = panel ?? makePanel()
        self.panel = panel

        let view = FileResultToastView(title: title, message: message, symbol: symbol, color: color, urls: urls) { [weak self] in
            self?.hide()
        }
        let hosting = FirstMouseHostingView(rootView: view)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        panel.setContentSize(size)

        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 16))
        }

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }

        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                if panel.alphaValue == 0 { panel.orderOut(nil) }
            }
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }

    // MARK: Shared file actions

    static func reveal(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
    }

    /// Puts the files themselves on the clipboard, ready to paste into Finder, Mail, Slack…
    static func copy(_ urls: [URL]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
    }
}

private struct FileResultToastView: View {
    let title: String
    let message: String?
    let symbol: String
    let color: Color
    let urls: [URL]
    let dismiss: () -> Void

    @State private var copied = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                if let message {
                    Text(message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: 220, alignment: .leading)

            HStack(spacing: 6) {
                toastButton("Reveal", symbol: "folder") {
                    FileResultToast.reveal(urls)
                    dismiss()
                }
                toastButton(copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : "doc.on.doc") {
                    FileResultToast.copy(urls)
                    copied = true
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .pkSurface(cornerRadius: 20, floating: true)
        .pkAccent()
        .padding(12) // room for the shadow
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        .fixedSize()
    }

    private func toastButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.09), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PKPressStyle())
    }
}
