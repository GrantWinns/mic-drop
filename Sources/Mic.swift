import AppKit
import CoreAudio

/// Mutes and unmutes the Mac's input device. It never opens or records the microphone.
final class MicController: ObservableObject {
    /// What the user asked for. While an allowed app is let through, this stays true.
    @Published private(set) var muted = false { didSet { if muted != oldValue { updateWatch() } } }
    /// True while the mic is open for an allowed app only (see `allowedApps`).
    @Published private(set) var bypassing = false

    /// Bundle IDs of apps that can use the mic while muted, for example a dictation app.
    /// macOS can only mute the mic for everyone or for no one. So an allowed app is let through only
    /// when no other app has the mic open. During a call the mic stays muted for all apps.
    var allowedApps: Set<String> = [] { didSet { if allowedApps != oldValue { updateWatch() } } }
    private let users = MicUsers()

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
        users.onChange = { [weak self] in self?.evaluateBypass() }
        attach()
        muted = read(device)
        if muted { touched.insert(device); persist() }   // red always means "Mic Drop will unmute this"
    }

    func toggle() { setMuted(!muted) }

    func setMuted(_ on: Bool) {
        bypassing = false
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

    /// True when another app has the mic open and cannot hear anything, for example a call while muted.
    func inUseByAnotherApp() -> Bool { !bypassing && !MicUsers.active().isEmpty }

    // MARK: - Allowed apps

    /// Watch the mic users only when it matters: muted, with at least one allowed app.
    private func updateWatch() {
        if muted && !allowedApps.isEmpty { users.start() } else { users.stop() }
        evaluateBypass()
    }

    private func evaluateBypass() {
        let active = muted && !allowedApps.isEmpty ? MicUsers.active() : []
        let pass = !active.isEmpty && active.isSubset(of: allowedApps)
        if pass, !bypassing {
            bypassing = true
            apply(device, mute: false)
        } else if !pass, bypassing {
            if muted { apply(device, mute: true) }
            bypassing = false
        }
    }

    // MARK: - Private

    private func inputDeviceChanged() {
        attach()
        bypassing = false
        if muted { apply(device, mute: true) }   // a new mic (AirPods, headset) must be muted too
        muted = read(device)
        if muted { touched.insert(device) } else { touched.remove(device) }
        evaluateBypass()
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
                guard let self, !self.bypassing else { return }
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
