import CoreGraphics
import Foundation

/// Where the windows and the menu bar are. Only their places: no names, no contents.
struct WindowMap: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        let id: CGWindowID
        /// From the top left, first of all displays and then of one.
        let rect: CGRect
    }
    /// Front to back.
    private(set) var windows: [Window] = []
    /// The menu bar, which is never translated.
    private(set) var quiet: [CGRect] = []

    init() {
        let own = Int(getpid())
        for info in CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? [] {
            guard let layer = info[kCGWindowLayer] as? Int, let id = info[kCGWindowNumber] as? CGWindowID,
                  let bounds = info[kCGWindowBounds] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
            if layer == CGWindowLevelForKey(.mainMenuWindow) {
                quiet.append(rect)
            } else if layer == 0 || layer < Int(CGWindowLevelForKey(.dockWindow)) && layer > 0 || layer == CGWindowLevelForKey(.popUpMenuWindow) {
                // Something see-through covers nothing.
                guard (info[kCGWindowAlpha] as? Double ?? 1) > 0.05, rect.width > 20, rect.height > 20 else { continue }
                if layer > 0, info[kCGWindowOwnerPID] as? Int == own { continue }
                windows.append(Window(id: id, rect: rect))
            }
        }
    }

    private init(windows: [Window], quiet: [CGRect]) { self.windows = windows; self.quiet = quiet }

    /// The part on one display, from its own top left.
    func on(_ display: CGRect) -> WindowMap {
        func move(_ r: CGRect) -> CGRect { r.offsetBy(dx: -display.minX, dy: -display.minY) }
        return WindowMap(windows: windows.filter { $0.rect.intersects(display) }.map { Window(id: $0.id, rect: move($0.rect)) },
                         quiet: quiet.filter { $0.intersects(display) }.map(move))
    }

    static func scaled(_ r: CGRect, _ by: CGFloat) -> CGRect { CGRect(x: r.minX * by, y: r.minY * by, width: r.width * by, height: r.height * by) }

    /// What is left of an area behind others, as areas that don't overlap.
    static func subtract(_ covers: [CGRect], from area: CGRect) -> [CGRect] {
        covers.reduce([area]) { left, cover in
            left.flatMap { r -> [CGRect] in
                let c = r.intersection(cover)
                guard !c.isNull, c.width > 0, c.height > 0 else { return [r] }
                return [CGRect(x: r.minX, y: r.minY, width: r.width, height: c.minY - r.minY),
                        CGRect(x: r.minX, y: c.maxY, width: r.width, height: r.maxY - c.maxY),
                        CGRect(x: r.minX, y: c.minY, width: c.minX - r.minX, height: c.height),
                        CGRect(x: c.maxX, y: c.minY, width: r.maxX - c.maxX, height: c.height)].filter { $0.width > 0 && $0.height > 0 }
            }
        }
    }
}
