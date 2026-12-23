import AppKit
import Observation
import SwiftUI
import PocketknifeKit

/// Helpers for the menu bar panel. Kept as the entry point the tools already call.
@MainActor
enum MenuBarPopover {
    /// Where the panel was when it was last dismissed (Camera Mirror drops down from there).
    static var lastFrame: NSRect? { MenuBarController.shared.lastFrame }

    /// Closes the panel, e.g. before a tool takes over the screen.
    static func dismiss() {
        MenuBarController.shared.close(fades: false)
    }
}

/// The menu bar icon and its panel.
///
/// This replaces SwiftUI's `MenuBarExtra`, whose window closes as soon as it stops being the
/// key window: any alert ("Delete this note?"), sticky note or other Pocketknife window made the
/// whole menu disappear. This panel only closes when the user clicks the icon again, clicks
/// outside Pocketknife, presses Esc, switches to another app, or a tool dismisses it.
@MainActor
final class MenuBarController: NSObject {
    static let shared = MenuBarController()

    private var statusItem: NSStatusItem?
    private var panel: MenuBarPanel?
    private var hostingView: NSHostingView<AnyView>?
    private let presence = MenuPresence()
    /// The SwiftUI content's own size, as last measured.
    private var contentSize: CGSize?
    private var anchor: (icon: NSRect, visible: NSRect)?
    private var globalClickMonitor: Any?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private(set) var lastFrame: NSRect?
    /// When the panel last closed because of a click elsewhere or the app losing focus.
    /// A click on the icon can trigger that too, just before the icon's own action runs.
    private var lastAutoClose = Date.distantPast

    private static let cornerRadius: CGFloat = 12
    private static let gapBelowMenuBar: CGFloat = 5

    private override init() {}

    /// On screen and in use; false as soon as it starts to fade out.
    private(set) var isShown = false

    private static let autosaveName = "PocketknifeMain"

    func start() {
        guard statusItem == nil else { return }
        placeNextToPinsIfNew()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.autosaveName
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        statusItem = item
        trackLabel()
    }

    /// A status item with no saved position appears at the far left of the menu bar extras,
    /// where menu bar managers (Hidden Bar, Ice…) tuck it away. So the first time, place it
    /// right after Pocketknife's pins, so the pins sit to its left and other apps' icons to its
    /// right. Positions count from the right edge of the screen, so that's just under the
    /// smallest pin position. After that macOS remembers wherever the user ⌘-drags it.
    private func placeNextToPinsIfNew() {
        let defaults = UserDefaults.standard
        let prefix = "NSStatusItem Preferred Position "
        let ownKey = prefix + Self.autosaveName
        // Bump to move every existing install once (v3: right after the pins).
        let placementVersion = 3
        let versionKey = "menuBar.placementVersion"
        let placedBefore = defaults.integer(forKey: versionKey) >= placementVersion
        guard !placedBefore || defaults.object(forKey: ownKey) == nil else { return }

        let pinPositions = defaults.dictionaryRepresentation()
            .filter { $0.key.hasPrefix(prefix + "pocketknife.pin.") }
            .compactMap { ($0.value as? NSNumber)?.doubleValue }
        if let innermost = pinPositions.min() {
            defaults.set(max(innermost - 1, 1), forKey: ownKey)
        } else {
            defaults.removeObject(forKey: ownKey)
        }
        defaults.set(placementVersion, forKey: versionKey)
    }

    // MARK: - Icon

    /// Re-applies the icon whenever the observed state (toggles, recording) changes.
    private func trackLabel() {
        withObservationTracking {
            applyLabel()
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackLabel() }
        }
    }

    private func applyLabel() {
        guard let button = statusItem?.button else { return }
        let recorder = ScreenRecorder.shared
        if recorder.isRecording {
            let image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: nil)
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            button.title = " " + recorder.elapsedText
            button.setAccessibilityLabel("Pocketknife, recording \(recorder.elapsedText)")
        } else {
            // Fall back to a symbol so the icon can never end up as an empty, zero-width item.
            let image = NSImage(named: AppState.shared.menuBarImage)
                ?? NSImage(systemSymbolName: "wrench.and.screwdriver", accessibilityDescription: "Pocketknife")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
            button.title = ""
            button.setAccessibilityLabel("Pocketknife")
        }
    }

    /// Height of the whole menu, as last measured.
    var contentHeight: CGFloat? { contentSize?.height }

    // MARK: - Showing and closing

    @objc private func statusItemClicked(_ sender: Any?) {
        if isOpen {
            close()
        } else if Date().timeIntervalSince(lastAutoClose) < 0.4 {
            // This same click already closed the panel (outside-click monitor or focus loss);
            // reopening it here would make the icon look like it can't close the menu.
        } else {
            show()
        }
    }

    func toggle() {
        isOpen ? close() : show()
    }

    /// Hiding Pocketknife takes the panel off screen without going through close().
    private var isOpen: Bool { isShown && panel?.isVisible == true }

    func show() {
        let panel = panel ?? makePanel()
        NSApp.activate()
        anchor = iconAnchor()
        resize()
        isShown = true
        panel.ignoresMouseEvents = false
        if !panel.isVisible {
            panel.alphaValue = 0
            presence.isIn = false
        }
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        DispatchQueue.main.async { [presence] in
            withAnimation(PKMotion.open) { presence.isIn = true } completion: { panel.invalidateShadow() }
        }
        statusItem?.button?.highlight(true)
        startMonitoring()
    }

    /// Tools close it without the fade, so a screenshot or recording never catches it.
    func close(fades: Bool = true) {
        guard let panel else { return }
        if !isShown {
            // Already fading out; a tool needs it gone now.
            if !fades { panel.orderOut(nil) }
            return
        }
        isShown = false
        lastFrame = panel.frame
        if fades, panel.isVisible {
            panel.ignoresMouseEvents = true
            withAnimation(PKMotion.close) { presence.isIn = false }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                panel.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    if self?.isShown == false { panel.orderOut(nil) }
                }
            }
        } else {
            panel.orderOut(nil)
        }
        statusItem?.button?.highlight(false)
        stopMonitoring()
    }

    private func makePanel() -> MenuBarPanel {
        let panel = MenuBarPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 400),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Above ordinary windows, below alerts (modal panels), so confirmations show on top.
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.animationBehavior = .none // it has its own, see show() and close()

        let radius = Self.cornerRadius
        let root = AnyView(
            MenuContentView()
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                }
                .modifier(MenuPresenceEffect(presence: presence))
                .fixedSize()
                .onGeometryChange(for: CGSize.self) { proxy in
                    CGSize(width: proxy.size.width.rounded(.up), height: proxy.size.height.rounded(.up))
                } action: { [weak self] size in
                    // Not from inside SwiftUI's layout pass.
                    DispatchQueue.main.async {
                        self?.contentSize = size
                        self?.resize()
                    }
                }
                // The window catches up a frame later; keep the top still meanwhile.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        )
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []

        // The hosting view sits inside a plain container so SwiftUI never resizes the window
        // itself (it would grow upwards from the bottom); we keep the top pinned under the icon.
        let container = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        container.wantsLayer = true
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container

        self.panel = panel
        self.hostingView = host
        return panel
    }

    /// Sizes the panel to its content, top edge just under the menu bar icon.
    private func resize() {
        guard let panel, let host = hostingView else { return }
        let size = contentSize ?? host.fittingSize
        guard size.width > 0, size.height > 0 else { return }

        let frame = frameBelowIcon(for: size)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    /// The icon's place and its screen's usable area. Read once each time the menu opens: the
    /// icon can move to another display's menu bar meanwhile, and the open menu must stay put.
    private func iconAnchor() -> (icon: NSRect, visible: NSRect)? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        return (icon, (window.screen ?? NSScreen.main)?.visibleFrame ?? icon)
    }

    private func frameBelowIcon(for size: NSSize) -> NSRect {
        guard let (iconRect, visible) = anchor ?? iconAnchor() else {
            let screen = NSScreen.main?.visibleFrame ?? .zero
            return NSRect(x: screen.maxX - size.width - 8, y: screen.maxY - size.height - Self.gapBelowMenuBar,
                          width: size.width, height: size.height)
        }
        var x = iconRect.minX
        x = min(x, visible.maxX - size.width - 8)
        x = max(x, visible.minX + 8)
        let top = min(iconRect.minY, visible.maxY) - Self.gapBelowMenuBar
        return NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
    }

    // MARK: - Dismissal

    private func startMonitoring() {
        stopMonitoring()
        // Clicks in other apps (or the desktop) close the panel. Clicks in Pocketknife's own
        // windows, alerts included, are local events and never reach this monitor.
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                // Clicks on our own icon are handled by its action (a toggle).
                guard let self, !self.mouseIsOverIcon() else { return }
                self.autoClose()
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, self.panel?.isKeyWindow == true else { return event }
            self.close()
            return nil
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.autoClose() }
        }
    }

    private func autoClose() {
        guard isShown else { return }
        close()
        lastAutoClose = Date()
    }

    private func mouseIsOverIcon() -> Bool {
        guard let button = statusItem?.button, let window = button.window else { return false }
        let iconRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return iconRect.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    private func stopMonitoring() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        globalClickMonitor = nil
        keyMonitor = nil
        resignObserver = nil
    }
}

/// Whether the menu is in or out, for the little settle as it opens.
@Observable
@MainActor
private final class MenuPresence {
    var isIn = false
}

private struct MenuPresenceEffect: ViewModifier {
    let presence: MenuPresence

    func body(content: Content) -> some View {
        content.scaleEffect(presence.isIn || PKMotion.reduceMotion ? 1 : 0.97, anchor: .top)
    }
}

/// A borderless panel that can take keyboard focus (search fields, text inputs).
final class MenuBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
