import AppKit
@preconcurrency import AVFoundation
import PocketknifeKit

/// Camera Mirror: a quick, mirrored camera preview that drops down under the menu bar,
/// like a pocket mirror before a call. Click anywhere else or press Esc to close; the
/// camera turns off as soon as it closes.
@MainActor
final class CameraMirror: NSObject, NSWindowDelegate {
    static let shared = CameraMirror()

    private static let size = NSSize(width: 360, height: 270)

    private var panel: MirrorPanel?
    private var session: AVCaptureSession?
    private let queue = DispatchQueue(label: "com.sambhavrijal.Pocketknife.camera-mirror")

    var isOpen: Bool { panel != nil }

    private override init() {}

    /// `anchor`: the popover's frame when opened from the menu, so the mirror drops down
    /// from the same spot. `nil` (hotkey): top-right of the screen under the mouse.
    func toggle(anchor: NSRect?) {
        isOpen ? close() : open(anchor: anchor)
    }

    func open(anchor: NSRect?) {
        guard panel == nil else { return }

        guard let device = Self.camera() else {
            Toast.shared.show("No camera found", symbol: "video.slash")
            return
        }

        let session = AVCaptureSession()
        do {
            let input = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                Toast.shared.show("The camera is busy", message: "Another app may be using it.", symbol: "video.slash")
                return
            }
            session.addInput(input)
            session.commitConfiguration()
        } catch {
            Toast.shared.show("Couldn't open the camera", message: error.localizedDescription, symbol: "video.slash")
            return
        }

        let panel = MirrorPanel(
            contentRect: NSRect(origin: origin(for: anchor), size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self

        let view = NSView(frame: NSRect(origin: .zero, size: Self.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.cornerRadius = 16
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.15).cgColor

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        view.layer?.addSublayer(preview)
        panel.contentView = view

        self.panel = panel
        self.session = session

        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        queue.async { session.startRunning() }
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        panel.delegate = nil
        panel.orderOut(nil)
        let session = session
        self.session = nil
        queue.async { session?.stopRunning() }
    }

    // Clicking anywhere else closes the mirror (and turns the camera off).
    func windowDidResignKey(_ notification: Notification) {
        close()
    }

    private func origin(for anchor: NSRect?) -> NSPoint {
        let size = Self.size
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(anchor.map { NSPoint(x: $0.midX, y: $0.midY) } ?? mouse) }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var origin: NSPoint
        if let anchor {
            origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.maxY - size.height)
        } else {
            origin = NSPoint(x: visible.maxX - size.width - 12, y: visible.maxY - size.height - 8)
        }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height)
        return origin
    }

    private static func camera() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
    }
}

private final class MirrorPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        CameraMirror.shared.close()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            CameraMirror.shared.close()
        } else {
            super.keyDown(with: event)
        }
    }
}
