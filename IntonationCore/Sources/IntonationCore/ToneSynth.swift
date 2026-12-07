import Foundation

/// Generates violin-like test and reference tones.
///
/// Used by the unit tests (synthetic recordings with known pitch behaviour) and by the
/// app for reference tones and the ear game (deliberately detuned notes).
public struct ToneSynth {
    public var sampleRate: Double
    private var rng: SplitMix64

    public init(sampleRate: Double = 48_000, seed: UInt64 = 1) {
        self.sampleRate = sampleRate
        self.rng = SplitMix64(seed: seed)
    }

    // MARK: Pitch tracks (cents offsets, one value per sample)

    public func constant(_ cents: Double, ms: Double) -> [Double] {
        [Double](repeating: cents, count: samples(ms))
    }

    public func glide(from c0: Double, to c1: Double, ms: Double) -> [Double] {
        let n = samples(ms)
        guard n > 1 else { return [c0] }
        return (0..<n).map { c0 + (c1 - c0) * Double($0) / Double(n - 1) }
    }

    public func wobble(depth: Double, rateHz: Double, ms: Double, centre: Double = 0) -> [Double] {
        (0..<samples(ms)).map { centre + depth * sin(2 * .pi * rateHz * Double($0) / sampleRate) }
    }

    // MARK: Signals

    /// Sawtooth-like bowed tone following `centsTrack` around `frequency`.
    /// `scratchMs` adds a noisy bow attack under which the tone fades in.
    public mutating func bowed(centsTrack: [Double], frequency: Double, harmonics: Int = 12,
                               amplitude: Double = 0.3, scratchMs: Double = 0,
                               noiseDB: Double = -50) -> [Float] {
        let n = centsTrack.count
        guard n > 0 else { return [] }
        var tone = [Double](repeating: 0, count: n)
        var phase = 0.0
        var peak = 0.0
        for i in 0..<n {
            let f = frequency * pow(2, centsTrack[i] / 1200)
            phase += 2 * .pi * f / sampleRate
            var v = 0.0
            var k = 1
            while k <= harmonics && Double(k) * f < sampleRate / 2 {
                v += sin(Double(k) * phase) / Double(k)
                k += 1
            }
            tone[i] = v
            peak = max(peak, abs(v))
        }
        let scale = peak > 0 ? amplitude / peak : 0
        let scratchN = min(n, samples(scratchMs))
        let noiseAmp = amplitude * pow(10, noiseDB / 20)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var v = tone[i] * scale
            if i < scratchN {
                let ramp = Double(i) / Double(max(1, scratchN))
                v = v * ramp + gaussian() * amplitude * 0.8 * (1 - ramp)
            }
            v += gaussian() * noiseAmp
            out[i] = Float(v)
        }
        return out
    }

    /// Plucked (pizzicato) tone: harmonics decaying exponentially, higher ones faster.
    public mutating func plucked(frequency: Double, ms: Double, harmonics: Int = 12,
                                 amplitude: Double = 0.4) -> [Float] {
        let n = samples(ms)
        var tone = [Double](repeating: 0, count: n)
        var peak = 0.0
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var v = 0.0
            var k = 1
            while k <= harmonics && Double(k) * frequency < sampleRate / 2 {
                v += sin(2 * .pi * Double(k) * frequency * t) / Double(k) * exp(-t * (3 + 2 * Double(k)))
                k += 1
            }
            tone[i] = v
            peak = max(peak, abs(v))
        }
        let scale = peak > 0 ? amplitude / peak : 0
        return tone.map { Float($0 * scale + gaussian() * amplitude * 1e-3) }
    }

    /// Near-silence (very low noise floor).
    public mutating func silence(ms: Double) -> [Float] {
        (0..<samples(ms)).map { _ in Float(gaussian() * 1e-4) }
    }

    public func samples(_ ms: Double) -> Int {
        Int(sampleRate * ms / 1000)
    }

    private mutating func gaussian() -> Double {
        // Box-Muller
        let u1 = max(rng.nextUnit(), 1e-12)
        let u2 = rng.nextUnit()
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

/// Small deterministic RNG so synthetic signals are identical on every platform.
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func nextUnit() -> Double {
        Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }
}
