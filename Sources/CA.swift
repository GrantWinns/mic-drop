import CoreAudio
import Foundation

/// Small wrappers around the Core Audio property calls.
enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func addr(_ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                     element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Bool {
        var a = a
        return AudioObjectHasProperty(obj, &a)
    }

    static func settable(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Bool {
        var a = a
        var s: DarwinBoolean = false
        return AudioObjectIsPropertySettable(obj, &a, &s) == noErr && s.boolValue
    }

    static func get<T: BitwiseCopyable>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, default d: T) -> T? {
        var a = a
        var v = d
        var size = UInt32(MemoryLayout<T>.size)
        let err = withUnsafeMutableBytes(of: &v) { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0.baseAddress!) }
        return err == noErr ? v : nil
    }

    @discardableResult
    static func set<T: BitwiseCopyable>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ value: T) -> OSStatus {
        var a = a
        var v = value
        return withUnsafeBytes(of: &v) { AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0.baseAddress!) }
    }

    static func string(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress) -> String? {
        var a = a
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var s: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &s) == noErr, let s else { return nil }
        return s.takeRetainedValue() as String
    }

    static func objects(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var a = a
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var out = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let err = out.withUnsafeMutableBytes { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0.baseAddress!) }
        guard err == noErr else { return [] }
        return Array(out.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Calls `handler` on the main queue each time the property changes. Returns a token for `unlisten`.
    static func listen(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ handler: @escaping () -> Void) -> Listener {
        var a = a
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        AudioObjectAddPropertyListenerBlock(obj, &a, DispatchQueue.main, block)
        return Listener(object: obj, address: a, block: block)
    }

    static func unlisten(_ l: Listener) {
        var a = l.address
        AudioObjectRemovePropertyListenerBlock(l.object, &a, DispatchQueue.main, l.block)
    }

    struct Listener {
        let object: AudioObjectID
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }
}
