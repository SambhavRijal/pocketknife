import AppKit
import CoreMedia
import ScreenCaptureKit

/// Listens to what the Mac is playing (ScreenCaptureKit audio, Screen Recording permission) and
/// turns it into four bar heights, so Now Playing's bars move with the real music. It only runs
/// while a waveform is on screen and the music is playing.
final class AudioLevels: NSObject, SCStreamOutput, @unchecked Sendable {
    static let shared = AudioLevels()

    private let lock = NSLock()
    private var current: [Float] = [0, 0, 0, 0]
    private let queue = DispatchQueue(label: "island.audio-levels", qos: .userInteractive)
    @MainActor private var stream: SCStream?
    @MainActor private var users = 0
    @MainActor private var starting = false

    // Filter state, touched only on `queue`.
    private var low: Float = 0
    private var previous: Float = 0
    private var previousDiff: Float = 0

    var levels: [Float] {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    @MainActor func retain() {
        users += 1
        if users == 1 { start() }
    }

    @MainActor func release() {
        users = max(0, users - 1)
        if users == 0 { stop() }
    }

    @MainActor private func start() {
        guard stream == nil, !starting else { return }
        starting = true
        Task { @MainActor in
            defer { starting = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first, users > 0 else { return }
                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 48_000
                config.channelCount = 1
                // Video is required but unwanted: keep it tiny and rare.
                config.width = 2
                config.height = 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                                      configuration: config, delegate: nil)
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
                try await stream.startCapture()
                if users > 0 {
                    self.stream = stream
                } else {
                    try? await stream.stopCapture()
                }
            } catch {
                // No Screen Recording permission: the bars keep their own animation.
            }
        }
    }

    @MainActor private func stop() {
        let stream = stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
        lock.lock(); current = [0, 0, 0, 0]; lock.unlock()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        var blockBuffer: CMBlockBuffer?
        var list = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: &list,
            bufferListSize: MemoryLayout<AudioBufferList>.size, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &blockBuffer)
        guard status == noErr, let data = list.mBuffers.mData else { return }
        let count = Int(list.mBuffers.mDataByteSize) / MemoryLayout<Float>.size
        guard count > 0 else { return }
        let samples = data.assumingMemoryBound(to: Float.self)

        // Four rough bands without an FFT: a low-passed signal (bass), the signal itself,
        // and its first and second differences (more and more treble).
        var bass: Float = 0, body: Float = 0, mid: Float = 0, high: Float = 0
        for i in 0..<count {
            let x = samples[i]
            low += 0.03 * (x - low)
            let diff = x - previous
            let diff2 = diff - previousDiff
            bass += low * low
            body += x * x
            mid += diff * diff
            high += diff2 * diff2
            previous = x
            previousDiff = diff
        }
        let n = Float(count)
        let raw: [Float] = [sqrt(bass / n) * 9, sqrt(body / n) * 4, sqrt(mid / n) * 9, sqrt(high / n) * 7]
        lock.lock()
        for i in 0..<4 {
            let target = min(1, raw[i])
            // Fast attack, slower release, like real meters.
            current[i] = target > current[i] ? current[i] + (target - current[i]) * 0.7 : current[i] * 0.82 + target * 0.18
        }
        lock.unlock()
    }
}
