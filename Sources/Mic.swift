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

    private var device = AudioObjectID(kAudioObjectUnknown)   // the default input; the icon shows its state
    /// Mics this app muted: device UID -> input volume to put back, or -1 for a mute switch.
    /// UIDs stay the same when a mic is unplugged and plugged in again. Saved on disk for the crash helper.
    private var held: [String: Double] = [:] { didSet { if held != oldValue { MicController.save(held) } } }
    private var systemListeners: [CA.Listener] = []
    private var muteListeners: [CA.Listener] = []
    private var muteRequest = 0

    private static let muteAddr = CA.addr(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput)

    init() {
        held = MicController.load()   // only mics that were unplugged at the last unmute
        systemListeners = [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices].map { selector in
            CA.listen(CA.system, CA.addr(selector)) { [weak self] in self?.devicesChanged() }
        }
        users.onChange = { [weak self] in self?.evaluateBypass() }
        attach()
        releaseHeld()
        if Mic.isMuted(device) { muted = holdAll() }
    }

    func toggle() { setMuted(!muted) }

    func setMuted(_ on: Bool) {
        muteRequest += 1
        bypassing = false
        guard on else {
            releaseHeld()
            muted = false
            return
        }
        guard holdAll() else { muteFailed(); return }
        muted = true
        // Trust the device, not the request. Some devices need a moment, so look again shortly after.
        let request = muteRequest
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.muteRequest == request, self.muted, !self.bypassing else { return }
            if !Mic.isMuted(self.device) { self.muteFailed() }
        }
    }

    /// The default mic cannot be muted (some virtual and USB mics). Never show red for a live mic.
    private func muteFailed() {
        releaseHeld()
        muted = false
        NSSound.beep()
    }

    // MARK: - Mute and unmute all mics

    /// Mutes every real mic, so an app that uses a mic other than the default one is muted too.
    /// Returns false if the default mic cannot be muted.
    private func holdAll() -> Bool {
        for d in Mic.all() where d != device { hold(d) }
        return hold(device)
    }

    @discardableResult
    private func hold(_ d: AudioObjectID) -> Bool {
        guard let uid = Mic.uid(d) else { return false }
        if held[uid] == nil {
            // Another mic that was already muted is not ours. Leave it alone, now and at unmute.
            if d != device, Mic.isMuted(d) { return true }
            guard let saved = Mic.valueToRestore(d) else { return false }
            held[uid] = saved
        }
        let ok = Mic.mute(d)
        if !ok { held[uid] = nil }
        return ok
    }

    /// Unmutes the mics this app muted. A mic that is unplugged now stays on the list until it is back.
    private func releaseHeld() { held = Mic.unmute(held) }

    // MARK: - Crash safety

    private static let storeKey = "mutedDevices"

    private static func load() -> [String: Double] {
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        return UserDefaults.standard.dictionary(forKey: storeKey) as? [String: Double] ?? [:]
    }

    private static func save(_ record: [String: Double]) {
        if record.isEmpty { UserDefaults.standard.removeObject(forKey: storeKey) }
        else { UserDefaults.standard.set(record, forKey: storeKey) }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }

    /// Run by the helper after a crash or force-quit, and at launch: unmute every mic in the saved record.
    static func unmuteStored() {
        let record = load()
        if !record.isEmpty { save(Mic.unmute(record)) }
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
            _ = Mic.unmute(held)      // `held` keeps the list, to mute the same mics again
        } else if !pass, bypassing {
            if muted, !holdAll() { muteFailed() }
            bypassing = false
        }
    }

    // MARK: - Device changes

    /// The default input changed, or a mic was plugged in or removed.
    private func devicesChanged() {
        let old = device
        attach()
        if muted {
            if bypassing {
                if device != old { bypassing = false } else { return }
            }
            if holdAll() { evaluateBypass() } else { muteFailed() }
        } else {
            releaseHeld()             // a mic that was unplugged while muted is back
            if device != old, Mic.isMuted(device) { muted = holdAll() }
        }
    }

    private func attach() {
        let now = CA.get(CA.system, CA.addr(kAudioHardwarePropertyDefaultInputDevice), default: AudioObjectID(kAudioObjectUnknown)) ?? AudioObjectID(kAudioObjectUnknown)
        guard now != device else { return }
        muteListeners.forEach(CA.unlisten)
        muteListeners.removeAll()
        device = now
        guard device != kAudioObjectUnknown else { return }
        // Keep the icon correct if another app or System Settings changes the mute.
        for a in [MicController.muteAddr, Mic.volumeAddr(0)] where CA.has(device, a) {
            muteListeners.append(CA.listen(device, a) { [weak self] in
                guard let self, !self.bypassing else { return }
                let now = Mic.isMuted(self.device)
                guard now != self.muted else { return }
                if now { self.muted = self.holdAll() } else { self.releaseHeld(); self.muted = false }
            })
        }
    }
}

/// Reads and sets the mute of one input device.
enum Mic {
    private static let muteAddr = CA.addr(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput)

    static func uid(_ d: AudioObjectID) -> String? {
        d == kAudioObjectUnknown ? nil : CA.string(d, CA.addr(kAudioDevicePropertyDeviceUID))
    }

    /// All real input devices. Virtual and combined devices often carry app audio, not a voice, so they are left alone.
    static func all() -> [AudioObjectID] {
        CA.objects(CA.system, CA.addr(kAudioHardwarePropertyDevices)).filter { d in
            let transport = CA.get(d, CA.addr(kAudioDevicePropertyTransportType), default: UInt32(0)) ?? 0
            return transport != kAudioDeviceTransportTypeVirtual
                && transport != kAudioDeviceTransportTypeAggregate
                && transport != kAudioDeviceTransportTypeAutoAggregate
                && !CA.objects(d, CA.addr(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)).isEmpty
        }
    }

    static func volumeAddr(_ element: UInt32) -> AudioObjectPropertyAddress {
        CA.addr(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: element)
    }

    private static func hasSwitch(_ d: AudioObjectID) -> Bool { CA.has(d, muteAddr) && CA.settable(d, muteAddr) }

    private static func volumeElements(_ d: AudioObjectID) -> [UInt32] {
        [0, 1, 2].filter { CA.has(d, volumeAddr($0)) && CA.settable(d, volumeAddr($0)) }
    }

    private static func volume(_ d: AudioObjectID) -> Float32? {
        volumeElements(d).first.flatMap { CA.get(d, volumeAddr($0), default: Float32(1)) }
    }

    static func isMuted(_ d: AudioObjectID) -> Bool {
        guard d != kAudioObjectUnknown else { return false }
        if hasSwitch(d) { return (CA.get(d, muteAddr, default: UInt32(0)) ?? 0) != 0 }
        return volume(d) == 0
    }

    /// -1 for a mute switch, else the input volume to put back. Nil if the device cannot be muted.
    static func valueToRestore(_ d: AudioObjectID) -> Double? {
        if hasSwitch(d) { return -1 }
        return volume(d).map { $0 > 0 ? Double($0) : 0.75 }
    }

    static func mute(_ d: AudioObjectID) -> Bool {
        if hasSwitch(d) { return CA.set(d, muteAddr, UInt32(1)) == noErr }
        return setVolume(d, 0)
    }

    private static func setVolume(_ d: AudioObjectID, _ v: Float32) -> Bool {
        let elements = volumeElements(d)
        return !elements.isEmpty && elements.map { CA.set(d, volumeAddr($0), v) }.allSatisfy { $0 == noErr }
    }

    /// Unmutes the mics in `record` that are connected. Returns the ones that are not.
    static func unmute(_ record: [String: Double]) -> [String: Double] {
        guard !record.isEmpty else { return record }
        var left = record
        for d in CA.objects(CA.system, CA.addr(kAudioHardwarePropertyDevices)) {
            guard let uid = uid(d), let saved = record[uid] else { continue }
            if hasSwitch(d) { CA.set(d, muteAddr, UInt32(0)) }
            else { _ = setVolume(d, Float32(saved > 0 && saved <= 1 ? saved : 0.75)) }
            left[uid] = nil
        }
        return left
    }
}
