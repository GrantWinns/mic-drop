import AppKit

/// The sound styles the user can pick in Settings.
enum SoundStyle: String, CaseIterable, Identifiable {
    case chime, thud
    var id: String { rawValue }
    var title: String { self == .chime ? "Chime" : "Thud" }
}

/// Short cues made in code (no sound files). In every style, two notes going down mean "muted"
/// and two notes going up mean "live".
final class Cues {
    private var cache: [String: NSSound] = [:]

    func play(muted: Bool, style: SoundStyle) {
        let key = "\(style.rawValue)-\(muted)"
        if cache[key] == nil { cache[key] = Cues.make(style: style, muted: muted) }
        cache[key]?.stop()
        cache[key]?.play()
    }

    private static func make(style: SoundStyle, muted: Bool) -> NSSound? {
        switch style {
        case .chime:
            // Soft bell: quick attack, smooth decay, a little shimmer that fades first.
            let notes = muted ? [783.99, 523.25] : [659.25, 987.77]        // G5-C5 down, E5-B5 up
            return render(notes: notes, gap: 0.085, length: 0.50, level: 0.20) { f, t in
                let env = (1 - exp(-t / 0.004)) * exp(-t / 0.085)
                return env * (sin(2 * .pi * f * t)
                    + 0.30 * sin(2 * .pi * 2 * f * t) * exp(-t / 0.035)
                    + 0.10 * sin(2 * .pi * 4.02 * f * t) * exp(-t / 0.015))
            }
        case .thud:
            // Two low drum-like beats. Each beat starts a little high and drops fast, like a soft kick.
            // Overtones are added so small laptop speakers can still play it.
            let notes = muted ? [130.81, 98.00] : [98.00, 130.81]          // C3-G2 down, G2-C3 up
            return render(notes: notes, gap: 0.17, length: 0.42, level: 0.50) { f, t in
                let env = (1 - exp(-t / 0.002)) * exp(-t / 0.10)
                // Phase of a tone whose pitch falls from 1.8 f to f in about 20 ms.
                let phase = 2 * .pi * f * (t + 0.8 * 0.02 * (1 - exp(-t / 0.02)))
                return env * (sin(phase) + 0.40 * sin(2 * phase) + 0.18 * sin(3 * phase) * exp(-t / 0.04))
            }
        }
    }

    private static func render(notes: [Double], gap: Double, length: Double, level: Double,
                               voice: (_ frequency: Double, _ time: Double) -> Double) -> NSSound? {
        let rate = 44_100.0
        let count = Int(rate * (length + gap * Double(notes.count - 1)))
        var samples = [Double](repeating: 0, count: count)
        for (n, f) in notes.enumerated() {
            let offset = Int(rate * gap * Double(n))
            for i in 0..<Int(rate * length) where offset + i < count {
                samples[offset + i] += voice(f, Double(i) / rate)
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
