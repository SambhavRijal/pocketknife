import AppKit
import ApplicationServices
import PocketknifeKit

// Accessibility (AX) plumbing for Window Layout.
//
// AX positions are in global "top-left" coordinates: the origin is the top-left corner of the
// primary display (the one with the menu bar) and y grows downwards. Cocoa (NSScreen,
// NSWindow, NSEvent.mouseLocation) uses the bottom-left corner of that same display with
// y growing upwards. Converting between them is a flip around the primary display's height,
// which works for every display, including ones above, below or left of the primary.

@MainActor
enum WLCoordinates {
    /// Height of the primary display; `NSScreen.screens.first` is always the menu-bar display.
    static var primaryHeight: CGFloat {
        NSScreen.screens.first?.frame.maxY ?? 0
    }

    /// Cocoa rect ↔ AX rect. The flip is its own inverse.
    static func flip(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Cocoa point ↔ AX point.
    static func flip(point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }
}

@MainActor
enum WLScreens {
    /// Displays left to right (then bottom to top), for next/previous display.
    static var ordered: [NSScreen] {
        NSScreen.screens.sorted {
            $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY
        }
    }

    /// The display showing most of `frame` (Cocoa coordinates).
    static func screen(for frame: CGRect) -> NSScreen? {
        var best: NSScreen?
        var bestArea: CGFloat = 0
        for screen in NSScreen.screens {
            let overlap = screen.frame.intersection(frame)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
        if let best { return best }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
    }

    /// The display under a Cocoa point (e.g. the mouse).
    static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }
}

/// Typed reads and writes of AX attributes.
enum WLAX {
    static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        copy(element, attribute) as? Bool
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        copy(element, attribute) as? String
    }

    @discardableResult
    static func set(_ element: AXUIElement, _ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(element, attribute as CFString, value) == .success
    }

    @discardableResult
    static func setPoint(_ element: AXUIElement, _ point: CGPoint) -> Bool {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return set(element, kAXPositionAttribute, value)
    }

    @discardableResult
    static func setSize(_ element: AXUIElement, _ size: CGSize) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return set(element, kAXSizeAttribute, value)
    }
}

/// A window of another app, reached through Accessibility. Hashable by AX identity,
/// so it can key the "restore" memory.
struct WLWindow: Hashable {
    let element: AXUIElement

    static func == (lhs: WLWindow, rhs: WLWindow) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }

    var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    /// The focused window of an app (falls back to its main window, then its first window).
    static func focused(ofApp pid: pid_t) -> WLWindow? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let window = WLAX.element(app, attribute) {
                return WLWindow(element: window)
            }
        }
        if let windows = WLAX.copy(app, kAXWindowsAttribute) as? [AXUIElement], let first = windows.first {
            return WLWindow(element: first)
        }
        return nil
    }

    /// The window under a point given in AX (top-left) coordinates, if any.
    static func at(axPoint: CGPoint) -> WLWindow? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(axPoint.x), Float(axPoint.y), &hit) == .success,
              let hit else { return nil }
        if WLAX.string(hit, kAXRoleAttribute) == kAXWindowRole {
            return WLWindow(element: hit)
        }
        if let window = WLAX.element(hit, kAXWindowAttribute) {
            return WLWindow(element: window)
        }
        return nil
    }

    /// Frame in AX (top-left) coordinates.
    var axFrame: CGRect? {
        guard let origin = WLAX.point(element, kAXPositionAttribute),
              let size = WLAX.size(element, kAXSizeAttribute) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// Frame in Cocoa coordinates.
    @MainActor
    var frame: CGRect? {
        axFrame.map { WLCoordinates.flip($0) }
    }

    var isFullScreen: Bool {
        WLAX.bool(element, "AXFullScreen") ?? false
    }

    /// Moves and resizes the window to a Cocoa rect. Returns the frame the app actually accepted.
    @MainActor
    @discardableResult
    func setFrame(_ target: CGRect) -> CGRect? {
        // Apps with "enhanced user interface" on (set by VoiceOver and some tools) animate and
        // fight AX resizes, so switch it off for the duration of the move.
        var app: AXUIElement?
        if let pid {
            app = AXUIElementCreateApplication(pid)
        }
        let enhanced = app.flatMap { WLAX.bool($0, "AXEnhancedUserInterface") } ?? false
        if enhanced, let app {
            WLAX.set(app, "AXEnhancedUserInterface", kCFBooleanFalse)
        }
        defer {
            if enhanced, let app {
                WLAX.set(app, "AXEnhancedUserInterface", kCFBooleanTrue)
            }
        }

        let ax = WLCoordinates.flip(target)
        // Size, move, size again: the first resize can be clamped by the old display,
        // the second one fixes that once the window is on its new display.
        WLAX.setSize(element, ax.size)
        WLAX.setPoint(element, ax.origin)
        WLAX.setSize(element, ax.size)

        // Fixed-size or size-stepped windows keep their own size; centre them in the target.
        if let actual = axFrame,
           abs(actual.width - ax.width) > 2 || abs(actual.height - ax.height) > 2 {
            let origin = CGPoint(
                x: actual.width <= ax.width ? (ax.midX - actual.width / 2).rounded() : ax.minX,
                y: actual.height <= ax.height ? (ax.midY - actual.height / 2).rounded() : ax.minY
            )
            WLAX.setPoint(element, origin)
        }
        return frame
    }
}
