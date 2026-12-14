import AppKit
import ApplicationServices
import SwiftUI
import PocketknifeKit

/// Watches global mouse drags; when another app's window is being dragged and the pointer
/// touches a screen edge, shows a preview of the target area and snaps the window on release.
///
/// Left/right edge = half, top edge = maximize, corners = quarters.
@MainActor
final class WLEdgeSnapper {
    private var monitor: Any?

    // State for the current mouse press.
    private var mouseDownPoint: CGPoint?          // Cocoa coordinates
    private var hasLookedUpWindow = false
    private var window: WLWindow?
    private var startFrame: CGRect?               // AX coordinates
    private var isMovingWindow = false
    private var zone: WindowLayout?
    private var zoneScreen: NSScreen?
    private var lastPoll = Date.distantPast

    private let preview = WLSnapPreview()
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    /// Pointer distance (pt) from an edge that counts as touching it.
    private static let edgeTolerance: CGFloat = 4
    /// Size (pt) of the corner areas along each edge.
    private static let cornerSize: CGFloat = 80

    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard monitor == nil else { return }
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
                let type = event.type
                // Global monitors are called on the main thread.
                MainActor.assumeIsolated {
                    self?.handle(type)
                }
            }
        } else {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
            preview.hide()
            reset()
        }
    }

    private func handle(_ type: NSEvent.EventType) {
        switch type {
        case .leftMouseDown:
            reset()
            mouseDownPoint = NSEvent.mouseLocation
        case .leftMouseDragged:
            dragged()
        case .leftMouseUp:
            released()
        default:
            break
        }
    }

    private func reset() {
        mouseDownPoint = nil
        hasLookedUpWindow = false
        window = nil
        startFrame = nil
        isMovingWindow = false
        zone = nil
        zoneScreen = nil
    }

    private func dragged() {
        guard let downPoint = mouseDownPoint else { return }

        if isMovingWindow {
            updateZone()
            return
        }

        // Throttle AX queries while we work out whether this drag moves a window.
        let now = Date()
        guard now.timeIntervalSince(lastPoll) > 1.0 / 30 else { return }
        lastPoll = now

        guard AXIsProcessTrusted() else {
            mouseDownPoint = nil
            return
        }

        if !hasLookedUpWindow {
            hasLookedUpWindow = true
            guard let hit = WLWindow.at(axPoint: WLCoordinates.flip(point: downPoint)),
                  hit.pid != ownPID,
                  !hit.isFullScreen,
                  let frame = hit.axFrame else {
                mouseDownPoint = nil // not a window drag; ignore the rest of this press
                return
            }
            window = hit
            startFrame = frame
            return
        }

        guard let window, let start = startFrame, let frame = window.axFrame else { return }
        let sameSize = abs(frame.width - start.width) < 1 && abs(frame.height - start.height) < 1
        guard sameSize else {
            mouseDownPoint = nil // a resize, not a move
            return
        }
        if abs(frame.minX - start.minX) > 3 || abs(frame.minY - start.minY) > 3 {
            isMovingWindow = true
            updateZone()
        }
    }

    private func released() {
        let layout = zone
        let screen = zoneScreen
        let target = window
        let wasMoving = isMovingWindow
        preview.hide()
        reset()

        guard wasMoving, let layout, let screen, let target else { return }
        Task {
            // Let the app finish its own drag before we move the window.
            try? await Task.sleep(for: .milliseconds(60))
            WindowLayoutManager.shared.apply(layout, to: target, on: screen)
        }
    }

    private func updateZone() {
        let point = NSEvent.mouseLocation
        guard let screen = WLScreens.screen(containing: point) else {
            setZone(nil, on: nil)
            return
        }
        setZone(Self.zone(for: point, in: screen.frame), on: screen)
    }

    private func setZone(_ layout: WindowLayout?, on screen: NSScreen?) {
        guard layout != zone || screen != zoneScreen else { return }
        zone = layout
        zoneScreen = screen
        guard let layout, let screen else {
            preview.hide()
            return
        }
        let current = window?.frame ?? screen.visibleFrame
        guard let frame = WindowLayoutManager.shared.targetFrame(for: layout, current: current, screen: screen) else {
            preview.hide()
            return
        }
        preview.show(frame)
    }

    /// Which layout an edge/corner touch at `point` (Cocoa) on a display with `frame` means.
    static func zone(for point: CGPoint, in frame: CGRect) -> WindowLayout? {
        let edge = edgeTolerance
        let corner = cornerSize
        let left = point.x <= frame.minX + edge
        let right = point.x >= frame.maxX - 1 - edge
        let top = point.y >= frame.maxY - 1 - edge
        let bottom = point.y <= frame.minY + edge
        let nearTop = point.y >= frame.maxY - corner
        let nearBottom = point.y <= frame.minY + corner
        let nearLeft = point.x <= frame.minX + corner
        let nearRight = point.x >= frame.maxX - corner

        if left { return nearTop ? .topLeft : (nearBottom ? .bottomLeft : .leftHalf) }
        if right { return nearTop ? .topRight : (nearBottom ? .bottomRight : .rightHalf) }
        if top { return nearLeft ? .topLeft : (nearRight ? .topRight : .maximize) }
        if bottom {
            if nearLeft { return .bottomLeft }
            if nearRight { return .bottomRight }
        }
        return nil
    }
}

/// The translucent rounded rectangle showing where a window will snap.
@MainActor
final class WLSnapPreview {
    private var panel: NSPanel?

    func show(_ frame: CGRect) {
        let panel = panel ?? makePanel()
        self.panel = panel

        if panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let hosting = NSHostingView(rootView: WLSnapPreviewView())
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        return panel
    }
}

private struct WLSnapPreviewView: View {
    var body: some View {
        let accent = Appearance.shared.accentColor
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        shape
            .fill(.ultraThinMaterial)
            .overlay(shape.fill(accent.opacity(0.18)))
            .overlay(shape.strokeBorder(accent.opacity(0.85), lineWidth: 2))
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
