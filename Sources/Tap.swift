import AudioToolbox
import CoreAudio
import Foundation

struct TapError: Error {
    let step: String
    let status: OSStatus
}

/// Changes the volume of one app. It takes the app's audio through a Core Audio process tap
/// (which silences the app's own output), multiplies it by `gain`, and plays it on the output device.
/// The audio stays in memory for one buffer only. Nothing is stored or sent anywhere.
/// When this object stops, or the app quits or crashes, macOS removes the tap and the volume is normal again.
final class AppTap {
    let objects: [AudioObjectID]

    var gain: Float {
        get { state.target }
        set { state.target = newValue }
    }

    private final class State {
        var target: Float
        var current: Float
        init(_ g: Float) { target = g; current = g }
    }

    private let state: State
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    init(objects: [AudioObjectID], outputUID: String, gain: Float) throws {
        self.objects = objects
        self.state = State(gain)

        let desc = CATapDescription(stereoMixdownOfProcesses: objects)
        desc.uuid = UUID()
        desc.name = "Mic Drop"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped

        var status = AudioHardwareCreateProcessTap(desc, &tapID)
        guard status == noErr else { throw TapError(step: "tap", status: status) }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Mic Drop",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else { stop(); throw TapError(step: "device", status: status) }

        let st = state
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, inData, _, outData, _ in
            AppTap.render(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData)),
                          UnsafeMutableAudioBufferListPointer(outData), st)
        }
        guard status == noErr else { stop(); throw TapError(step: "io", status: status) }

        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { stop(); throw TapError(step: "start", status: status) }
    }

    deinit { stop() }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    /// Runs on the audio thread. No allocation, no locks.
    /// Every write stays inside the byte size that each output buffer reports.
    private static func render(_ input: UnsafeMutableAudioBufferListPointer,
                               _ output: UnsafeMutableAudioBufferListPointer,
                               _ st: State) {
        let size = MemoryLayout<Float32>.size

        // Find the first two input channels (left, right), in any buffer layout.
        var src: (UnsafePointer<Float32>?, UnsafePointer<Float32>?) = (nil, nil)
        var srcStride = (1, 1)
        var srcFrames = (0, 0)
        var channel = 0
        for buffer in input {
            let n = Int(buffer.mNumberChannels)
            guard n > 0 else { continue }
            if channel < 2, let data = buffer.mData {
                let base = UnsafePointer(data.assumingMemoryBound(to: Float32.self))
                let frames = Int(buffer.mDataByteSize) / size / n
                for k in 0..<n where channel + k < 2 {
                    if channel + k == 0 { src.0 = base + k; srcStride.0 = n; srcFrames.0 = frames }
                    else { src.1 = base + k; srcStride.1 = n; srcFrames.1 = frames }
                }
            }
            channel += n
        }
        if src.1 == nil { src.1 = src.0; srcStride.1 = srcStride.0; srcFrames.1 = srcFrames.0 }   // mono source

        let target = st.target
        let start = st.current
        let boost = max(target, start) > 1

        // Stereo goes to the first two output channels. All other channels get silence.
        channel = 0
        for buffer in output {
            let n = Int(buffer.mNumberChannels)
            guard n > 0 else { continue }
            guard let data = buffer.mData else { channel += n; continue }
            let base = data.assumingMemoryBound(to: Float32.self)
            let outFrames = Int(buffer.mDataByteSize) / size / n
            for k in 0..<n {
                let dst = base + k
                let from = channel + k == 0 ? src.0 : (channel + k == 1 ? src.1 : nil)
                let stride = channel + k == 0 ? srcStride.0 : srcStride.1
                let frames = from == nil ? 0 : min(outFrames, channel + k == 0 ? srcFrames.0 : srcFrames.1)
                if let from, frames > 0 {
                    let step = (target - start) / Float(frames)   // short ramp, so no clicks
                    for i in 0..<frames {
                        var v = from[i * stride] * (start + step * Float(i))
                        if boost { v = max(-1, min(1, v)) }
                        dst[i * n] = v
                    }
                }
                if frames < outFrames {
                    for i in frames..<outFrames { dst[i * n] = 0 }
                }
            }
            channel += n
        }
        st.current = target
    }
}
