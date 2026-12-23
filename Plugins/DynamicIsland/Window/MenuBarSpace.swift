import AppKit
import ApplicationServices
import Observation

/// Measures how much of each menu bar is free beside the notch, so the island never covers an
/// app menu or a menu bar icon.
///
/// Icon positions come from the system's window list (their bounds need no permission). App menus
/// come from Accessibility, and only if it's already allowed. There's no timer: it measures when
/// the app, Space or displays change and just before the island grows, away from the main thread.
@Observable
@MainActor
final class MenuBarSpace {
    static let shared = MenuBarSpace()

    /// One display's menu bar. x is the same in AppKit and window-list coordinates; y isn't, so
    /// `bounds` uses the window list's (top-left origin at the main display).
    struct Bar: Equatable, Sendable {
        let id: CGDirectDisplayID
        let bounds: CGRect
        let notchMin: CGFloat
        let notchMax: CGFloat
        let height: CGFloat

        /// Whether something at the top of the screen belongs to this menu bar.
        func holds(_ rect: CGRect) -> Bool {
            rect.midX >= bounds.minX && rect.midX < bounds.maxX
                && rect.minY >= bounds.minY - 2 && rect.minY < bounds.minY + height
        }
    }

    private(set) var rooms: [CGDirectDisplayID: IslandMath.Room] = [:]

    @ObservationIgnored private var icons: [CGRect]?
    @ObservationIgnored private var menus: [CGRect]?
    @ObservationIgnored private var iconTask: Task<Void, Never>?
    @ObservationIgnored private var menuTask: Task<Void, Never>?
    @ObservationIgnored private var lastIconMeasure = Date.distantPast

    private init() {}

    /// Free space on one display; careful when it hasn't been measured yet.
    func room(on id: CGDirectDisplayID) -> IslandMath.Room {
        let unknown = IslandMath.unknownWing + IslandMath.iconGap
        return rooms[id] ?? IslandMath.Room(left: unknown, right: unknown)
    }

    /// Measures icons and app menus. The delay lets a newly active app draw its menus first.
    func refresh(after delay: Double = 0) {
        refreshIcons(after: delay)
        menuTask?.cancel()
        guard let app = NSWorkspace.shared.menuBarOwningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            // Asking Accessibility about our own menus could wait on ourselves.
            menus = nil
            recompute()
            return
        }
        let pid = app.processIdentifier
        menuTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { MenuBarSpace.appMenus(of: pid) }.value
            guard !Task.isCancelled, let self else { return }
            self.menus = found
            self.recompute()
        }
    }

    /// The cheap half, for just before the island grows. Skipped when it ran a moment ago.
    func refreshIconsIfStale() {
        guard Date().timeIntervalSince(lastIconMeasure) > 1 else { return }
        refreshIcons(after: 0)
    }

    func stop() {
        iconTask?.cancel()
        menuTask?.cancel()
        icons = nil
        menus = nil
        if !rooms.isEmpty { rooms = [:] }
        lastIconMeasure = .distantPast
    }

    private func refreshIcons(after delay: Double) {
        lastIconMeasure = Date()
        iconTask?.cancel()
        let bars = IslandController.shared.menuBars
        iconTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { MenuBarSpace.statusItems(in: bars) }.value
            guard !Task.isCancelled, let self else { return }
            // Nothing found usually means the bar is hidden right now: keep what was known.
            if !found.isEmpty { self.icons = found }
            self.recompute()
        }
    }

    private func recompute() {
        let bars = IslandController.shared.menuBars
        var next: [CGDirectDisplayID: IslandMath.Room] = [:]
        for bar in bars {
            next[bar.id] = Self.room(for: bar, among: bars, icons: icons ?? [], menus: menus ?? [])
        }
        if next != rooms { rooms = next }
    }

    // MARK: - Working it out

    private nonisolated static func room(for bar: Bar, among bars: [Bar], icons: [CGRect],
                                         menus: [CGRect]) -> IslandMath.Room {
        let start = bar.bounds.minX, end = bar.bounds.maxX
        var spans: [IslandMath.Span] = []

        // Icons, or the width they take on another display when this one's can't be seen.
        let ownIcons = icons.filter { bar.holds($0) }
        var knowsRight = true
        if !ownIcons.isEmpty {
            spans += ownIcons.map { IslandMath.Span(start: $0.minX, end: $0.maxX) }
        } else if let other = bars.first(where: { other in icons.contains { other.holds($0) } }) {
            let edge = icons.filter { other.holds($0) }.map(\.minX).min() ?? other.bounds.maxX
            spans.append(IslandMath.Span(start: end - (other.bounds.maxX - edge), end: end))
        } else {
            knowsRight = false
        }

        // App menus, or their total width when they're on another display.
        let ownMenus = menus.filter { bar.holds($0) }
        var knowsLeft = true
        if !ownMenus.isEmpty {
            spans += ownMenus.map { IslandMath.Span(start: $0.minX, end: $0.maxX) }
        } else if !menus.isEmpty {
            let total: CGFloat = menus.reduce(0) { $0 + $1.width }
            spans.append(IslandMath.Span(start: start, end: start + total))
        } else {
            knowsLeft = false
        }

        var room = IslandMath.room(notchMin: bar.notchMin, notchMax: bar.notchMax,
                                   displayMin: start, displayMax: end, obstacles: spans)
        // Beside a notch there's little space, so stay small when unsure. On a wide display
        // without one the centre is far from both ends: allow for 640 points of menus or icons.
        var careful = IslandMath.unknownWing + IslandMath.iconGap
        if bar.notchMax <= bar.notchMin { careful = max(careful, bar.bounds.width / 2 - 640) }
        if !knowsLeft { room.left = min(room.left, careful) }
        if !knowsRight { room.right = min(room.right, careful) }
        return room
    }

    // MARK: - Reading the system

    /// Bounds of every menu bar icon. They sit at the status window level whoever owns them (the
    /// app itself, or Control Center on newer systems). The island is at another level, and
    /// anything as tall as a menu or as wide as the bar isn't an icon.
    private nonisolated static func statusItems(in bars: [Bar]) -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        let level = Int(CGWindowLevelForKey(.statusWindow))
        return list.compactMap { window -> CGRect? in
            guard (window[kCGWindowLayer as String] as? Int) == level,
                  ((window[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  rect.width > 1, rect.height > 1,
                  let bar = bars.first(where: { $0.holds(rect) }),
                  rect.height <= bar.height + 8, rect.width < bar.bounds.width / 2
            else { return nil }
            return rect
        }
    }

    /// Frames of the front app's menu titles; nil when Accessibility isn't allowed or the app
    /// doesn't answer. Never asks for the permission.
    private nonisolated static func appMenus(of pid: pid_t) -> [CGRect]? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let bar = attribute(kAXMenuBarAttribute, of: app), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let items = attribute(kAXChildrenAttribute, of: bar as! AXUIElement) as? [AXUIElement]
        else { return nil }
        var frames: [CGRect] = []
        for item in items {
            AXUIElementSetMessagingTimeout(item, 0.25)
            guard let frame = Self.rect(of: item) else { return nil }
            if frame.width > 1 { frames.append(frame) }
        }
        return frames.isEmpty ? nil : frames
    }

    private nonisolated static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private nonisolated static func rect(of element: AXUIElement) -> CGRect? {
        guard let position = attribute(kAXPositionAttribute, of: element),
              CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(kAXSizeAttribute, of: element),
              CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }
}
