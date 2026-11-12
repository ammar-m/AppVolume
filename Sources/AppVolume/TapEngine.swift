import Foundation
import CoreAudio
import AudioToolbox
import os

/// Captures one app's audio with a Core Audio process tap (muting the original
/// stream), applies a gain, and renders it back out to the chosen output device.
final class TapEngine {
    let processObjectID: AudioObjectID
    private var tapID: AudioObjectID = .unknown
    private var aggregateID: AudioObjectID = .unknown
    private var ioProcID: AudioDeviceIOProcID?
    private var running = false

    /// Linear gain, read from the realtime thread.
    private let gainPtr: UnsafeMutablePointer<Float> = {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        p.pointee = 1.0
        return p
    }()

    private static let log = Logger(subsystem: "com.ammar.appvolume", category: "TapEngine")

    var gain: Float {
        get { gainPtr.pointee }
        set { gainPtr.pointee = max(0, min(newValue, 4.0)) }
    }

    init(processObjectID: AudioObjectID, outputDeviceUID: String, gain: Float) {
        self.processObjectID = processObjectID
        self.gainPtr.pointee = gain
    }

    deinit {
        stop()
        gainPtr.deallocate()
    }

    func start(outputDeviceUID: String) throws {
        guard !running else { return }

        // 1. Private tap on this one process, muting its normal output.
        let desc = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        desc.uuid = UUID()
        desc.name = "AppVolume-\(processObjectID)"
        desc.isPrivate = true
        desc.isExclusive = false
        desc.muteBehavior = CATapMuteBehavior.mutedWhenTapped

        var tap: AudioObjectID = .unknown
        try check(AudioHardwareCreateProcessTap(desc, &tap), "create tap")
        tapID = tap

        // 2. Private aggregate device: the output device + the tap as input.
        let aggUID = UUID().uuidString
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AppVolume \(processObjectID)",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputDeviceUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]

        var agg: AudioObjectID = .unknown
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &agg), "create aggregate")
        aggregateID = agg

        // 3. Render loop: tap input -> gain -> device output.
        let gainPtr = self.gainPtr
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, agg, nil) { _, inInput, _, outOutput, _ in
            TapEngine.render(input: inInput, output: outOutput, gain: gainPtr.pointee)
        }
        try check(status, "create IOProc")
        ioProcID = procID

        try check(AudioDeviceStart(agg, procID), "start device")
        running = true
    }

    func stop() {
        if running, let ioProcID { AudioDeviceStop(aggregateID, ioProcID) }
        if let ioProcID, aggregateID != .unknown { AudioDeviceDestroyIOProcID(aggregateID, ioProcID) }
        if aggregateID != .unknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != .unknown { AudioHardwareDestroyProcessTap(tapID) }
        ioProcID = nil
        aggregateID = .unknown
        tapID = .unknown
        running = false
    }

    // MARK: - Realtime

    private static func render(input: UnsafePointer<AudioBufferList>,
                               output: UnsafeMutablePointer<AudioBufferList>,
                               gain: Float) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)

        // Collect source channels (handles both interleaved and planar layouts).
        var sources: [(base: UnsafeMutablePointer<Float>, stride: Int)] = []
        var frames = 0
        for buffer in inList {
            guard let data = buffer.mData else { continue }
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0 else { continue }
            let f = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            frames = max(frames, f)
            let base = data.assumingMemoryBound(to: Float.self)
            for c in 0..<channels {
                sources.append((base.advanced(by: c), channels))
            }
        }

        var outChannel = 0
        for buffer in outList {
            guard let data = buffer.mData else { continue }
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0 else { continue }
            let outFrames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            let dst = data.assumingMemoryBound(to: Float.self)
            let n = min(frames, outFrames)
            for c in 0..<channels {
                let channelIndex = outChannel + c
                if channelIndex < sources.count, n > 0 {
                    let src = sources[channelIndex]
                    for i in 0..<n {
                        dst[i * channels + c] = src.base[i * src.stride] * gain
                    }
                    if n < outFrames {
                        for i in n..<outFrames { dst[i * channels + c] = 0 }
                    }
                } else {
                    for i in 0..<outFrames { dst[i * channels + c] = 0 }
                }
            }
            outChannel += channels
        }
    }
}
