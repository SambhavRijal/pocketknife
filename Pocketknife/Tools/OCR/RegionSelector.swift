import AppKit
import PocketknifeKit

/// Dims every screen and lets the user drag a rectangle, like ⌘⇧4. Esc cancels.
@MainActor
final class RegionSelector {
    struct Selection {
        /// In global screen coordinates (origin bottom-left of the main screen).
        let rect: CGRect
        let screen: NSScreen
    }

    private static var active: RegionSelector?

    private var windows: [NSWindow] = []
    private var continuation: CheckedContinuation<Selection?, Never>?

    static func select() async -> Selection? {
        guard active == nil else { return nil }
        return await withCheckedContinuation { continuation in
            let selector = RegionSelector()
            selector.continuation = continuation
            active = selector
            selector.begin()
        }
    }

    private func begin() {
        NSApp.activate()
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let window = OverlayWindow(screen: screen)
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.onFinish = { [weak self] rect in
                guard let self else { return }
                if let rect {
                    let global = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
                    self.finish(Selection(rect: global, screen: screen))
                } else {
                    self.finish(nil)
                }
            }
            window.contentView = view
            window.orderFrontRegardless()
            if screen.frame.contains(mouse) {
                window.makeKey()
                window.makeFirstResponder(view)
            }
            windows.append(window)
        }
        NSCursor.crosshair.push()
    }

    private func finish(_ selection: Selection?) {
        NSCursor.pop()
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        continuation?.resume(returning: selection)
        continuation = nil
        Self.active = nil
    }
}

private final class SelectionView: NSView {
    var onFinish: ((CGRect?) -> Void)?

    private var start: NSPoint?
    private var current: NSPoint?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private var selectionRect: CGRect? {
        guard let start, let current else { return nil }
        return CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(start.x - current.x),
            height: abs(start.y - current.y)
        )
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        guard let rect = selectionRect, rect.width >= 4, rect.height >= 4 else {
            start = nil
            current = nil
            needsDisplay = true
            return
        }
        onFinish?(rect)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onFinish?(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.3).setFill()
        bounds.fill()

        guard let rect = selectionRect else { return }
        NSColor.clear.setFill()
        rect.fill(using: .copy)

        let border = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        NSColor.white.setStroke()
        border.stroke()

        let label = "\(Int(rect.width)) × \(Int(rect.height))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = label.size(withAttributes: attributes)
        let origin = NSPoint(x: rect.maxX - size.width - 6, y: max(rect.minY - size.height - 6, 4))
        let background = NSRect(origin: origin, size: size).insetBy(dx: -4, dy: -2)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: background, xRadius: 4, yRadius: 4).fill()
        label.draw(at: origin, withAttributes: attributes)
    }
}
