import AppKit

/// Two short, soft cues made in code (no sound files): two falling notes for mute, two rising notes for unmute.
final class Cues {
    private let muteSound = Cues.make(notes: [783.99, 523.25], level: 0.20)     // G5 down to C5
    private let unmuteSound = Cues.make(notes: [659.25, 987.77], level: 0.20)   // E5 up to B5

    func play(muted: Bool) {
        let sound = muted ? muteSound : unmuteSound
        sound?.stop()
        sound?.play()
    }

    /// A soft bell-like tone: quick attack, smooth decay, a little shimmer that fades first.
    private static func make(notes: [Double], level: Double) -> NSSound? {
        let rate = 44_100.0
        let gap = 0.085, length = 0.50
        let count = Int(rate * (length + gap * Double(notes.count - 1)))
        var samples = [Double](repeating: 0, count: count)
        for (n, f) in notes.enumerated() {
            let offset = Int(rate * gap * Double(n))
            for i in 0..<Int(rate * length) where offset + i < count {
                let t = Double(i) / rate
                let env = (1 - exp(-t / 0.004)) * exp(-t / 0.085)
                let tone = sin(2 * .pi * f * t)
                    + 0.30 * sin(2 * .pi * 2 * f * t) * exp(-t / 0.035)
                    + 0.10 * sin(2 * .pi * 4.02 * f * t) * exp(-t / 0.015)
                samples[offset + i] += env * tone
            }
        }
        // Fade the last few milliseconds to zero, so the end has no click.
        let tail = Int(rate * 0.01)
        for i in 0..<tail { samples[count - 1 - i] *= Double(i) / Double(tail) }

        var pcm = Data(capacity: count * 2)
        for s in samples {
            var v = Int16(max(-1, min(1, s * level)) * 32767).littleEndian
            withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
        }
        func le<T: FixedWidthInteger>(_ x: T) -> Data { var v = x.littleEndian; return withUnsafeBytes(of: &v) { Data($0) } }
        var wav = Data()
        wav.append("RIFF".data(using: .ascii)!); wav.append(le(UInt32(36 + pcm.count)))
        wav.append("WAVEfmt ".data(using: .ascii)!); wav.append(le(UInt32(16)))
        wav.append(le(UInt16(1))); wav.append(le(UInt16(1)))                 // PCM, mono
        wav.append(le(UInt32(rate))); wav.append(le(UInt32(rate) * 2))
        wav.append(le(UInt16(2))); wav.append(le(UInt16(16)))
        wav.append("data".data(using: .ascii)!); wav.append(le(UInt32(pcm.count)))
        wav.append(pcm)
        return NSSound(data: wav)
    }
}
