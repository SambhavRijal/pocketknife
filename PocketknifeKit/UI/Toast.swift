import AppKit
import SwiftUI

/// A small, non-interactive HUD at the top of the screen ("Copied!", previews, etc.).
@MainActor
public final class Toast {
    public static let shared = Toast()

    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    private init() {}

    public func show(_ title: String, message: String? = nil, symbol: String = "checkmark.circle.fill", swatch: Color? = nil, duration: TimeInterval = 2.2) {
        let panel = panel ?? makePanel()
        self.panel = panel

        let hosting = NSHostingView(rootView: ToastView(title: title, message: message, symbol: symbol, swatch: swatch))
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

    private func hide() {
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
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }
}

private struct ToastView: View {
    let title: String
    let message: String?
    let symbol: String
    let swatch: Color?
    @State private var appeared = false

    var body: some View {
        HStack(spacing: 10) {
            if let swatch {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(swatch)
                    .frame(width: 22, height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.primary.opacity(0.2)))
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                if let message {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
        .frame(maxWidth: 360, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .pkSurface(cornerRadius: 20, floating: true)
        .pkAccent()
        .padding(12) // room for the shadow
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        .scaleEffect(appeared || PKMotion.reduceMotion ? 1 : 0.92, anchor: .top)
        .fixedSize()
        .onAppear { withAnimation(PKMotion.open) { appeared = true } }
    }
}
