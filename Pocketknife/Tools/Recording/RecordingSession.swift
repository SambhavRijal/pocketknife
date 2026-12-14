@preconcurrency import AVFoundation
import CoreMedia
import ScreenCaptureKit
import PocketknifeKit

/// One screen recording: an `SCStream` feeding an `AVAssetWriter` that writes a .mov with
/// up to three tracks — video, system audio, microphone (audio tracks kept separate).
///
/// All writer work happens on one serial queue: ScreenCaptureKit and the (macOS 14) microphone
/// capture session both deliver their sample buffers there, and `stop()` finishes on it too.
final class RecordingSession: NSObject, @unchecked Sendable {
    struct Options {
        var codec: RecordingCodec
        var frameRate: Int
        var systemAudio: Bool
        var microphone: Bool
    }

    enum SessionError: LocalizedError {
        case writerSetup
        case noFrames
        case writeFailed(Error?)

        var errorDescription: String? {
            switch self {
            case .writerSetup: "Couldn't create the video file."
            case .noFrames: "Nothing was recorded."
            case .writeFailed(let error): error?.localizedDescription ?? "Couldn't finish writing the video."
            }
        }
    }

    let url: URL
    /// Called (on the writer queue) when ScreenCaptureKit stops on its own, e.g. the window
    /// closed or the user stopped sharing from the system menu.
    var onStreamStopped: ((Error) -> Void)?

    private let queue = DispatchQueue(label: "Pocketknife.ScreenRecording", qos: .userInitiated)
    private var stream: SCStream!
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemAudioInput: AVAssetWriterInput?
    private let micInput: AVAssetWriterInput?
    /// On macOS 15+ the microphone comes through ScreenCaptureKit; before that, AVCaptureSession.
    private let micSession: AVCaptureSession?

    // Writer-queue state.
    private var sessionStart: CMTime?
    private var lastVideoBuffer: CMSampleBuffer?
    private var lastVideoTime: CMTime = .zero
    private var finished = false

    init(url: URL, filter: SCContentFilter, configuration: SCStreamConfiguration, pixelSize: CGSize, options: Options) throws {
        self.url = url

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        } catch {
            throw SessionError.writerSetup
        }
        self.writer = writer

        // Video
        let width = Int(pixelSize.width)
        let height = Int(pixelSize.height)
        let bitsPerPixel: Double = options.codec == .hevc ? 0.06 : 0.10
        let bitRate = min(max(Double(width * height * options.frameRate) * bitsPerPixel, 4_000_000), 80_000_000)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: Int(bitRate),
            AVVideoExpectedSourceFrameRateKey: options.frameRate,
            AVVideoMaxKeyFrameIntervalKey: options.frameRate * 2,
        ]
        if options.codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: options.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw SessionError.writerSetup }
        writer.add(videoInput)
        self.videoInput = videoInput

        // System audio
        var systemAudioInput: AVAssetWriterInput?
        if options.systemAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioSettings(channels: 2))
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                systemAudioInput = input
            }
        }
        self.systemAudioInput = systemAudioInput

        // Microphone
        var micInput: AVAssetWriterInput?
        var micSession: AVCaptureSession?
        if options.microphone {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioSettings(channels: 1))
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                micInput = input
            }
            if #available(macOS 15.0, *) {
                // ScreenCaptureKit delivers it (configuration.captureMicrophone, set by the caller).
            } else if micInput != nil {
                micSession = AVCaptureSession()
            }
        }
        self.micInput = micInput
        self.micSession = micSession

        super.init()

        stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try configureStream(options: options)

        if let micSession {
            try configureMicSession(micSession)
        }

        guard writer.startWriting() else {
            throw SessionError.writeFailed(writer.error)
        }
    }

    private static func audioSettings(channels: Int) -> [String: Any] {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVChannelLayoutKey: layoutData,
            AVEncoderBitRateKey: channels == 1 ? 96_000 : 160_000,
        ]
    }

    private func configureStream(options: Options) throws {
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if options.systemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        }
        if options.microphone, #available(macOS 15.0, *) {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        }
    }

    private func configureMicSession(_ session: AVCaptureSession) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard let device = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
    }

    // MARK: Start / stop

    func start() async throws {
        try await stream.startCapture()
        if let micSession {
            // startRunning blocks; keep it off the main thread.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    micSession.startRunning()
                    continuation.resume()
                }
            }
        }
    }

    /// Stops capturing and finishes the file. Returns its URL.
    func stop() async throws -> URL {
        try? await stream.stopCapture()
        if let micSession {
            // stopRunning blocks too (often for hundreds of ms); keep it off the main thread.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    micSession.stopRunning()
                    continuation.resume()
                }
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { self.finish(continuation) }
        }
    }

    /// Throws the recording away (e.g. cancelled during the countdown, before `start`).
    func discard() {
        queue.async {
            guard !self.finished else { return }
            self.finished = true
            self.writer.cancelWriting()
            try? FileManager.default.removeItem(at: self.url)
        }
    }

    private func finish(_ continuation: CheckedContinuation<URL, Error>) {
        guard !finished else {
            continuation.resume(throwing: SessionError.noFrames)
            return
        }
        finished = true

        guard sessionStart != nil, let lastVideoBuffer else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            continuation.resume(throwing: SessionError.noFrames)
            return
        }

        // A still screen sends no new frames, so repeat the last one at the stop time;
        // otherwise a quiet ending would be cut off.
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let end = CMTimeCompare(now, lastVideoTime) > 0 ? now : lastVideoTime
        if CMTimeCompare(end, lastVideoTime) > 0, videoInput.isReadyForMoreMediaData,
           let copy = Self.retimed(lastVideoBuffer, to: end) {
            videoInput.append(copy)
        }
        self.lastVideoBuffer = nil

        videoInput.markAsFinished()
        systemAudioInput?.markAsFinished()
        micInput?.markAsFinished()
        writer.endSession(atSourceTime: end)

        let writer = self.writer
        let url = self.url
        writer.finishWriting {
            if writer.status == .completed {
                continuation.resume(returning: url)
            } else {
                continuation.resume(throwing: SessionError.writeFailed(writer.error))
            }
        }
    }

    // MARK: Sample handling (writer queue)

    private func appendVideo(_ buffer: CMSampleBuffer) {
        guard !finished, writer.status == .writing, Self.isCompleteFrame(buffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard time.isValid else { return }

        if sessionStart == nil {
            writer.startSession(atSourceTime: time)
            sessionStart = time
        }
        guard CMTimeCompare(time, lastVideoTime) >= 0 else { return }
        if videoInput.isReadyForMoreMediaData, videoInput.append(buffer) {
            lastVideoBuffer = buffer
            lastVideoTime = time
        }
    }

    private func appendAudio(_ buffer: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard !finished, writer.status == .writing, let input, let start = sessionStart else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard time.isValid, CMTimeCompare(time, start) >= 0, input.isReadyForMoreMediaData else { return }
        input.append(buffer)
    }

    private static func isCompleteFrame(_ buffer: CMSampleBuffer) -> Bool {
        guard buffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else { return false }
        return status == .complete
    }

    /// A copy of a single-frame buffer stamped with a new presentation time.
    private static func retimed(_ buffer: CMSampleBuffer, to time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: buffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &copy
        )
        return status == noErr ? copy : nil
    }

    /// A copy of a buffer with every timestamp moved by `offset`.
    private static func shifted(_ buffer: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr,
              count > 0 else { return nil }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count) == noErr else {
            return nil
        }
        for index in timings.indices {
            timings[index].presentationTimeStamp = CMTimeAdd(timings[index].presentationTimeStamp, offset)
            if timings[index].decodeTimeStamp.isValid {
                timings[index].decodeTimeStamp = CMTimeAdd(timings[index].decodeTimeStamp, offset)
            }
        }
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: buffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timings,
            sampleBufferOut: &copy
        )
        return status == noErr ? copy : nil
    }
}

// MARK: - ScreenCaptureKit

extension RecordingSession: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            appendVideo(sampleBuffer)
        case .audio:
            appendAudio(sampleBuffer, to: systemAudioInput)
        default:
            // .microphone (macOS 15+)
            appendAudio(sampleBuffer, to: micInput)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [weak self] in
            guard let self, !self.finished else { return }
            self.onStreamStopped?(error)
        }
    }
}

// MARK: - Microphone before macOS 15

extension RecordingSession: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // The capture session runs on its own clock; move its timestamps onto the host clock
        // that ScreenCaptureKit (and so the video track) uses.
        var buffer = sampleBuffer
        if let clock = micSession?.synchronizationClock {
            let original = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let host = CMSyncConvertTime(original, from: clock, to: CMClockGetHostTimeClock())
            let offset = CMTimeSubtract(host, original)
            if abs(offset.seconds) > 0.0005, let moved = Self.shifted(sampleBuffer, by: offset) {
                buffer = moved
            }
        }
        appendAudio(buffer, to: micInput)
    }
}
