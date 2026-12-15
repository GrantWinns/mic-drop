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

        if let procID { AppTap.useOnlyLastInput(of: aggregateID, proc: procID) }
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { stop(); throw TapError(step: "start", status: status) }
    }

    /// If the output device also has a mic (a USB headset), its input streams come before the tap.
    /// Turn them off, so Mic Drop never opens that mic.
    @discardableResult
    static func useOnlyLastInput(of aggregateID: AudioObjectID, proc procID: AudioDeviceIOProcID) -> OSStatus {
        let count = CA.objects(aggregateID, CA.addr(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)).count
        guard count > 1 else { return noErr }
        let flags = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = flags + count * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(size, MemoryLayout<AudioHardwareIOProcStreamUsage>.size),
                                                   alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(count)
        for i in 0..<count {
            raw.storeBytes(of: i == count - 1 ? 1 : 0, toByteOffset: flags + i * MemoryLayout<UInt32>.size, as: UInt32.self)
        }
        var a = CA.addr(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioDevicePropertyScopeInput)
        return AudioObjectSetPropertyData(aggregateID, &a, 0, nil, UInt32(size), raw)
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

        // The tap is the last input stream. Any streams before it are the output device's own inputs
        // (a headset mic, for example). They are never read.
        var src: (UnsafePointer<Float32>?, UnsafePointer<Float32>?) = (nil, nil)
        var srcStride = (1, 1)
        var srcFrames = (0, 0)
        var channel = 0
        if input.count > 0 {
            let buffer = input[input.count - 1]
            let n = Int(buffer.mNumberChannels)
            if n > 0, let data = buffer.mData {
                let base = UnsafePointer(data.assumingMemoryBound(to: Float32.self))
                let frames = Int(buffer.mDataByteSize) / size / n
                src.0 = base; srcStride.0 = n; srcFrames.0 = frames
                if n > 1 { src.1 = base + 1; srcStride.1 = n; srcFrames.1 = frames }
            }
        }
        if src.1 == nil { src.1 = src.0; srcStride.1 = srcStride.0; srcFrames.1 = srcFrames.0 }   // mono source

        let target = st.target
        let start = st.current
        let boost = max(target, start) > 1

        // Stereo goes to the first two output channels. All other channels get silence.
        channel = 0
        for b in 0..<output.count {
            let buffer = output[b]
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
