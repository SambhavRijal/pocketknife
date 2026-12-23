import AppKit
import KeyboardShortcuts
import PocketknifeKit

extension KeyboardShortcuts.Name {
    static let islandToggle = Self("island.toggle")
    static let islandShelf = Self("island.shelf")
    static let islandTimer = Self("island.timer")
    static let islandPlayPause = Self("island.playPause")
    static let islandDismiss = Self("island.dismiss")

    static let islandShortcuts: [Self] = [.islandToggle, .islandShelf, .islandTimer, .islandPlayPause, .islandDismiss]
}

/// Owns the island windows (one per display that shows it) and starts and stops every source
/// to match the settings. A source that's switched off is stopped, so it costs nothing.
@MainActor
final class IslandController {
    static let shared = IslandController()

    private(set) var isRunning = false
    private var windows: [CGDirectDisplayID: IslandWindowController] = [:]
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var outsideClickMonitor: Any?
    private var shortcutsRegistered = false
    private var fullScreenTask: Task<Void, Never>?
    private var rebuildTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var magnetMonitors: [Any] = []

    private var config: IslandConfig { IslandSettings.shared.config }

    private init() {}

    // MARK: - Sources

    struct Entry {
        let source: IslandSource
        let wanted: (IslandConfig) -> Bool
    }

    private(set) lazy var entries: [Entry] = [
        Entry(source: NowPlayingSource.shared) { $0[.nowPlaying].isOn },
        Entry(source: AudioHUDSource.shared) { $0[.volumeHUD].isOn },
        Entry(source: MediaKeyTap.shared) {
            ($0[.volumeHUD].isOn && $0.hud.replaceSystemHUD) || $0[.brightnessHUD].isOn
        },
        Entry(source: PowerSource.shared) { $0[.charging].isOn || $0[.lowBattery].isOn || $0.rest == .battery },
        Entry(source: BluetoothSource.shared) { $0[.bluetooth].isOn },
        Entry(source: PrivacySource.shared) { $0[.microphone].isOn || $0[.camera].isOn || $0.privacyDots },
        Entry(source: TimerSource.shared) { $0[.timer].isOn },
        Entry(source: CalendarSource.shared) { $0[.calendar].isOn },
        Entry(source: ShelfStore.shared) { $0[.shelf].isOn },
        Entry(source: DownloadsSource.shared) { $0[.download].isOn },
        Entry(source: RunawaySource.shared) { $0[.runaway].isOn },
        Entry(source: InboxSource.shared) { $0[.inbox].isOn },
        Entry(source: NotificationMirror.shared) { $0[.notification].isOn },
        Entry(source: LyricsSource.shared) { $0[.nowPlaying].isOn && $0.nowPlaying.lyrics },
        Entry(source: ClipboardSource.shared) { $0[.clipboard].isOn },
        Entry(source: ScreenshotSource.shared) { $0[.screenshot].isOn },
        Entry(source: WatchSource.shared) { $0[.watch].isOn },
        Entry(source: AgentsSource.shared) { $0[.agents].isOn },
        Entry(source: AskSource.shared) { $0.inbox.askInIsland },
    ]

    private func applySources() {
        let config = config
        for entry in entries {
            if isRunning, config.enabled, entry.wanted(config) {
                entry.source.start()
            } else {
                entry.source.stop()
            }
        }
    }

    /// Tries every wanted source again (after a permission was granted, say).
    func retrySources() {
        guard isRunning else { return }
        restartSources()
    }

    /// Stops and starts every running source, e.g. after the Mac wakes.
    private func restartSources() {
        for entry in entries { entry.source.stop() }
        applySources()
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        observeSystem()
        registerShortcuts()
        KeyboardShortcuts.enable(KeyboardShortcuts.Name.islandShortcuts)
        rebuildWindows()
        applySources()
        scheduleFullScreenCheck()
        startMagnet()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        fullScreenTask?.cancel()
        rebuildTask?.cancel()
        settleTask?.cancel()
        MenuBarSpace.shared.stop()
        removeOutsideClickMonitor()
        stopMagnet()
        KeyboardShortcuts.disable(KeyboardShortcuts.Name.islandShortcuts)
        for entry in entries { entry.source.stop() }
        IslandCenter.shared.removeAll()
        for window in windows.values { window.close() }
        windows = [:]
    }

    func settingsChanged(from old: IslandConfig) {
        guard isRunning else { return }
        let new = config
        for kind in ActivityKind.allCases where old[kind].isOn && !new[kind].isOn {
            IslandCenter.shared.end(kind: kind)
        }
        if !new.enabled { IslandCenter.shared.removeAll() }
        rebuildWindows()
        applySources()
        if new.clickOutsideCloses != old.clickOutsideCloses, IslandCenter.shared.isExpanded {
            didExpand()
        }
    }

    // MARK: - Windows

    /// The display the island opens on when a shortcut opens it.
    var defaultDisplayID: CGDirectDisplayID? {
        if let main = NSScreen.main?.displayID, windows[main] != nil { return main }
        if let builtIn = windows.keys.first(where: { CGDisplayIsBuiltin($0) != 0 }) { return builtIn }
        return windows.keys.first
    }

    private func targetScreens() -> [NSScreen] {
        let screens = NSScreen.screens
        switch config.displays {
        case .all:
            return screens
        case .builtIn:
            if let builtIn = screens.first(where: \.isBuiltIn) { return [builtIn] }
            return Array(screens.prefix(1)) // lid closed: the main display
        case .active:
            if let main = NSScreen.main { return [main] }
            return Array(screens.prefix(1))
        }
    }

    private func style(for screen: NSScreen) -> IslandStyle {
        screen.isBuiltIn ? config.builtInStyle : config.externalStyle
    }

    func rebuildWindows() {
        guard isRunning, config.enabled else {
            for window in windows.values { window.close() }
            windows = [:]
            MenuBarSpace.shared.stop()
            return
        }
        defer { refreshMenuBarSpace() }
        var keep = Set<CGDirectDisplayID>()
        for screen in targetScreens() {
            let style = style(for: screen)
            guard style != .off else { continue }
            let id = screen.displayID
            keep.insert(id)
            if let window = windows[id] {
                window.update(screen: screen, style: style)
            } else {
                windows[id] = IslandWindowController(screen: screen, style: style)
            }
        }
        for (id, window) in windows where !keep.contains(id) {
            window.close()
            windows[id] = nil
        }
        if case .expanded(let id) = IslandCenter.shared.state, windows[id] == nil {
            IslandCenter.shared.collapse()
        }
    }

    // MARK: - Menu bar space

    /// The menu bars to keep clear of. Empty when that's switched off, so nothing is measured.
    var menuBars: [MenuBarSpace.Bar] {
        guard isRunning, config.enabled, config.avoidMenuBarIcons else { return [] }
        return windows.values.filter { $0.model.style != .standAside }.map { window in
            let geometry = window.model.geometry
            return MenuBarSpace.Bar(id: window.displayID, bounds: CGDisplayBounds(window.displayID),
                                    notchMin: geometry.notchMidX - geometry.notchWidth / 2,
                                    notchMax: geometry.notchMidX + geometry.notchWidth / 2,
                                    height: geometry.barHeight)
        }
    }

    private func refreshMenuBarSpace(after delay: Double = 0) {
        guard !menuBars.isEmpty else { return MenuBarSpace.shared.stop() }
        MenuBarSpace.shared.refresh(after: delay)
    }

    /// A separate wait, so an app switch in the meantime doesn't cut it short.
    private func measureOnceSettled() {
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.refreshMenuBarSpace()
        }
    }

    /// Something is about to make the island bigger: check quickly whether an icon moved closer.
    func islandWillGrow() {
        guard !menuBars.isEmpty else { return }
        MenuBarSpace.shared.refreshIconsIfStale()
    }

    // MARK: - Magnet

    /// Watches the pointer near the top of each screen so the island can swell toward it.
    /// Only a distance is worked out per move, and the island redraws only when it crosses a step.
    private func startMagnet() {
        guard magnetMonitors.isEmpty else { return }
        let handler: (NSEvent) -> Void = { _ in
            MainActor.assumeIsolated { IslandController.shared.updatePull() }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: handler) {
            magnetMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { event in
            handler(event)
            return event
        }) {
            magnetMonitors.append(local)
        }
    }

    private func stopMagnet() {
        for monitor in magnetMonitors { NSEvent.removeMonitor(monitor) }
        magnetMonitors = []
        IslandCenter.shared.pull = [:]
    }

    private func updatePull() {
        guard config.magnetic, !IslandCenter.shared.isExpanded else {
            if !IslandCenter.shared.pull.isEmpty { IslandCenter.shared.pull = [:] }
            return
        }
        let pointer = NSEvent.mouseLocation
        var next: [CGDirectDisplayID: Double] = [:]
        for (id, window) in windows {
            let frame = window.model.geometry.screenFrame
            guard frame.contains(pointer) || abs(pointer.y - frame.maxY) < 2 else { continue }
            let anchor = CGPoint(x: window.model.geometry.notchMidX,
                                 y: frame.maxY - window.model.geometry.barHeight / 2)
            let distance = hypot(pointer.x - anchor.x, (pointer.y - anchor.y) * 1.6)
            let reach: Double = 190
            let value = max(0, 1 - distance / reach)
            let stepped = (value * 8).rounded() / 8
            guard stepped > 0 else { continue }
            // Aiming for an icon or a menu, not for the island: stay still.
            if IslandLayout(display: window.model).isPastFreeSpace(screenPoint: pointer) { continue }
            next[id] = stepped
        }
        if IslandCenter.shared.pull.isEmpty, !next.isEmpty { islandWillGrow() }
        if next != IslandCenter.shared.pull { IslandCenter.shared.pull = next }
    }

    /// Whether the island is drawn on this display.
    func hasWindow(on displayID: CGDirectDisplayID) -> Bool {
        windows[displayID] != nil
    }

    private func scheduleRebuild(after delay: Double = 0.25) {
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.rebuildWindows()
        }
    }

    // MARK: - System events

    private func observeSystem() {
        let app = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter

        func add(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler() }
            }
            observers.append((center, token))
        }

        add(app, NSApplication.didChangeScreenParametersNotification) { [weak self] in
            self?.scheduleRebuild()
        }
        // Rebuilding windows and sources on wake fixes the "hover stops working after sleep"
        // problem other notch apps have: tracking areas and listeners can go stale over sleep.
        add(workspace, NSWorkspace.didWakeNotification) { [weak self] in
            self?.scheduleRebuild(after: 1)
            self?.restartSources()
        }
        add(workspace, NSWorkspace.screensDidWakeNotification) { [weak self] in
            self?.scheduleRebuild(after: 0.5)
        }
        add(workspace, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in
            self?.scheduleFullScreenCheck()
            self?.refreshMenuBarSpace(after: 0.4)
        }
        // Apps add and remove their menu bar icons a moment after they start or quit.
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            add(workspace, name) { [weak self] in self?.measureOnceSettled() }
        }
        add(workspace, NSWorkspace.didActivateApplicationNotification) { [weak self] in
            guard let self else { return }
            self.scheduleFullScreenCheck()
            self.refreshMenuBarSpace(after: 0.3)
            if self.config.displays == .active { self.scheduleRebuild(after: 0.1) }
        }
    }

    // MARK: - Full screen

    private func scheduleFullScreenCheck() {
        fullScreenTask?.cancel()
        fullScreenTask = Task { [weak self] in
            // Let the Space switch animation finish first.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            let fullScreen = Self.fullScreenDisplays()
            for window in self.windows.values {
                let isFull = fullScreen.contains(window.displayID)
                if window.model.isFullScreen != isFull { window.model.isFullScreen = isFull }
            }
        }
    }

    /// Displays whose top normal window covers the whole display, whichever app owns it, or
    /// everything below the camera housing. Reads only window bounds, which needs no permission.
    private static func fullScreenDisplays() -> Set<CGDirectDisplayID> {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        // Front to back, normal windows only.
        let windows = info.compactMap { window -> CGRect? in
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  ((window[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: dict as CFDictionary)
        }
        var result = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens {
            let id = screen.displayID
            let bounds = CGDisplayBounds(id)
            // Helper windows can be tiny, so the top window is the first of a real size here.
            let top = windows.first { rect in
                bounds.contains(CGPoint(x: rect.midX, y: rect.midY)) && rect.width > 100 && rect.height > 100
            }
            guard let top else { continue }
            let housing = screen.safeAreaInsets.top
            let fillsWidth = abs(top.minX - bounds.minX) < 1 && abs(top.width - bounds.width) < 1
            let startsAtTop = abs(top.minY - bounds.minY) < 1
            // A zoomed window can also start right below the housing, but then the menu bar shows.
            let startsBelowHousing = housing > 0 && abs(top.minY - bounds.minY - housing) < 1
            guard fillsWidth, startsAtTop || startsBelowHousing, abs(top.maxY - bounds.maxY) < 1 else { continue }
            if startsBelowHousing, menuBarIsShowing(on: bounds, in: info) { continue }
            result.insert(id)
        }
        return result
    }

    /// Whether the display shows menu bar icons right now.
    private static func menuBarIsShowing(on bounds: CGRect, in info: [[String: Any]]) -> Bool {
        let level = Int(CGWindowLevelForKey(.statusWindow))
        return info.contains { window in
            guard (window[kCGWindowLayer as String] as? Int) == level,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary) else { return false }
            return rect.midX >= bounds.minX && rect.midX < bounds.maxX && abs(rect.minY - bounds.minY) < 12
        }
    }

    // MARK: - Open / close hooks

    func didExpand() {
        islandWillGrow()
        removeOutsideClickMonitor()
        guard config.clickOutsideCloses else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            MainActor.assumeIsolated { IslandCenter.shared.collapse() }
        }
    }

    func didCollapse() {
        removeOutsideClickMonitor()
    }

    private func removeOutsideClickMonitor() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }

    // MARK: - Shortcuts

    private func registerShortcuts() {
        guard !shortcutsRegistered else { return }
        shortcutsRegistered = true
        KeyboardShortcuts.onKeyDown(for: .islandToggle) {
            Task { @MainActor in IslandCenter.shared.toggleExpanded(engaged: true) }
        }
        KeyboardShortcuts.onKeyDown(for: .islandShelf) {
            Task { @MainActor in
                let center = IslandCenter.shared
                if center.isExpanded, center.currentPanel(in: center.availablePanels) == .shelf {
                    center.collapse()
                } else {
                    center.expand(panel: .shelf, engaged: true)
                }
            }
        }
        KeyboardShortcuts.onKeyDown(for: .islandTimer) {
            Task { @MainActor in TimerSource.shared.toggleQuickTimer() }
        }
        KeyboardShortcuts.onKeyDown(for: .islandPlayPause) {
            Task { @MainActor in NowPlayingSource.shared.playPause() }
        }
        KeyboardShortcuts.onKeyDown(for: .islandDismiss) {
            Task { @MainActor in IslandCenter.shared.dismissCurrent() }
        }
    }

    // MARK: - Settings support

    struct SourceInfo: Identifiable {
        let name: String
        let status: SourceStatus
        var id: String { name }
    }

    var sourceStatuses: [SourceInfo] {
        entries.map { SourceInfo(name: $0.source.name, status: $0.source.status) }
    }

    /// Total CPU seconds used by this process so far (Pocketknife and every loaded tool).
    static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return user + system
    }
}
