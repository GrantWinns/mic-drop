import AppKit
import CoreAudio

struct AudioApp: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: NSImage?
    var objects: [AudioObjectID]
    var playing: Bool

    static func == (a: AudioApp, b: AudioApp) -> Bool {
        a.id == b.id && a.objects == b.objects && a.playing == b.playing
    }
}

/// Lists the apps that play audio and holds one `AppTap` for each app whose volume is not 100%.
/// At 100% there is no tap, so an untouched app costs nothing.
final class Mixer: ObservableObject {
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var volumes: [String: Float] = [:]
    @Published var error: String?

    static let maxGain: Float = 1.5

    private var groups: [String: AudioApp] = [:]
    private var taps: [String: AppTap] = [:]
    private var seen: Set<String> = []
    private var beforeMute: [String: Float] = [:]
    private var identities: [pid_t: (id: String, name: String, icon: NSImage?)] = [:]
    private var timer: Timer?
    private var listeners: [CA.Listener] = []
    private var visible = false

    init() {
        listeners.append(CA.listen(CA.system, CA.addr(kAudioHardwarePropertyProcessObjectList)) { [weak self] in
            guard let self, self.visible || !self.taps.isEmpty else { return }
            self.refresh()
        })
        listeners.append(CA.listen(CA.system, CA.addr(kAudioHardwarePropertyDefaultOutputDevice)) { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.rebuildAll() }
        })
    }

    // MARK: - Public

    /// The panel calls this when it opens and closes. The app list is polled only while the panel is open.
    func setVisible(_ on: Bool) {
        visible = on
        timer?.invalidate()
        timer = nil
        if on {
            refresh()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
            timer?.tolerance = 0.3
        } else {
            seen = seen.filter { volumes[$0] != nil }
            error = nil     // cleared on close, so an error from while the panel was closed is still shown
        }
    }

    func volume(_ id: String) -> Float { volumes[id] ?? 1 }

    private var caughtAt: [String: Date] = [:]
    private var lastRaw: [String: Float] = [:]
    private static let hold: TimeInterval = 0.35

    /// `fromSlider`: the slider sticks at 100%. When a drag reaches or crosses 100%, however fast,
    /// the value stays at 100% for a short moment and then follows the pointer again.
    func setVolume(_ id: String, _ value: Float, fromSlider: Bool = false) {
        guard value.isFinite else { return }
        var v = max(0, min(Mixer.maxGain, value))
        if !fromSlider {
            caughtAt[id] = nil      // a button press cancels any pending slider move
            lastRaw[id] = nil
        }
        if fromSlider {
            lastRaw[id] = v
            let prev = volume(id)
            if let t = caughtAt[id], Date().timeIntervalSince(t) < Mixer.hold {
                v = 1                                   // still held at 100%
            } else if prev == 1 {
                if abs(v - 1) < 0.06 { v = 1 }
            } else if (prev < 1 && v >= 1) || (prev > 1 && v <= 1) || abs(v - 1) < 0.04 {
                v = 1
                caughtAt[id] = Date()
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                DispatchQueue.main.asyncAfter(deadline: .now() + Mixer.hold) { [weak self] in self?.release(id) }
            }
        }
        apply(id, v)
    }

    /// The user let go of the slider. If it is still held at 100%, it stays at 100%.
    func sliderReleased(_ id: String) {
        if caughtAt[id] != nil { lastRaw[id] = nil }
    }

    /// The hold at 100% is over: go to where the pointer is now.
    private func release(_ id: String) {
        caughtAt[id] = nil
        guard let raw = lastRaw[id], abs(raw - 1) >= 0.06 else { return }
        apply(id, raw)
    }

    private func apply(_ id: String, _ v: Float) {
        if v == 1 {
            volumes[id] = nil
            taps.removeValue(forKey: id)?.stop()
            return
        }
        volumes[id] = v
        if let tap = taps[id] { tap.gain = v } else { startTap(id) }
    }

    func isMuted(_ id: String) -> Bool { volumes[id] == 0 }

    func toggleMute(_ id: String) {
        if isMuted(id) {
            setVolume(id, beforeMute.removeValue(forKey: id) ?? 1)
        } else {
            beforeMute[id] = volume(id)
            setVolume(id, 0)
        }
    }

    var hasChanges: Bool { !volumes.isEmpty }

    /// Puts every app back to its normal volume.
    func resetAll() {
        taps.values.forEach { $0.stop() }
        taps.removeAll()
        volumes.removeAll()
        beforeMute.removeAll()
        caughtAt.removeAll()
        lastRaw.removeAll()
    }

    // MARK: - App list

    private func refresh() {
        let me = getpid()
        var found: [String: AudioApp] = [:]
        var livePids: Set<pid_t> = []
        for obj in CA.objects(CA.system, CA.addr(kAudioHardwarePropertyProcessObjectList)) {
            guard let pid = CA.get(obj, CA.addr(kAudioProcessPropertyPID), default: pid_t(0)), pid > 0, pid != me else { continue }
            livePids.insert(pid)
            let who = identity(pid: pid, object: obj)
            let playing = (CA.get(obj, CA.addr(kAudioProcessPropertyIsRunningOutput), default: UInt32(0)) ?? 0) != 0
            var g = found[who.id] ?? AudioApp(id: who.id, name: who.name, icon: who.icon, objects: [], playing: false)
            g.objects.append(obj)
            g.playing = g.playing || playing
            found[who.id] = g
        }
        for k in found.keys { found[k]?.objects.sort() }
        identities = identities.filter { livePids.contains($0.key) }
        groups = found

        // Keep the taps correct: drop taps for apps that quit, rebuild if an app's audio processes changed.
        for (id, tap) in taps {
            if let g = found[id] {
                if g.objects != tap.objects { startTap(id) }
            } else {
                tap.stop()
                taps[id] = nil
                volumes[id] = nil
                beforeMute[id] = nil
                caughtAt[id] = nil
                lastRaw[id] = nil
            }
        }

        if visible { for g in found.values where g.playing { seen.insert(g.id) } }
        let list = found.values
            .filter { seen.contains($0.id) || volumes[$0.id] != nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if list != apps { apps = list }
    }

    private func identity(pid: pid_t, object: AudioObjectID) -> (id: String, name: String, icon: NSImage?) {
        if let hit = identities[pid] { return hit }
        let result: (id: String, name: String, icon: NSImage?)
        if let app = Owner.app(for: pid) {
            result = (app.bundleIdentifier ?? "pid:\(app.processIdentifier)",
                      app.localizedName ?? app.bundleIdentifier ?? "App",
                      app.icon)
        } else {
            let bundle = CA.string(object, CA.addr(kAudioProcessPropertyBundleID)) ?? ""
            let name = bundle.split(separator: ".").last.map(String.init) ?? "Process \(pid)"
            result = (bundle.isEmpty ? "pid:\(pid)" : bundle, name, nil)
        }
        identities[pid] = result
        return result
    }

    // MARK: - Taps

    private func startTap(_ id: String) {
        taps.removeValue(forKey: id)?.stop()
        guard let g = groups[id], let gain = volumes[id] else { volumes[id] = nil; return }
        guard let out = CA.get(CA.system, CA.addr(kAudioHardwarePropertyDefaultOutputDevice), default: AudioObjectID(kAudioObjectUnknown)),
              out != kAudioObjectUnknown,
              let uid = CA.string(out, CA.addr(kAudioDevicePropertyDeviceUID)) else {
            fail(id, "No output device found.")
            return
        }
        do {
            taps[id] = try AppTap(objects: g.objects, outputUID: uid, gain: gain)
        } catch let e as TapError {
            fail(id, "Could not control \(g.name) (\(e.step) \(e.status)). Check System Settings › Privacy & Security › Screen & System Audio Recording.")
        } catch {
            fail(id, "Could not control \(g.name).")
        }
    }

    private func fail(_ id: String, _ message: String) {
        volumes[id] = nil
        beforeMute[id] = nil
        error = message
    }

    private func rebuildAll() {
        guard !taps.isEmpty else { return }
        refresh()
        for id in Array(taps.keys) { startTap(id) }
    }
}

/// Finds the app that a process belongs to (for example, the browser that owns a helper process).
enum Owner {
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsible: ResponsibleFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: ResponsibleFn.self)
    }()

    static func app(for pid: pid_t) -> NSRunningApplication? {
        var starts: [pid_t] = []
        if let r = responsible?(pid), r > 1, r != pid { starts.append(r) }
        starts.append(pid)

        var fallback: NSRunningApplication?
        for start in starts {
            var p = start
            for _ in 0..<6 where p > 1 {
                if let app = NSRunningApplication(processIdentifier: p), app.bundleURL?.pathExtension == "app" {
                    if app.activationPolicy == .regular { return app }
                    if fallback == nil, app.activationPolicy == .accessory { fallback = app }
                }
                guard let parent = parentPid(p) else { break }
                p = parent
            }
        }
        return fallback
    }

    private static func parentPid(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
