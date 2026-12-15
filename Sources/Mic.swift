import CoreAudio
import Foundation

/// Mutes and unmutes the Mac's input device. It never opens or records the microphone.
final class MicController: ObservableObject {
    @Published private(set) var muted = false

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var touched: Set<AudioObjectID> = []          // devices this app muted
    private var savedVolume: [AudioObjectID: Float32] = [:] // for devices with no mute switch
    private var deviceListener: CA.Listener?
    private var muteListeners: [CA.Listener] = []

    private let muteAddr = CA.addr(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput)

    init() {
        deviceListener = CA.listen(CA.system, CA.addr(kAudioHardwarePropertyDefaultInputDevice)) { [weak self] in
            self?.inputDeviceChanged()
        }
        attach()
        muted = read(device)
    }

    func toggle() { setMuted(!muted) }

    func setMuted(_ on: Bool) {
        if on {
            apply(device, mute: true)
        } else {
            for d in touched.union([device]) { apply(d, mute: false) }
            touched.removeAll()
        }
        muted = on
    }

    /// Called at quit: put back every device this app muted.
    func restore() {
        for d in touched { apply(d, mute: false) }
        touched.removeAll()
    }

    /// True when another app has the microphone open, for example a call.
    /// It reads an "is running" flag from macOS. It does not open the mic or read any audio.
    /// Always-on system listeners (Siri, dictation) do not count.
    func inUseByAnotherApp() -> Bool {
        let me = getpid()
        let ignored = ["com.apple.corespeech", "com.apple.assistant", "com.apple.siri", "com.apple.speech"]
        for obj in CA.objects(CA.system, CA.addr(kAudioHardwarePropertyProcessObjectList)) {
            guard let pid = CA.get(obj, CA.addr(kAudioProcessPropertyPID), default: pid_t(0)), pid != me,
                  (CA.get(obj, CA.addr(kAudioProcessPropertyIsRunningInput), default: UInt32(0)) ?? 0) != 0 else { continue }
            let bundle = (CA.string(obj, CA.addr(kAudioProcessPropertyBundleID)) ?? "").lowercased()
            if ignored.contains(where: { bundle.hasPrefix($0) }) { continue }
            return true
        }
        return false
    }

    // MARK: - Private

    private func inputDeviceChanged() {
        attach()
        if muted { apply(device, mute: true) }   // a new mic (AirPods, headset) must be muted too
        else { muted = read(device) }
    }

    private func attach() {
        muteListeners.forEach(CA.unlisten)
        muteListeners.removeAll()
        device = CA.get(CA.system, CA.addr(kAudioHardwarePropertyDefaultInputDevice), default: AudioObjectID(kAudioObjectUnknown)) ?? AudioObjectID(kAudioObjectUnknown)
        guard device != kAudioObjectUnknown else { return }
        // Keep the icon correct if another app or System Settings changes the mute.
        for a in [muteAddr, volumeAddr(0)] where CA.has(device, a) {
            muteListeners.append(CA.listen(device, a) { [weak self] in
                guard let self else { return }
                let now = self.read(self.device)
                if now != self.muted {
                    self.muted = now
                    if !now { self.touched.remove(self.device) }
                }
            })
        }
    }

    private func volumeAddr(_ element: UInt32) -> AudioObjectPropertyAddress {
        CA.addr(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: element)
    }

    private func volumeElements(_ d: AudioObjectID) -> [UInt32] {
        [0, 1, 2].filter { CA.has(d, volumeAddr($0)) && CA.settable(d, volumeAddr($0)) }
    }

    private func read(_ d: AudioObjectID) -> Bool {
        guard d != kAudioObjectUnknown else { return false }
        if CA.has(d, muteAddr), let v = CA.get(d, muteAddr, default: UInt32(0)) { return v != 0 }
        if let e = volumeElements(d).first, let v = CA.get(d, volumeAddr(e), default: Float32(1)) { return v == 0 }
        return false
    }

    private func apply(_ d: AudioObjectID, mute: Bool) {
        guard d != kAudioObjectUnknown else { return }
        if mute { touched.insert(d) }
        if CA.has(d, muteAddr), CA.settable(d, muteAddr) {
            CA.set(d, muteAddr, UInt32(mute ? 1 : 0))
            return
        }
        // No mute switch on this device: use the input volume.
        let elements = volumeElements(d)
        guard let first = elements.first else { return }
        if mute {
            if let v = CA.get(d, volumeAddr(first), default: Float32(1)), v > 0 { savedVolume[d] = v }
            for e in elements { CA.set(d, volumeAddr(e), Float32(0)) }
        } else {
            let v = savedVolume.removeValue(forKey: d) ?? 0.75
            for e in elements { CA.set(d, volumeAddr(e), v) }
        }
    }
}
