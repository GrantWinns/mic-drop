import AppKit
import CoreAudio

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
        if muted { touched.insert(device); persist() }   // red always means "Mic Drop will unmute this"
    }

    func toggle() { setMuted(!muted) }

    func setMuted(_ on: Bool) {
        if on {
            apply(device, mute: true)
            // Trust the device, not the request. Some virtual and USB mics cannot be muted at all.
            muted = read(device)
            if !muted {
                touched.remove(device)
                NSSound.beep()
            }
        } else {
            for d in touched.union([device]) { apply(d, mute: false) }
            touched.removeAll()
            muted = false
        }
        persist()
    }

    /// Called at quit: put back every device this app muted.
    func restore() {
        for d in touched { apply(d, mute: false) }
        touched.removeAll()
        persist()
    }

    // MARK: - Crash safety

    private static let storeKey = "mutedDevices"

    /// Saves which mics are muted (device UID -> saved input volume, or -1 for a mute switch).
    /// The watchdog helper reads this if Mic Drop dies without a normal quit.
    private func persist() {
        var record: [String: Double] = [:]
        for d in touched {
            guard let uid = CA.string(d, CA.addr(kAudioDevicePropertyDeviceUID)) else { continue }
            record[uid] = savedVolume[d].map(Double.init) ?? -1
        }
        let defaults = UserDefaults.standard
        if record.isEmpty { defaults.removeObject(forKey: MicController.storeKey) }
        else { defaults.set(record, forKey: MicController.storeKey) }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }

    /// Run by the watchdog after a crash or force-quit: unmute every mic in the saved record.
    static func unmuteStored() {
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let defaults = UserDefaults.standard
        guard let record = defaults.dictionary(forKey: storeKey) as? [String: Double], !record.isEmpty else { return }
        let muteAddr = CA.addr(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput)
        for d in CA.objects(CA.system, CA.addr(kAudioHardwarePropertyDevices)) {
            guard let uid = CA.string(d, CA.addr(kAudioDevicePropertyDeviceUID)), let saved = record[uid] else { continue }
            if CA.has(d, muteAddr), CA.settable(d, muteAddr) {
                CA.set(d, muteAddr, UInt32(0))
            } else {
                let v = Float32(saved > 0 && saved <= 1 ? saved : 0.75)
                for e in [UInt32(0), 1, 2] {
                    let a = CA.addr(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: e)
                    if CA.has(d, a), CA.settable(d, a) { CA.set(d, a, v) }
                }
            }
        }
        defaults.removeObject(forKey: storeKey)
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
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
        muted = read(device)
        if muted { touched.insert(device) } else { touched.remove(device) }
        persist()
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
                    // The red icon means "Mic Drop will unmute this", whoever muted it.
                    if now { self.touched.insert(self.device) } else { self.touched.remove(self.device) }
                    self.persist()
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
        if CA.has(d, muteAddr), CA.settable(d, muteAddr), let v = CA.get(d, muteAddr, default: UInt32(0)) { return v != 0 }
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
            // Only change the input volume if this app set it to zero. Never touch a mic that was not muted.
            let current = CA.get(d, volumeAddr(first), default: Float32(1)) ?? 1
            let saved = savedVolume.removeValue(forKey: d)
            guard saved != nil || current == 0 else { return }
            for e in elements { CA.set(d, volumeAddr(e), saved ?? 0.75) }
        }
    }
}
