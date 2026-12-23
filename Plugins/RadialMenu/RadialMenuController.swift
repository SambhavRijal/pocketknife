import AppKit
import ApplicationServices
import CoreGraphics
import KeyboardShortcuts
import Observation
import SwiftUI
import PocketknifeKit

extension KeyboardShortcuts.Name {
    /// Hold to show the radial menu. No default, so it never clashes until you set one.
    static let radialMenu = Self("radialMenu")
}

/// Marks the clicks we re-post ourselves, so our own event tap lets them through.
private let radialSyntheticMarker: Int64 = 0x504B_5244 // "PKRD"

/// What the event tap callback hands to the controller (plain values only).
private struct RadialTapEvent {
    let type: CGEventType
    let button: Int
    let location: CGPoint
    let isSynthetic: Bool
}

/// A ring of actions that pops up around the cursor.
///
/// Opening it: hold an extra mouse button (middle by default) for `holdDelay`, or
/// hold a keyboard shortcut. A quick click of that mouse button still reaches the
/// app under the cursor: the tap holds the press back and re-posts it on release.
///
/// Picking: while holding, point at a wedge and let go to run it; let go in the
/// centre or far outside to cancel. If you let go right after the ring appears it
/// stays open, and you click an action instead. Esc closes it.
///
/// The mouse trigger uses a CGEventTap and needs Accessibility; the keyboard
/// trigger doesn't. Media-key actions post events, which also needs Accessibility.
@Observable
@MainActor
final class RadialMenuController {
    static let shared = RadialMenuController()

    static let minSlots = 4
    static let maxSlots = 8
    static let holdDelayRange: ClosedRange<Double> = 0.15...0.8

    private enum Keys {
        static let enabled = "radialMenu.enabled"
        static let trigger = "radialMenu.trigger"
        static let mouseButton = "radialMenu.mouseButton"
        static let holdDelay = "radialMenu.holdDelay"
        static let slots = "radialMenu.slots"
    }

    // MARK: - Settings (persisted)

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            if isEnabled { start() } else { stop() }
        }
    }

    var trigger: RadialTrigger {
        didSet {
            guard trigger != oldValue else { return }
            UserDefaults.standard.set(trigger.rawValue, forKey: Keys.trigger)
            restartIfRunning()
        }
    }

    var mouseButton: RadialMouseButton {
        didSet { UserDefaults.standard.set(mouseButton.rawValue, forKey: Keys.mouseButton) }
    }

    /// Seconds the mouse button must be held before the ring opens.
    var holdDelay: Double {
        didSet { UserDefaults.standard.set(holdDelay, forKey: Keys.holdDelay) }
    }

    /// 4–8 actions, clockwise from the top.
    var slots: [RadialSlot] {
        didSet {
            if let data = try? JSONEncoder().encode(slots) {
                UserDefaults.standard.set(data, forKey: Keys.slots)
            }
        }
    }

    // MARK: - Live state (for Settings and the overlay)

    /// `start()` was called and the menu is listening for its trigger.
    private(set) var isRunning = false
    /// The mouse trigger couldn't start because Accessibility isn't granted.
    /// Settings shows a "Grant Accessibility" button while this is true.
    private(set) var needsAccessibility = false
    private(set) var isOpen = false
    /// The slot under the pointer while the ring is open.
    private(set) var highlightedIndex: Int?
    /// The label sits above the ring near the bottom of the screen.
    private(set) var labelIsAbove = false

    // MARK: - Internals

    private enum Phase: Equatable {
        enum Source: Equatable { case mouse, keyboard }
        case idle
        /// Mouse button down, waiting for the hold delay.
        case pending
        /// Button moved before the delay: a normal drag we pass through.
        case passthrough
        /// Ring open while the trigger is still held.
        case holding(Source)
        /// Ring open after a quick release; waits for a click.
        case clickMode
    }

    @ObservationIgnored private var phase: Phase = .idle
    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var tapSource: CFRunLoopSource?
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    @ObservationIgnored private var accessibilityRetry: Task<Void, Never>?
    @ObservationIgnored private var pendingDownLocation: CGPoint = .zero
    /// Swallow the trigger button's next mouse-up (its down was used by us).
    @ObservationIgnored private var swallowTriggerUp = false
    @ObservationIgnored private var shortcutHandlersRegistered = false

    @ObservationIgnored private var panel: RadialMenuPanel?
    @ObservationIgnored private var presentedSlots: [RadialSlot] = []
    /// Ring centre in Cocoa screen coordinates (y up).
    @ObservationIgnored private var center: CGPoint = .zero
    @ObservationIgnored private var openedAt = Date.distantPast
    @ObservationIgnored private var trackingTimer: Timer?
    @ObservationIgnored private var localMonitor: Any?
    @ObservationIgnored private var globalMonitor: Any?

    /// Letting go within this long after the ring appears (in the centre) keeps it open for clicking.
    private let clickModeWindow: TimeInterval = 0.35
    /// Moving the held button further than this before the delay means it's a drag, not a menu.
    private let dragThreshold: CGFloat = 6

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: Keys.enabled)
        trigger = defaults.string(forKey: Keys.trigger).flatMap(RadialTrigger.init(rawValue:)) ?? .mouseButton
        mouseButton = RadialMouseButton(rawValue: defaults.integer(forKey: Keys.mouseButton)) ?? .middle
        let savedDelay = defaults.double(forKey: Keys.holdDelay)
        holdDelay = savedDelay > 0 ? min(max(savedDelay, Self.holdDelayRange.lowerBound), Self.holdDelayRange.upperBound) : 0.25
        if let data = defaults.data(forKey: Keys.slots),
           let saved = try? JSONDecoder().decode([RadialSlot].self, from: data),
           saved.count >= Self.minSlots {
            slots = Array(saved.prefix(Self.maxSlots))
        } else {
            slots = RadialSlot.defaults
        }
    }

    // MARK: - Starting and stopping

    /// Starts listening for the trigger. Call at launch; does nothing unless `isEnabled`.
    func start() {
        guard isEnabled else { return }
        isRunning = true
        registerShortcutHandlers()

        switch trigger {
        case .keyboardShortcut:
            removeTap()
            stopAccessibilityRetry()
            needsAccessibility = false
            KeyboardShortcuts.enable(.radialMenu)

        case .mouseButton:
            KeyboardShortcuts.disable(.radialMenu)
            if installTap() {
                needsAccessibility = false
                stopAccessibilityRetry()
            } else {
                needsAccessibility = true
                startAccessibilityRetry()
            }
        }
    }

    /// Stops listening and closes the ring if it's open.
    func stop() {
        close()
        isRunning = false
        needsAccessibility = false
        removeTap()
        stopAccessibilityRetry()
        if shortcutHandlersRegistered {
            KeyboardShortcuts.disable(.radialMenu)
        }
    }

    /// Settings calls this while visible; picks up Accessibility as soon as it's granted.
    func refreshAccessibility() {
        guard isRunning, trigger == .mouseButton, tap == nil, AXIsProcessTrusted() else { return }
        start()
    }

    /// Keeps the global shortcut registered only while it's the active trigger
    /// (the recorder registers a newly recorded shortcut on its own).
    func syncShortcutRegistration() {
        guard shortcutHandlersRegistered else { return }
        if isRunning && trigger == .keyboardShortcut {
            KeyboardShortcuts.enable(.radialMenu)
        } else {
            KeyboardShortcuts.disable(.radialMenu)
        }
    }

    private func restartIfRunning() {
        guard isRunning else { return }
        close()
        removeTap()
        start()
    }

    private func startAccessibilityRetry() {
        guard accessibilityRetry == nil else { return }
        accessibilityRetry = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                if AXIsProcessTrusted() {
                    self.accessibilityRetry = nil
                    self.refreshAccessibility()
                    return
                }
            }
        }
    }

    private func stopAccessibilityRetry() {
        accessibilityRetry?.cancel()
        accessibilityRetry = nil
    }

    // MARK: - Keyboard trigger

    private func registerShortcutHandlers() {
        guard !shortcutHandlersRegistered else { return }
        shortcutHandlersRegistered = true
        KeyboardShortcuts.onKeyDown(for: .radialMenu) {
            Task { @MainActor in RadialMenuController.shared.shortcutPressed() }
        }
        KeyboardShortcuts.onKeyUp(for: .radialMenu) {
            Task { @MainActor in RadialMenuController.shared.shortcutReleased() }
        }
    }

    private func shortcutPressed() {
        guard isRunning, trigger == .keyboardShortcut else { return }
        switch phase {
        case .idle:
            phase = .holding(.keyboard)
            open()
        case .clickMode:
            close() // pressing again toggles it away
        default:
            break
        }
    }

    private func shortcutReleased() {
        guard phase == .holding(.keyboard) else { return }
        release()
    }

    // MARK: - Mouse trigger (event tap)

    private func installTap() -> Bool {
        if tap != nil { return true }
        guard AXIsProcessTrusted() else { return false }

        var mask: CGEventMask = 0
        for type in [CGEventType.otherMouseDown, .otherMouseUp, .otherMouseDragged] {
            mask |= CGEventMask(1) << CGEventMask(type.rawValue)
        }

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<RadialMenuController>.fromOpaque(userInfo).takeUnretainedValue()
            let info = RadialTapEvent(
                type: type,
                button: Int(event.getIntegerValueField(.mouseEventButtonNumber)),
                location: event.location,
                isSynthetic: event.getIntegerValueField(.eventSourceUserData) == radialSyntheticMarker
            )
            // The tap's run loop source is on the main run loop.
            let swallow = MainActor.assumeIsolated { controller.handleTap(info) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.tapSource = source
        return true
    }

    private func removeTap() {
        holdTask?.cancel()
        holdTask = nil
        if phase == .pending || phase == .passthrough { phase = .idle }
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let tapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes)
        }
        CFMachPortInvalidate(tap)
        self.tap = nil
        self.tapSource = nil
    }

    /// Returns `true` to swallow the event.
    private func handleTap(_ event: RadialTapEvent) -> Bool {
        switch event.type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns a slow tap off (or during secure input); turn it back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        default:
            break
        }

        guard !event.isSynthetic,
              isRunning, trigger == .mouseButton,
              event.button == mouseButton.rawValue else { return false }

        switch event.type {
        case .otherMouseDown:
            switch phase {
            case .idle:
                // A fresh press: forget any release we meant to swallow but never saw (e.g.
                // the tap was removed while the button was down), or this press's own release
                // would be eaten and the ring would open with the button already up.
                swallowTriggerUp = false
                phase = .pending
                pendingDownLocation = event.location
                scheduleHoldOpen()
                return true
            case .clickMode:
                pick(at: NSEvent.mouseLocation)
                swallowTriggerUp = true
                return true
            default:
                return true
            }

        case .otherMouseDragged:
            if phase == .pending, hypot(event.location.x - pendingDownLocation.x, event.location.y - pendingDownLocation.y) > dragThreshold {
                // A real drag (e.g. panning): hand the press back to the app and stay out of the way.
                holdTask?.cancel()
                holdTask = nil
                phase = .passthrough
                postMouse(.otherMouseDown, at: pendingDownLocation)
                return true // this drag would otherwise arrive before the re-posted press
            }
            return false

        case .otherMouseUp:
            if swallowTriggerUp {
                swallowTriggerUp = false
                return true
            }
            switch phase {
            case .pending:
                // A quick click: replay it so the app under the cursor still gets it.
                holdTask?.cancel()
                holdTask = nil
                phase = .idle
                postMouse(.otherMouseDown, at: pendingDownLocation)
                postMouse(.otherMouseUp, at: event.location)
                return true
            case .passthrough:
                phase = .idle
                return false
            case .holding(.mouse):
                release()
                return true
            case .clickMode:
                return true
            default:
                return false
            }

        default:
            return false
        }
    }

    private func scheduleHoldOpen() {
        holdTask?.cancel()
        let delay = holdDelay
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.phase == .pending else { return }
            self.holdTask = nil
            self.phase = .holding(.mouse)
            self.open()
        }
    }

    /// Re-posts a press/release of the trigger button, marked so our tap ignores it.
    private func postMouse(_ type: CGEventType, at point: CGPoint) {
        let button = CGMouseButton(rawValue: UInt32(mouseButton.rawValue)) ?? .center
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(mouseButton.rawValue))
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.setIntegerValueField(.eventSourceUserData, value: radialSyntheticMarker)
        event.post(tap: .cgSessionEventTap)
    }

    // MARK: - Showing the ring

    private func open() {
        guard !isOpen else { return }
        presentedSlots = slots
        place(at: NSEvent.mouseLocation)
        openedAt = Date()
        highlightedIndex = nil
        isOpen = true

        let panel = panel ?? RadialMenuPanel()
        self.panel = panel
        let size = RadialGeometry.panelSize
        let hosting = FirstMouseHostingView(rootView: RadialMenuOverlayView(slots: presentedSlots, controller: self))
        hosting.frame = NSRect(x: 0, y: 0, width: size, height: size)
        panel.contentView = hosting
        panel.setFrame(NSRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size), display: false)
        // Through the animator, so a fade-out still running from the last ring can't win.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.orderFrontRegardless()
        panel.makeKey() // non-activating: gets Esc without pulling focus from the frontmost app

        startTracking()
        installMonitors()
    }

    /// Centres the ring on the pointer. Near an edge the whole ring moves just inside the screen
    /// and brings the pointer along, so the pointer always starts in the middle: what's drawn and
    /// what a flick or click picks are the same everywhere.
    private func place(at mouse: CGPoint) {
        center = mouse
        labelIsAbove = false
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        // Up to the menu bar (where the notch and the Dynamic Island are), but over the Dock.
        var area = screen.frame
        area.size.height = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top) - area.minY
        center = RadialGeometry.center(for: mouse, in: area)
        labelIsAbove = RadialGeometry.labelGoesAbove(center: center, in: area)

        guard hypot(center.x - mouse.x, center.y - mouse.y) > 0.5, let primary = NSScreen.screens.first else { return }
        // Quartz counts from the top of the primary display.
        CGWarpMouseCursorPosition(CGPoint(x: center.x, y: primary.frame.maxY - center.y))
        // Without this the mouse feels stuck for a quarter of a second after the move.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Closes the ring without running anything.
    func close() {
        holdTask?.cancel()
        holdTask = nil
        if phase == .holding(.mouse) {
            swallowTriggerUp = true // the button is still down; eat its release
        }
        phase = .idle
        guard isOpen else { return }
        isOpen = false // the picked action stays lit while the ring fades
        stopTracking()
        removeMonitors()

        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                if !RadialMenuController.shared.isOpen {
                    panel.orderOut(nil)
                    panel.contentView = nil
                }
            }
        }
    }

    /// The trigger was let go while the ring was open.
    private func release() {
        updateHighlight()
        if let index = highlightedIndex, presentedSlots.indices.contains(index) {
            phase = .idle
            choose(presentedSlots[index])
        } else if Date().timeIntervalSince(openedAt) < clickModeWindow {
            phase = .clickMode
        } else {
            phase = .idle
            close()
        }
    }

    /// A click while in click mode: runs the wedge under `point`, or cancels.
    private func pick(at point: CGPoint) {
        if let index = slotIndex(at: point), presentedSlots.indices.contains(index) {
            phase = .idle
            choose(presentedSlots[index])
        } else {
            close()
        }
    }

    private func choose(_ slot: RadialSlot) {
        close()
        // Let the ring fade first so screen-capture tools don't catch it.
        Task {
            try? await Task.sleep(for: .milliseconds(140))
            RadialActionRunner.run(slot)
        }
    }

    private func slotIndex(at point: CGPoint) -> Int? {
        RadialGeometry.index(dx: point.x - center.x, dy: center.y - point.y, count: presentedSlots.count)
    }

    // MARK: - Tracking the pointer

    private func startTracking() {
        stopTracking()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            MainActor.assumeIsolated {
                RadialMenuController.shared.updateHighlight()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        trackingTimer = timer
    }

    private func stopTracking() {
        trackingTimer?.invalidate()
        trackingTimer = nil
    }

    private func updateHighlight() {
        guard isOpen else { return }
        let index = slotIndex(at: NSEvent.mouseLocation)
        guard index != highlightedIndex else { return }
        highlightedIndex = index
        if index != nil {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    private func installMonitors() {
        removeMonitors()
        // Events aimed at the ring's own window.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            let type = event.type
            let keyCode = event.keyCode
            let consumed = MainActor.assumeIsolated {
                RadialMenuController.shared.handleLocal(type: type, keyCode: keyCode)
            }
            return consumed ? nil : event
        }
        // Clicks anywhere else close it; Esc too when Accessibility allows global key monitoring.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            let type = event.type
            let keyCode = event.keyCode
            MainActor.assumeIsolated {
                RadialMenuController.shared.handleGlobal(type: type, keyCode: keyCode)
            }
        }
    }

    private func removeMonitors() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
    }

    private func handleLocal(type: NSEvent.EventType, keyCode: UInt16) -> Bool {
        guard isOpen else { return false }
        switch type {
        case .keyDown:
            if keyCode == 53 { close() } // Esc
            return true
        case .leftMouseDown:
            if phase == .clickMode {
                pick(at: NSEvent.mouseLocation)
            }
            return true
        case .rightMouseDown:
            close()
            return true
        default:
            return false
        }
    }

    private func handleGlobal(type: NSEvent.EventType, keyCode: UInt16) {
        guard isOpen else { return }
        switch type {
        case .keyDown:
            if keyCode == 53 { close() }
        case .leftMouseDown, .rightMouseDown:
            close()
        default:
            break
        }
    }
}

/// Borderless, non-activating panel for the ring: shows on every Space and over
/// full-screen apps, and can take Esc without activating Pocketknife.
final class RadialMenuPanel: NSPanel {
    convenience init() {
        self.init(
            contentRect: NSRect(x: 0, y: 0, width: RadialGeometry.panelSize, height: RadialGeometry.panelSize),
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
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// macOS pushes a window that reaches into the menu bar down below it. That moved the ring
    /// away from the pointer while clicks were still measured from the pointer.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
