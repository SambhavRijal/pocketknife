import AppKit
import SwiftUI
import PocketknifeKit

// Floating windows used while recording. Pocketknife's own windows are left out of the
// capture, so none of these show up in the video.

/// Borderless, non-activating panel that floats above other apps on every Space.
@MainActor
private func makeFloatingPanel(ignoresMouse: Bool) -> NSPanel {
    let panel = NSPanel(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
    )
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .statusBar
    panel.ignoresMouseEvents = ignoresMouse
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.becomesKeyOnlyIfNeeded = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    return panel
}

// MARK: - Countdown

/// Big "3 · 2 · 1" in the middle of the screen being recorded. Click it to cancel.
@MainActor
final class RecordingCountdown {
    private var panel: NSPanel?

    func show(_ number: Int, on screen: NSScreen, onCancel: @escaping () -> Void) {
        let panel = panel ?? makeFloatingPanel(ignoresMouse: false)
        self.panel = panel
        panel.level = .screenSaver

        let hosting = FirstMouseHostingView(rootView: CountdownView(number: number, cancel: onCancel))
        let size = CGSize(width: 180, height: 200)
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        panel.setContentSize(size)
        panel.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2))
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

private struct CountdownView: View {
    let number: Int
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text("\(number)")
                .font(.system(size: 78, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .frame(width: 140, height: 140)
                .background(Circle().fill(Color.black.opacity(0.62)))
                .overlay(Circle().strokeBorder(Color.red.opacity(0.9), lineWidth: 3))
                .contentTransition(.numericText(countsDown: true))
            Text("Click to cancel")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.black.opacity(0.55)))
        }
        .frame(width: 180, height: 200)
        .contentShape(Rectangle())
        .onTapGesture(perform: cancel)
    }
}

// MARK: - Controls pill

/// "● 01:23  ■ Stop" — floats at the top of the recorded screen while recording; drag to move.
@MainActor
final class RecordingControls {
    private var panel: NSPanel?

    func show(on screen: NSScreen) {
        let panel = panel ?? makeFloatingPanel(ignoresMouse: false)
        self.panel = panel
        panel.isMovableByWindowBackground = true

        let hosting = FirstMouseHostingView(rootView: RecordingPillView())
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        panel.setContentSize(size)
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 10))
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

private struct RecordingPillView: View {
    private let recorder = ScreenRecorder.shared
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.red)
                .frame(width: 9, height: 9)
                .opacity(pulse ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }

            Text(recorder.elapsedText)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .frame(minWidth: 44, alignment: .leading)

            Button {
                recorder.stop()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .bold))
                    Text("Stop")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.red, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(PKPressStyle())
            .help("Stop recording")
        }
        .padding(.leading, 13)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
        .pkSurface(cornerRadius: 18, floating: true)
        .padding(10) // room for the shadow
        .shadow(color: .black.opacity(0.22), radius: 7, y: 2)
        .fixedSize()
    }
}

// MARK: - Region frame

/// Dashed outline around the region being recorded (just outside it, so it isn't captured).
@MainActor
final class RecordingRegionFrame {
    private var panel: NSPanel?

    /// `rect` is in global screen coordinates (bottom-left origin).
    func show(around rect: CGRect) {
        let panel = panel ?? makeFloatingPanel(ignoresMouse: true)
        self.panel = panel
        let frame = rect.insetBy(dx: -4, dy: -4)
        panel.setFrame(frame, display: false)
        let view = RegionFrameView(frame: CGRect(origin: .zero, size: frame.size))
        panel.contentView = view
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

private final class RegionFrameView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        path.lineWidth = 2
        path.setLineDash([6, 4], count: 2, phase: 0)
        NSColor.systemRed.withAlphaComponent(0.9).setStroke()
        path.stroke()
    }
}
