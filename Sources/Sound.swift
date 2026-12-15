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
            // A soft, felt-covered low knock, twice and close together. The first is lighter, the second lands.
            // Short body, almost no pitch drop, and a quiet wooden overtone instead of a drum sweep.
            let notes = muted ? [164.81, 110.00] : [110.00, 164.81]        // E3-A2 down, A2-E3 up
            return render(notes: notes, gap: 0.095, length: 0.20, level: 0.46, accents: [0.62, 1.0]) { f, t in
                let attack = t < 0.003 ? 0.5 - 0.5 * cos(.pi * t / 0.003) : 1      // rounded, so no click
                let phase = 2 * .pi * f * (t + 0.12 * 0.008 * (1 - exp(-t / 0.008)))
                let body = sin(phase) * exp(-t / 0.045)
                let warmth = 0.34 * sin(2 * phase) * exp(-t / 0.028)               // heard on small speakers
                let wood = 0.10 * sin(2 * .pi * 3.93 * f * t) * exp(-t / 0.010)
                return tanh(1.25 * attack * (body + warmth + wood)) / 1.25
            }
        }
    }

    private static func render(notes: [Double], gap: Double, length: Double, level: Double,
                               accents: [Double] = [1, 1],
                               voice: (_ frequency: Double, _ time: Double) -> Double) -> NSSound? {
        let rate = 44_100.0
        let count = Int(rate * (length + gap * Double(notes.count - 1)))
        var samples = [Double](repeating: 0, count: count)
        for (n, f) in notes.enumerated() {
            let offset = Int(rate * gap * Double(n))
            for i in 0..<Int(rate * length) where offset + i < count {
                samples[offset + i] += accents[n % accents.count] * voice(f, Double(i) / rate)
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
