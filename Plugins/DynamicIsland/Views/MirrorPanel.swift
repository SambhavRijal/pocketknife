import AVFoundation
import SwiftUI

/// A mirror in the notch: check your hair before the call. The camera runs only while this
/// panel is showing and only once you've really clicked: brushing the notch never starts it.
/// macOS shows its green camera light the whole time.
struct MirrorPanel: View {
    var body: some View {
        Group {
            if IslandCenter.shared.isEngaged {
                mirror.transition(IslandTheme.swapTransition)
            } else {
                IslandEmptyState(title: "Mirror", detail: "The camera stays off until you start it.", symbol: "camera.fill",
                                 action: .init(title: "Start", symbol: "camera.fill") { IslandCenter.shared.engage() })
                    .transition(IslandTheme.swapTransition)
            }
        }
        .animation(IslandTheme.shift, value: IslandCenter.shared.isEngaged)
    }

    private var mirror: some View {
        CameraPreview()
            .frame(height: 236)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
            .overlay(alignment: .bottomLeading) {
                Label("Mirror", systemImage: "camera.fill")
                    .font(IslandTheme.font(.caption))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.black.opacity(0.45)))
                    .padding(10)
            }
    }
}

struct CameraPreview: NSViewRepresentable {
    func makeNSView(context: Context) -> PreviewView { PreviewView(frame: .zero) }
    func updateNSView(_ nsView: PreviewView, context: Context) {}
    static func dismantleNSView(_ nsView: PreviewView, coordinator: ()) { nsView.stop() }

    final class PreviewView: NSView {
        private let session: AVCaptureSession
        private let previewLayer: AVCaptureVideoPreviewLayer
        private let message = NSTextField(labelWithString: "")

        override init(frame frameRect: NSRect) {
            let session = AVCaptureSession()
            self.session = session
            previewLayer = AVCaptureVideoPreviewLayer(session: session)
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
            previewLayer.videoGravity = .resizeAspectFill
            layer?.addSublayer(previewLayer)
            message.textColor = .secondaryLabelColor
            message.alignment = .center
            message.font = .systemFont(ofSize: 12)
            addSubview(message)
            begin()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            previewLayer.frame = bounds
            CATransaction.commit()
            message.frame = bounds.insetBy(dx: 16, dy: bounds.height / 2 - 10)
        }

        private func begin() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                configure()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    DispatchQueue.main.async { [weak self] in
                        if granted { self?.configure() } else { self?.message.stringValue = "Camera access is off for Pocketknife." }
                    }
                }
            default:
                message.stringValue = "Allow Pocketknife in Privacy & Security ▸ Camera."
            }
        }

        private func configure() {
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                message.stringValue = "No camera found."
                return
            }
            session.beginConfiguration()
            session.sessionPreset = .high
            session.addInput(input)
            session.commitConfiguration()
            if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
            let session = session
            DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        }

        func stop() {
            let session = session
            DispatchQueue.global(qos: .utility).async { session.stopRunning() }
        }
    }
}
