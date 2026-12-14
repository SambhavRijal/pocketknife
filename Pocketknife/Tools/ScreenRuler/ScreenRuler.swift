import AppKit
import PocketknifeKit

/// Screen Ruler: crosshair with coordinates; drag to measure. Needs no permission
/// because it never captures the screen; it just draws over it.
@MainActor
final class ScreenRuler {
    static let shared = ScreenRuler()

    private var windows: [NSWindow] = []

    var isActive: Bool { !windows.isEmpty }

    private init() {}

    func start() {
        guard windows.isEmpty else { return }
        NSApp.activate()
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let window = OverlayWindow(screen: screen)
            let view = RulerView(frame: CGRect(origin: .zero, size: screen.frame.size), scale: screen.backingScaleFactor)
            view.onExit = { [weak self] in self?.stop() }
            window.contentView = view
            window.orderFrontRegardless()
            if screen.frame.contains(mouse) {
                window.makeKey()
                window.makeFirstResponder(view)
            }
            windows.append(window)
        }
    }

    func stop() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }
}

private final class RulerView: NSView {
    var onExit: (() -> Void)?

    private let scale: CGFloat
    private var cursor: NSPoint?
    private var start: NSPoint?
    private var end: NSPoint?
    private var copiedFlash = false

    private let accent = NSColor.systemPink

    init(frame: NSRect, scale: CGFloat) {
        self.scale = scale
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: Mouse & keys

    override func mouseMoved(with event: NSEvent) {
        cursor = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        cursor = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        start = point
        end = point
        cursor = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        end = constrained(point, straight: event.modifierFlags.contains(.shift))
        cursor = point
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let start, let end, abs(end.x - start.x) < 2, abs(end.y - start.y) < 2 {
            self.start = nil
            self.end = nil
        }
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        onExit?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onExit?()
        } else if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c" {
            copyMeasurement()
        } else {
            super.keyDown(with: event)
        }
    }

    private func constrained(_ point: NSPoint, straight: Bool) -> NSPoint {
        guard straight, let start else { return point }
        return abs(point.x - start.x) >= abs(point.y - start.y)
            ? NSPoint(x: point.x, y: start.y)
            : NSPoint(x: start.x, y: point.y)
    }

    // MARK: Measurement

    private var measurement: (width: CGFloat, height: CGFloat)? {
        guard let start, let end else { return nil }
        return (abs(end.x - start.x), abs(end.y - start.y))
    }

    private var measurementText: String? {
        guard let measurement else { return nil }
        let width = Int(measurement.width.rounded())
        let height = Int(measurement.height.rounded())
        if width == 0 || height == 0 {
            return "\(max(width, height))"
        }
        return "\(width) × \(height)"
    }

    private func copyMeasurement() {
        guard let text = measurementText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedFlash = true
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.copiedFlash = false
            self?.needsDisplay = true
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        // A barely visible tint: fully transparent pixels would let clicks fall through.
        NSColor.black.withAlphaComponent(0.04).setFill()
        bounds.fill()

        if let cursor {
            drawCrosshair(at: cursor)
        }
        if let start, let end {
            drawMeasurement(from: start, to: end)
        }
        drawHint()
    }

    private func drawCrosshair(at point: NSPoint) {
        accent.withAlphaComponent(0.55).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        path.move(to: NSPoint(x: 0, y: point.y.rounded() + 0.5))
        path.line(to: NSPoint(x: bounds.width, y: point.y.rounded() + 0.5))
        path.move(to: NSPoint(x: point.x.rounded() + 0.5, y: 0))
        path.line(to: NSPoint(x: point.x.rounded() + 0.5, y: bounds.height))
        path.stroke()

        // Coordinates with a top-left origin, as design tools show them.
        let label = "\(Int(point.x.rounded())), \(Int((bounds.height - point.y).rounded()))"
        drawLabel(label, near: NSPoint(x: point.x + 14, y: point.y - 26), small: true)
    }

    private func drawMeasurement(from start: NSPoint, to end: NSPoint) {
        let rect = NSRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        let isLine = rect.width < 1 || rect.height < 1

        if isLine {
            accent.setStroke()
            let line = NSBezierPath()
            line.lineWidth = 2
            line.move(to: start)
            line.line(to: end)
            // End ticks
            let horizontal = rect.height < 1
            for point in [start, end] {
                if horizontal {
                    line.move(to: NSPoint(x: point.x, y: point.y - 6))
                    line.line(to: NSPoint(x: point.x, y: point.y + 6))
                } else {
                    line.move(to: NSPoint(x: point.x - 6, y: point.y))
                    line.line(to: NSPoint(x: point.x + 6, y: point.y))
                }
            }
            line.stroke()
        } else {
            accent.withAlphaComponent(0.15).setFill()
            rect.fill()
            accent.setStroke()
            let border = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 1
            border.stroke()
        }

        guard let text = measurementText, let measurement else { return }
        var label = text + " pt"
        if scale != 1 {
            let pixels = isLine
                ? "\(Int((max(measurement.width, measurement.height) * scale).rounded())) px"
                : "\(Int((measurement.width * scale).rounded())) × \(Int((measurement.height * scale).rounded())) px"
            label += "   (\(pixels))"
        }
        if copiedFlash { label = "Copied  " + text }
        drawLabel(label, near: NSPoint(x: rect.midX, y: rect.minY - 30), centered: true)
    }

    private func drawHint() {
        let text = "Drag to measure  ·  Shift: straight line  ·  ⌘C: copy  ·  Esc: exit"
        drawLabel(text, near: NSPoint(x: bounds.midX, y: bounds.height - 60), centered: true, small: true)
    }

    private func drawLabel(_ string: String, near point: NSPoint, centered: Bool = false, small: Bool = false) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: small ? 11 : 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let text = string as NSString
        let size = text.size(withAttributes: attributes)
        var origin = NSPoint(x: centered ? point.x - size.width / 2 : point.x, y: point.y)
        // Keep the label on screen.
        origin.x = min(max(origin.x, 8), bounds.width - size.width - 8)
        origin.y = min(max(origin.y, 8), bounds.height - size.height - 8)

        let background = NSRect(origin: origin, size: size).insetBy(dx: -7, dy: -4)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: background, xRadius: 6, yRadius: 6).fill()
        text.draw(at: origin, withAttributes: attributes)
    }
}
