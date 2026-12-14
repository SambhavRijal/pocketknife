import AVFoundation
import Vision
import PocketknifeKit

/// Live camera feed + Vision QR detection. (`AVCaptureMetadataOutput` isn't available on macOS.)
/// Stops the camera as soon as a code is found.
final class QRScanner: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum ScannerError: LocalizedError {
        case noCamera
        case cannotUseCamera

        var errorDescription: String? {
            switch self {
            case .noCamera: "No camera found."
            case .cannotUseCamera: "The camera is busy or unavailable."
            }
        }
    }

    let session = AVCaptureSession()
    /// Called on the main thread with the code's text.
    var onCode: ((String) -> Void)?

    private let queue = DispatchQueue(label: "com.sambhavrijal.Pocketknife.qrscanner")
    private var configured = false
    /// Whether the selected camera is front-facing (frames arrive horizontally mirrored).
    private var isFrontCamera = false
    // Only touched on `queue`:
    private var paused = true
    private var lastAnalysis = Date.distantPast

    func configure() throws {
        guard !configured else { return }
        guard let device = Self.camera() else { throw ScannerError.noCamera }
        isFrontCamera = device.position == .front

        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)

        session.beginConfiguration()
        if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw ScannerError.cannotUseCamera
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        configured = true
    }

    /// Starts (or restarts) the camera and looks for a code.
    func resume() {
        queue.async {
            self.paused = false
            self.lastAnalysis = .distantPast
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    /// Turns the camera off.
    func stop() {
        queue.async {
            self.paused = true
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    private static func camera() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // Analyse ~6 frames a second; plenty for QR codes and light on the CPU.
        guard !paused, Date().timeIntervalSince(lastAnalysis) >= 0.15 else { return }
        lastAnalysis = Date()

        // Front cameras produce horizontally-mirrored frames. Tell Vision the real orientation
        // so it can find the QR finder patterns in the correct positions.
        let orientation: CGImagePropertyOrientation = isFrontCamera ? .leftMirrored : .up
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: orientation, options: [:])
        try? handler.perform([request])

        guard let payload = request.results?
            .compactMap({ $0.payloadStringValue })
            .first(where: { !$0.isEmpty })
        else { return }

        // Stop immediately on this queue — we're already on it, so no async dispatch needed.
        paused = true
        session.stopRunning()
        DispatchQueue.main.async {
            self.onCode?(payload)
        }
    }
}
