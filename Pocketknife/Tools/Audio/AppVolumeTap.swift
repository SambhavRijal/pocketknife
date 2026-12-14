import AudioToolbox
import CoreAudio
import Foundation
import PocketknifeKit

// Per-app gain with Core Audio process taps (macOS 14.2+).
//
//   app's processes ──▶ process tap (muted while tapped) ──▶ private aggregate device
//                                                              │  IOProc: samples × gain
//                                                              ▼
//                                                     current default output
//
// The tap's mute behaviour is `.mutedWhenTapped`, so the app's own output is silenced only
// while our IOProc is reading the tap; if we stop (or crash) the app plays normally again.

/// One app's private volume path. Create it on the main thread; `invalidate()` tears it down.
final class AppVolumeTap {
    struct Failure: LocalizedError {
        let step: String
        let status: OSStatus

        var errorDescription: String? { "\(step) failed (error \(status))." }
    }

    /// The process objects being tapped, sorted, so callers can tell when the set changed.
    let processObjects: [AudioObjectID]
    /// UID of the output device the audio is played through.
    let outputUID: String
    let startedAt = Date()

    private var tapID: AudioObjectID = 0
    private var aggregateID: AudioObjectID = 0
    private var procID: AudioDeviceIOProcID?
    private var isInvalidated = false

    /// gain[0] is the target, gain[1] the value the last buffer ended on (for a click-free ramp).
    /// Plain aligned 32-bit floats: written on the main thread, read on the IO thread.
    private let gain: UnsafeMutablePointer<Float>
    /// Set to 1 by the IO thread once a non-silent sample has come through the tap.
    private let signal: UnsafeMutablePointer<UInt32>

    /// Whether any sound has come through the tap yet. Stays false when macOS withholds
    /// system-audio-recording permission (the tap then delivers silence).
    var hasSignal: Bool { signal.pointee != 0 }

    @available(macOS 14.2, *)
    init(processObjects: [AudioObjectID], outputDeviceID: AudioObjectID, outputUID: String, name: String, gain initialGain: Float) throws {
        self.processObjects = processObjects
        self.outputUID = outputUID
        gain = .allocate(capacity: 2)
        gain[0] = initialGain
        gain[1] = initialGain
        signal = .allocate(capacity: 1)
        signal.pointee = 0
        do {
            try build(name: name, outputDeviceID: outputDeviceID)
        } catch {
            invalidate()
            throw error
        }
    }

    deinit {
        invalidate()
        gain.deallocate()
        signal.deallocate()
    }

    /// Changes the gain (0 = silent, 1 = unchanged, 1.5 = +50 %). Takes effect on the next buffer.
    func setGain(_ value: Float) {
        gain[0] = min(max(value, 0), 2)
    }

    /// Stops audio and destroys the IOProc, aggregate device and tap. The app's own output
    /// is unmuted by the system as soon as the tap is gone. Safe to call more than once.
    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        if aggregateID != 0, let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != 0 {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = 0
        }
        if tapID != 0 {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = 0
        }
    }

    // MARK: Building

    @available(macOS 14.2, *)
    private func build(name: String, outputDeviceID: AudioObjectID) throws {
        // 1. A private stereo tap of the app's processes that mutes them while we read it.
        let description = CATapDescription(stereoMixdownOfProcesses: processObjects)
        description.name = "Pocketknife – \(name)"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var tap = AudioObjectID(0)
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr, tap != 0 else { throw Failure(step: "Creating the audio tap", status: status) }
        tapID = tap

        let format = AudioHAL.get(tap, AudioHAL.address(kAudioTapPropertyFormat), initial: AudioStreamBasicDescription())
        let tapChannels = Int(max(format?.mChannelsPerFrame ?? 2, 1))
        let nonInterleaved = ((format?.mFormatFlags ?? 0) & AudioFormatFlags(kAudioFormatFlagIsNonInterleaved)) != 0
        let tapBuffers = nonInterleaved ? tapChannels : 1

        // 2. A private aggregate device: the output device as clock and destination, the tap as input.
        let subDevices: [[String: Any]] = [[kAudioSubDeviceUIDKey: outputUID]]
        let taps: [[String: Any]] = [[
            kAudioSubTapUIDKey: description.uuid.uuidString,
            kAudioSubTapDriftCompensationKey: true,
        ]]
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Pocketknife – \(name)",
            kAudioAggregateDeviceUIDKey: "com.pocketknife.app-volume.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: subDevices,
            kAudioAggregateDeviceTapListKey: taps,
        ]
        var aggregate = AudioObjectID(0)
        status = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate)
        guard status == noErr, aggregate != 0 else { throw Failure(step: "Creating the audio route", status: status) }
        aggregateID = aggregate

        // 3. An IOProc on the HAL's real-time thread that copies tap → output with gain.
        let gain = self.gain
        let signal = self.signal
        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, nil) { _, input, _, output, _ in
            AppVolumeTap.render(input: input, output: output, tapBuffers: tapBuffers, gain: gain, signal: signal)
        }
        guard status == noErr, let proc else { throw Failure(step: "Starting audio processing", status: status) }
        procID = proc

        disableMicrophoneStreams(aggregate: aggregate, proc: proc, outputDeviceID: outputDeviceID)

        status = AudioDeviceStart(aggregate, proc)
        guard status == noErr else { throw Failure(step: "Starting audio", status: status) }
    }

    /// Outputs that also have a microphone (AirPods, USB headsets, displays with mics) would bring
    /// their input streams into the aggregate. Reading those would switch Bluetooth headsets to the
    /// low-quality call profile, so turn them off for our IOProc and keep only the tap's stream.
    private func disableMicrophoneStreams(aggregate: AudioObjectID, proc: AudioDeviceIOProcID, outputDeviceID: AudioObjectID) {
        let inputScope = kAudioObjectPropertyScopeInput
        let deviceStreams = AudioHAL.objectIDs(outputDeviceID, AudioHAL.address(kAudioDevicePropertyStreams, inputScope))
        guard !deviceStreams.isEmpty else { return }
        let aggregateStreams = AudioHAL.objectIDs(aggregate, AudioHAL.address(kAudioDevicePropertyStreams, inputScope))
        guard aggregateStreams.count > deviceStreams.count else { return }

        // The aggregate lists sub-device streams first and tap streams last.
        var off = Set(aggregateStreams.indices.filter { deviceStreams.contains(aggregateStreams[$0]) })
        if off.isEmpty { off = Set(0..<deviceStreams.count) }

        var address = AudioHAL.address(kAudioDevicePropertyIOProcStreamUsage, inputScope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(aggregate, &address, 0, nil, &size) == noErr,
              Int(size) >= MemoryLayout<AudioHardwareIOProcStreamUsage>.size else { return }

        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        memset(raw, 0, Int(size))
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
        guard AudioObjectGetPropertyData(aggregate, &address, 0, nil, &size, raw) == noErr else { return }

        let count = Int(usage.pointee.mNumberStreams)
        let offset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \AudioHardwareIOProcStreamUsage.mStreamIsOn) ?? 12
        let flags = (raw + offset).assumingMemoryBound(to: UInt32.self)
        for index in off where index < count {
            flags[index] = 0
        }
        AudioObjectSetPropertyData(aggregate, &address, 0, nil, size, raw)
    }

    // MARK: Real-time rendering

    /// Copies the tap's stereo samples to the output with a gain ramp. Runs on the HAL IO thread:
    /// no allocation, no locks, no Swift runtime calls that could block.
    private static func render(input: UnsafePointer<AudioBufferList>,
                               output: UnsafeMutablePointer<AudioBufferList>,
                               tapBuffers: Int,
                               gain: UnsafeMutablePointer<Float>,
                               signal: UnsafeMutablePointer<UInt32>) {
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        var outputChannelTotal = 0
        for buffer in outputs {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            outputChannelTotal += Int(buffer.mNumberChannels)
        }

        // The tap's buffers are the last ones in the input list.
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard tapBuffers > 0, inputs.count >= tapBuffers else { return }
        let first = inputs.count - tapBuffers
        let leftBuffer = inputs[first]
        let rightBuffer = inputs[first + min(1, tapBuffers - 1)]
        guard let leftData = leftBuffer.mData, let rightData = rightBuffer.mData else { return }

        let left: UnsafeMutablePointer<Float>
        let right: UnsafeMutablePointer<Float>
        let stride: Int
        let frames: Int
        if tapBuffers == 1 {
            // Interleaved: L R L R …
            let channels = max(Int(leftBuffer.mNumberChannels), 1)
            left = leftData.assumingMemoryBound(to: Float.self)
            right = left + (channels > 1 ? 1 : 0)
            stride = channels
            frames = Int(leftBuffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        } else {
            left = leftData.assumingMemoryBound(to: Float.self)
            right = rightData.assumingMemoryBound(to: Float.self)
            stride = 1
            frames = Int(min(leftBuffer.mDataByteSize, rightBuffer.mDataByteSize)) / MemoryLayout<Float>.size
        }
        guard frames > 0 else { return }

        if signal.pointee == 0 {
            var index = 0
            while index < frames {
                if abs(left[index * stride]) > 1e-6 || abs(right[index * stride]) > 1e-6 {
                    signal.pointee = 1
                    break
                }
                index += 4
            }
        }

        let target = gain[0]
        let start = gain[1]
        let step = (target - start) / Float(frames)
        var channelBase = 0
        for buffer in outputs {
            let channels = Int(buffer.mNumberChannels)
            defer { channelBase += channels }
            guard let data = buffer.mData, channels > 0 else { continue }
            let out = data.assumingMemoryBound(to: Float.self)
            let count = min(frames, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels))
            for channel in 0..<channels {
                let deviceChannel = channelBase + channel
                guard deviceChannel < 2 else { break }
                for frame in 0..<count {
                    let level = start + step * Float(frame + 1)
                    let sample: Float
                    if outputChannelTotal == 1 {
                        sample = (left[frame * stride] + right[frame * stride]) * 0.5
                    } else {
                        sample = deviceChannel == 0 ? left[frame * stride] : right[frame * stride]
                    }
                    out[frame * channels + channel] = min(max(sample * level, -1), 1)
                }
            }
        }
        gain[1] = target
    }
}
