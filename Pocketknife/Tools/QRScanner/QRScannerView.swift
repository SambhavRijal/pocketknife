import AppKit
import AVFoundation
import Observation
import SwiftUI
import PocketknifeKit

@MainActor
enum QRScannerWindow {
    static let id = "qr-scanner"

    static func show(joinMode: Bool) {
        let model = QRScannerModel(joinMode: joinMode)
        ToolWindows.shared.show(
            id: id,
            title: joinMode ? "Join Wi-Fi via QR" : "Scan QR",
            content: QRScannerView(model: model),
            onClose: { model.stop() }
        )
    }
}

@Observable
@MainActor
final class QRScannerModel {
    enum State {
        case starting
        case scanning
        case failed(String)
        case found(QRPayload)
    }

    let joinMode: Bool
    let scanner = QRScanner()
    private(set) var state: State = .starting
    private(set) var cameraReady = false
    private(set) var isJoining = false
    private(set) var joinMessage: String?
    private(set) var joinSucceeded = false

    @ObservationIgnored private var started = false

    init(joinMode: Bool) {
        self.joinMode = joinMode
    }

    func start() {
        guard !started else { return }
        started = true
        scanner.onCode = { [weak self] code in
            self?.handle(code)
        }
        do {
            try scanner.configure()
            cameraReady = true
            state = .scanning
            scanner.resume()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func scanAgain() {
        joinMessage = nil
        joinSucceeded = false
        state = .scanning
        scanner.resume()
    }

    func stop() {
        scanner.stop()
    }

    private func handle(_ code: String) {
        let payload = QRPayload.parse(code)
        // In join mode, ignore non-Wi-Fi codes and keep scanning.
        if joinMode, case .wifi = payload {} else if joinMode {
            scanner.resume()
            return
        }
        state = .found(payload)
        NSSound(named: "Tink")?.play()
    }

    func join(ssid: String, password: String?) async {
        guard await Permissions.shared.ensure([.location], for: .joinWiFi) else { return }
        isJoining = true
        joinSucceeded = false
        joinMessage = "Joining “\(ssid)”…"
        do {
            try await WiFiService.join(ssid: ssid, password: password)
            if let password {
                // macOS saves the joined network's password; remember its stamp too.
                let stamp = await WiFiService.passwordStamp(for: ssid)
                WiFiPasswordCache.save(password, stamp: stamp, for: ssid)
            }
            joinSucceeded = true
            joinMessage = "Connected to “\(ssid)”."
            Toast.shared.show("Joined Wi-Fi", message: ssid, symbol: "wifi")
        } catch {
            joinMessage = "Couldn't join: \(error.localizedDescription)"
        }
        isJoining = false
    }

    func copy(_ string: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        Toast.shared.show("Copied \(label)", message: string, symbol: "doc.on.doc")
    }
}

struct QRScannerView: View {
    let model: QRScannerModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if model.cameraReady {
                    CameraPreview(session: model.scanner.session)
                }
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isFound ? Color.green : Color.white.opacity(0.8), style: StrokeStyle(lineWidth: 3, dash: [26, 10]))
                    .frame(width: 170, height: 170)
                if isFound {
                    Color.black.opacity(0.35)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.green)
                }
            }
            .frame(width: 380, height: 285)
            .clipped()

            result
                .padding(16)
                .frame(width: 380, alignment: .leading)
        }
        .onAppear { model.start() }
    }

    private var isFound: Bool {
        if case .found = model.state { return true }
        return false
    }

    @ViewBuilder
    private var result: some View {
        switch model.state {
        case .starting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Starting camera…").foregroundStyle(.secondary)
            }

        case .scanning:
            Label(
                model.joinMode ? "Hold a Wi-Fi QR code up to the camera." : "Hold a QR code up to the camera.",
                systemImage: "qrcode.viewfinder"
            )
            .foregroundStyle(.secondary)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Check System Settings ▸ Privacy & Security ▸ Camera.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .found(let payload):
            VStack(alignment: .leading, spacing: 10) {
                found(payload)
                HStack {
                    Text("Camera off: code found.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Scan Again") { model.scanAgain() }
                        .controlSize(.small)
                        .disabled(model.isJoining)
                }
            }
        }
    }

    @ViewBuilder
    private func found(_ payload: QRPayload) -> some View {
        switch payload {
        case .wifi(let ssid, let password, let security, let hidden):
            heading("Wi-Fi network found", symbol: "wifi")
            Text("\(ssid) · \(security.title)\(hidden ? " · hidden" : "")\(password == nil ? "" : " · password included")")
                .font(.callout)
                .textSelection(.enabled)
            HStack {
                if let password {
                    Button("Copy Password") { model.copy(password, label: "password") }
                }
                Spacer()
                Button {
                    Task { await model.join(ssid: ssid, password: password) }
                } label: {
                    if model.isJoining {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(model.joinSucceeded ? "Joined" : "Join Network")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isJoining || model.joinSucceeded)
            }
            if let message = model.joinMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(model.joinSucceeded ? Color.green : Color.secondary)
            }

        case .url(let url):
            heading("Link found", symbol: "link")
            Text(url.absoluteString)
                .font(.callout)
                .lineLimit(3)
                .textSelection(.enabled)
            HStack {
                Button("Copy") { model.copy(url.absoluteString, label: "link") }
                Spacer()
                Button("Open") { NSWorkspace.shared.open(url) }
                    .keyboardShortcut(.defaultAction)
            }

        case .text(let text):
            heading("Text found", symbol: "text.alignleft")
            ScrollView {
                Text(text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 110)
            HStack {
                Spacer()
                Button("Copy") { model.copy(text, label: "text") }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func heading(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.headline)
    }
}

/// Mirrored live preview of the capture session.
private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        view.layer = previewLayer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
