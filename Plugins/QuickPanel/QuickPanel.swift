import AppKit
import KeyboardShortcuts
import Observation
import SwiftUI
import PocketknifeKit

extension KeyboardShortcuts.Name {
    /// Opens the Quick Panel. Default ⌃⌘V.
    static let quickPanel = Self("quickPanel", default: KeyboardShortcuts.Shortcut(.v, modifiers: [.control, .command]))
}

/// A small floating palette of favourite actions that opens near the pointer.
///
/// Keyboard: arrows move, Return runs, 1–9 run directly, Esc (or a click elsewhere) closes.
/// The panel is non-activating, so the app you were in stays frontmost and tools like
/// Grab Text or Color Picker work on it.
///
/// Call `registerShortcut()` once at launch.
@Observable @MainActor
final class QuickPanel {
    static let shared = QuickPanel()

    static let maxFavorites = 12
    static let columns = 4
    static let defaultFavoriteIDs: [String] = [
        "tool.grabText", "tool.pinToScreen", "tool.colorPicker", "tool.screenRuler",
        "tool.scanQR", "tool.keepAwake", "scratchpad", "cleanURL",
    ]

    /// Where "Edit favourites…" goes. Defaults to the Settings window; point it at the
    /// Quick Panel pane if Settings can open on a specific page.
    static var openSettings: @MainActor () -> Void = {
        PocketknifeHost.openSettings(nil)
    }

    private static let favoritesKey = "quickPanel.favorites"

    /// Favourite item ids, in order. Ids that don't resolve (a disabled tool) are skipped when shown.
    var favoriteIDs: [String] {
        didSet { UserDefaults.standard.set(favoriteIDs, forKey: Self.favoritesKey) }
    }

    private(set) var isOpen = false
    /// The tile with the keyboard/pointer highlight.
    var highlightedIndex = 0

    /// The items on screen while open (snapshot taken when it opens).
    private(set) var presentedItems: [QuickPanelItem] = []

    @ObservationIgnored private var panel: QuickPanelWindow?
    @ObservationIgnored private var localMonitor: Any?
    @ObservationIgnored private var globalMonitor: Any?
    @ObservationIgnored private var shortcutRegistered = false

    private init() {
        if let saved = UserDefaults.standard.stringArray(forKey: Self.favoritesKey) {
            favoriteIDs = saved
        } else {
            favoriteIDs = Self.defaultFavoriteIDs
        }
    }

    // MARK: - Favourites

    /// Favourites that currently resolve to an item.
    var favoriteItems: [QuickPanelItem] {
        let all = QuickPanelRegistry.allItems
        return favoriteIDs.compactMap { id in all.first { $0.id == id } }
    }

    func isFavorite(_ id: String) -> Bool {
        favoriteIDs.contains(id)
    }

    func addFavorite(_ id: String) {
        guard !favoriteIDs.contains(id), favoriteIDs.count < Self.maxFavorites else { return }
        favoriteIDs.append(id)
    }

    func removeFavorite(_ id: String) {
        favoriteIDs.removeAll { $0 == id }
    }

    /// Moves a favourite up (negative) or down (positive) among the ones that resolve.
    func moveFavorite(_ id: String, by offset: Int) {
        let visible = favoriteItems.map(\.id)
        guard let position = visible.firstIndex(of: id) else { return }
        let targetPosition = position + offset
        guard visible.indices.contains(targetPosition),
              let from = favoriteIDs.firstIndex(of: id),
              let to = favoriteIDs.firstIndex(of: visible[targetPosition])
        else { return }
        var ids = favoriteIDs
        ids.swapAt(from, to)
        favoriteIDs = ids
    }

    func restoreDefaultFavorites() {
        favoriteIDs = Self.defaultFavoriteIDs
    }

    // MARK: - Shortcut

    /// Hooks up the global shortcut (default ⌃⌘V). Call once at launch.
    func registerShortcut() {
        guard !shortcutRegistered else { return }
        shortcutRegistered = true
        KeyboardShortcuts.onKeyDown(for: .quickPanel) {
            Task { @MainActor in QuickPanel.shared.toggle() }
        }
    }

    // MARK: - Showing

    func toggle() {
        if isOpen { close() } else { show() }
    }

    func show() {
        let items = favoriteItems
        guard !items.isEmpty else {
            Toast.shared.show("Quick Panel is empty", message: "Choose favourites in Pocketknife Settings.", symbol: "square.grid.2x2")
            return
        }
        presentedItems = items
        highlightedIndex = 0
        isOpen = true

        let panel = panel ?? QuickPanelWindow()
        self.panel = panel
        let hosting = FirstMouseHostingView(rootView: QuickPanelHUD().pkAccent())
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        panel.setFrame(Self.frame(for: size), display: false)

        // Still fading out from last time: carry on from there instead of blinking.
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        panel.makeKey() // non-activating: gets the keys without stealing focus from the frontmost app
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        installMonitors()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        removeMonitors()
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                if !QuickPanel.shared.isOpen {
                    panel.orderOut(nil)
                    panel.contentView = nil
                }
            }
        }
    }

    /// Runs the item at `index` of the open panel.
    func run(at index: Int) {
        guard presentedItems.indices.contains(index) else { return }
        run(presentedItems[index])
    }

    /// Closes the panel, then runs `item` once it has faded (so screen captures don't catch it).
    func run(_ item: QuickPanelItem) {
        close()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            item.action()
        }
    }

    /// Centred horizontally on the pointer, just below it, kept on the pointer's screen.
    private static func frame(for size: NSSize) -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        var origin = NSPoint(x: mouse.x - size.width / 2, y: mouse.y - size.height - 8)
        if let visible = screen?.visibleFrame {
            if origin.y < visible.minY { origin.y = min(mouse.y + 8, visible.maxY - size.height) }
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
            origin.y = min(max(origin.y, visible.minY + 4), visible.maxY - size.height - 4)
        }
        return NSRect(origin: origin, size: size)
    }

    // MARK: - Keyboard and clicks

    private func installMonitors() {
        removeMonitors()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            let consumed = MainActor.assumeIsolated {
                QuickPanel.shared.handleLocal(event)
            }
            return consumed ? nil : event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { _ in
            MainActor.assumeIsolated {
                QuickPanel.shared.close()
            }
        }
    }

    private func removeMonitors() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
    }

    /// Returns true when the event was used.
    private func handleLocal(_ event: NSEvent) -> Bool {
        guard isOpen else { return false }

        if event.type != .keyDown {
            // A click in another of our windows closes the panel.
            if event.window !== panel { close() }
            return false
        }

        let count = presentedItems.count
        guard count > 0 else { close(); return true }
        let columns = Self.columns

        switch event.keyCode {
        case 53: // Esc
            close()
        case 36, 76: // Return, Enter
            run(at: highlightedIndex)
        case 123: // ←
            highlightedIndex = (highlightedIndex - 1 + count) % count
        case 124: // →
            highlightedIndex = (highlightedIndex + 1) % count
        case 125: // ↓
            let next = highlightedIndex + columns
            highlightedIndex = next < count ? next : highlightedIndex % columns
        case 126: // ↑
            let previous = highlightedIndex - columns
            if previous >= 0 {
                highlightedIndex = previous
            } else {
                // Wrap to the same column in the last row that has it.
                var index = highlightedIndex
                while index + columns < count { index += columns }
                highlightedIndex = index
            }
        case 48: // Tab / Shift-Tab
            let back = event.modifierFlags.contains(.shift)
            highlightedIndex = (highlightedIndex + (back ? count - 1 : 1)) % count
        default:
            if let characters = event.charactersIgnoringModifiers,
               let number = Int(characters), (1...9).contains(number) {
                run(at: number - 1)
            } else if event.modifierFlags.contains(.command) {
                return false
            }
            // Swallow other keys so they don't beep.
        }
        return true
    }
}

/// The borderless, non-activating window behind the Quick Panel.
final class QuickPanelWindow: NSPanel {
    convenience init() {
        self.init(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        worksWhenModal = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        MainActor.assumeIsolated {
            QuickPanel.shared.close()
        }
    }
}
