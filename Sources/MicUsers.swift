import AppKit
import CoreAudio

/// Tells which apps have the microphone open. It reads "is running" flags from macOS.
/// It does not open the mic or read any audio.
final class MicUsers {
    var onChange: (() -> Void)?
    private var listListener: CA.Listener?
    private var processListeners: [AudioObjectID: CA.Listener] = [:]

    private static let listAddr = CA.addr(kAudioHardwarePropertyProcessObjectList)
    private static let inputAddr = CA.addr(kAudioProcessPropertyIsRunningInput)
    /// Always-on system listeners (Siri, dictation). They do not count.
    private static let ignored = ["com.apple.corespeech", "com.apple.assistant", "com.apple.siri", "com.apple.speech"]

    /// Event-driven: macOS calls back when an app opens or closes the mic. There is no polling.
    func start() {
        guard listListener == nil else { return }
        listListener = CA.listen(CA.system, MicUsers.listAddr) { [weak self] in
            self?.syncProcesses()
            self?.onChange?()
        }
        syncProcesses()
    }

    func stop() {
        if let listListener { CA.unlisten(listListener) }
        listListener = nil
        processListeners.values.forEach(CA.unlisten)
        processListeners.removeAll()
    }

    private func syncProcesses() {
        guard listListener != nil else { return }
        let now = Set(CA.objects(CA.system, MicUsers.listAddr))
        for (obj, listener) in processListeners where !now.contains(obj) {
            CA.unlisten(listener)
            processListeners[obj] = nil
        }
        for obj in now where processListeners[obj] == nil {
            processListeners[obj] = CA.listen(obj, MicUsers.inputAddr) { [weak self] in self?.onChange?() }
        }
    }

    /// Bundle IDs of the apps that have the mic open now. A helper process counts as the app that owns it.
    static func active() -> Set<String> {
        let me = getpid()
        var out: Set<String> = []
        for obj in CA.objects(CA.system, listAddr) {
            guard (CA.get(obj, inputAddr, default: UInt32(0)) ?? 0) != 0,
                  let pid = CA.get(obj, CA.addr(kAudioProcessPropertyPID), default: pid_t(0)), pid != me else { continue }
            let bundle = CA.string(obj, CA.addr(kAudioProcessPropertyBundleID)) ?? ""
            if ignored.contains(where: { bundle.lowercased().hasPrefix($0) }) { continue }
            out.insert(Owner.app(for: pid)?.bundleIdentifier ?? (bundle.isEmpty ? "pid:\(pid)" : bundle))
        }
        return out
    }
}
