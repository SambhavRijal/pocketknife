import AppKit
import Observation
import SwiftUI

/// The borderless panel the island is drawn in. It's wider and taller than the island so the
/// shape can grow inside it without the window ever being resized while animating. Its empty
/// parts are fully transparent, and macOS passes clicks on transparent pixels through to
/// whatever is below (we never set `ignoresMouseEvents`, which would turn that off).
final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    /// Text fields showing in the island (Claude, Notes). Only then can it take the keyboard.
    var keyHolders = 0

    override var canBecomeKey: Bool { keyHolders > 0 }
    override var canBecomeMain: Bool { false }
}

/// Hosting view that takes the first click and reports trackpad swipes.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    var onScroll: ((NSEvent) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        if let onScroll { onScroll(event) } else { super.scrollWheel(with: event) }
    }
}

/// What the island on one display needs to draw itself.
@Observable
@MainActor
final class IslandDisplayModel {
    let displayID: CGDirectDisplayID
    var geometry: NotchGeometry
    var style: IslandStyle
    var isFullScreen = false

    init(displayID: CGDirectDisplayID, geometry: NotchGeometry, style: IslandStyle) {
        self.displayID = displayID
        self.geometry = geometry
        self.style = style
    }
}

/// One island window on one display.
@MainActor
final class IslandWindowController {
    /// The panel's size: room for the widest open island, its bubbles and its shadow.
    static let panelSize = CGSize(width: 760, height: 420)

    let model: IslandDisplayModel
    private let panel = IslandPanel()
    private var swipeAccumulator = CGSize.zero
    private var invertedSwipe = true

    var displayID: CGDirectDisplayID { model.displayID }

    init(screen: NSScreen, style: IslandStyle) {
        model = IslandDisplayModel(displayID: screen.displayID, geometry: .of(screen), style: style)
        let host = IslandHostingView(rootView: IslandRootView(display: model))
        host.onScroll = { [weak self] event in
            MainActor.assumeIsolated { self?.handleScroll(event) }
        }
        panel.contentView = host
        applySharing()
        layout()
        panel.orderFrontRegardless()
    }

    func update(screen: NSScreen, style: IslandStyle) {
        let geometry = NotchGeometry.of(screen)
        if model.geometry != geometry { model.geometry = geometry }
        if model.style != style { model.style = style }
        applySharing()
        layout()
        panel.orderFrontRegardless()
    }

    func applySharing() {
        panel.sharingType = IslandSettings.shared.config.hideFromCapture ? .none : .readOnly
    }

    private func layout() {
        let frame = model.geometry.screenFrame
        let size = Self.panelSize
        let origin = CGPoint(x: (frame.midX - size.width / 2).rounded(), y: frame.maxY - size.height)
        panel.setFrame(CGRect(origin: origin, size: size), display: false)
    }

    func close() {
        panel.orderOut(nil)
        panel.contentView = nil
    }

    /// Trackpad swipes over the island: up dismisses, sideways switches the main activity.
    private func handleScroll(_ event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        let config = IslandSettings.shared.config
        switch event.phase {
        case .began:
            swipeAccumulator = .zero
            invertedSwipe = event.isDirectionInvertedFromDevice
        case .changed:
            swipeAccumulator.width += event.scrollingDeltaX
            swipeAccumulator.height += event.scrollingDeltaY
        case .ended:
            let dx = swipeAccumulator.width, dy = swipeAccumulator.height
            let center = IslandCenter.shared
            // Which way the fingers moved, whatever the scrolling direction setting.
            let fingersDown = invertedSwipe ? dy > 0 : dy < 0
            if abs(dy) > abs(dx), abs(dy) > 30 {
                if fingersDown, !center.isExpanded {
                    center.expand(on: model.displayID)       // pull the island open
                } else if !fingersDown, config.swipeToDismiss {
                    center.dismissCurrent()                  // push it back up
                }
            } else if abs(dx) > 40 {
                let forward = invertedSwipe ? dx < 0 : dx > 0
                if !center.isExpanded, center.primary?.kind == .nowPlaying, NowPlayingSource.shared.track != nil {
                    forward ? NowPlayingSource.shared.next() : NowPlayingSource.shared.previous()
                } else if config.swipeToSwitch {
                    center.cyclePrimary(dx < 0 ? 1 : -1)
                }
            }
            swipeAccumulator = .zero
        default:
            break
        }
    }
}
