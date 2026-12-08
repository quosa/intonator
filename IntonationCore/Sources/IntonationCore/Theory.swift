import Foundation

// MARK: - Tuning and cents

/// Equal-temperament tuning around a configurable reference A4.
public struct Tuning: Equatable, Sendable {
    public var referenceA: Double

    public init(referenceA: Double = 440) {
        self.referenceA = referenceA
    }

    /// Frequency in Hz of a (possibly fractional) MIDI note number.
    public func frequency(midi: Double) -> Double {
        referenceA * pow(2, (midi - 69) / 12)
    }

    /// Fractional MIDI note number of a frequency.
    public func midi(frequency: Double) -> Double {
        69 + 12 * log2(frequency / referenceA)
    }
}

/// Distance in cents from `reference` to `frequency` (positive = sharp).
public func cents(_ frequency: Double, relativeTo reference: Double) -> Double {
    1200 * log2(frequency / reference)
}

// MARK: - Spelled pitch

/// A written pitch: letter, accidental and octave (scientific pitch notation, C4 = middle C).
public struct SpelledPitch: Hashable, Sendable, CustomStringConvertible {
    public enum Step: Int, CaseIterable, Sendable {
        case c = 0, d, e, f, g, a, b

        /// Pitch class of the natural note.
        public var naturalPitchClass: Int { [0, 2, 4, 5, 7, 9, 11][rawValue] }
        public var letter: String { ["C", "D", "E", "F", "G", "A", "B"][rawValue] }
    }

    public var step: Step
    /// -2 ... +2 (double flat ... double sharp)
    public var alter: Int
    public var octave: Int

    public init(_ step: Step, alter: Int = 0, octave: Int) {
        self.step = step
        self.alter = alter
        self.octave = octave
    }

    public var midi: Int { (octave + 1) * 12 + step.naturalPitchClass + alter }

    public var description: String { name(style: .english) }

    public func name(style: NoteNameStyle, includeOctave: Bool = true) -> String {
        let base: String
        switch style {
        case .english:
            let acc = alter > 0 ? String(repeating: "#", count: alter) : String(repeating: "b", count: -alter)
            base = step.letter + acc
        case .finnish:
            base = Self.finnishName(step: step, alter: alter)
        }
        return includeOctave ? base + String(octave) : base
    }

    /// Finnish (German-style) names: H = B natural, B = B flat, Cis, Es, As ...
    static func finnishName(step: Step, alter: Int) -> String {
        if step == .b {
            switch alter {
            case 0: return "H"
            case -1: return "B"
            case -2: return "Heses"
            case 1: return "His"
            case 2: return "Hisis"
            default: break
            }
        }
        let letter = step.letter
        if alter > 0 {
            return letter + String(repeating: "is", count: alter)
        }
        if alter < 0 {
            // E and A take only "s": Es, As (Eses, Ases)
            let flat = (step == .e || step == .a) ? "s" : "es"
            return letter + flat + String(repeating: "es", count: -alter - 1)
        }
        return letter
    }
}

public enum NoteNameStyle: String, CaseIterable, Sendable {
    case english
    case finnish
}

// MARK: - Keys and scales

public struct KeySignature: Hashable, Sendable {
    public enum Mode: String, Sendable { case major, minor }

    /// Number of sharps (positive) or flats (negative), -7 ... 7.
    public var fifths: Int
    public var mode: Mode

    public init(fifths: Int, mode: Mode = .major) {
        self.fifths = fifths
        self.mode = mode
    }

    /// Tonic letter and accidental (octave is irrelevant here; set to 4).
    public var tonic: SpelledPitch {
        // Major tonics around the circle of fifths, starting at Cb (-7).
        let majors: [(SpelledPitch.Step, Int)] = [
            (.c, -1), (.g, -1), (.d, -1), (.a, -1), (.e, -1), (.b, -1), (.f, 0),
            (.c, 0), (.g, 0), (.d, 0), (.a, 0), (.e, 0), (.b, 0), (.f, 1), (.c, 1),
        ]
        let idx = max(-7, min(7, fifths)) + 7
        let major = SpelledPitch(majors[idx].0, alter: majors[idx].1, octave: 4)
        guard mode == .minor else { return major }
        // Relative minor: a sixth above the major tonic, spelled within the key.
        return Scale.spell(tonic: major, intervals: Scale.majorIntervals)[5]
    }

    /// Guess major vs. relative minor from the final (and optionally first) note of a piece.
    public static func guess(fifths: Int, finalNote: SpelledPitch, firstNote: SpelledPitch? = nil) -> KeySignature {
        let major = KeySignature(fifths: fifths, mode: .major)
        let minor = KeySignature(fifths: fifths, mode: .minor)
        func matches(_ p: SpelledPitch, _ k: KeySignature) -> Bool {
            p.step == k.tonic.step && p.alter == k.tonic.alter
        }
        if matches(finalNote, minor) && !matches(finalNote, major) { return minor }
        if matches(finalNote, major) { return major }
        if let first = firstNote, matches(first, minor) { return minor }
        return major
    }
}

public enum Scale {
    public static let majorIntervals = [0, 2, 4, 5, 7, 9, 11]
    public static let naturalMinorIntervals = [0, 2, 3, 5, 7, 8, 10]
    public static let harmonicMinorIntervals = [0, 2, 3, 5, 7, 8, 11]

    /// Seven spelled scale degrees starting from `tonic` (one letter per degree).
    public static func spell(tonic: SpelledPitch, intervals: [Int]) -> [SpelledPitch] {
        var result: [SpelledPitch] = []
        let tonicMidi = tonic.midi
        for (degree, interval) in intervals.enumerated() {
            let stepIndex = (tonic.step.rawValue + degree) % 7
            let step = SpelledPitch.Step(rawValue: stepIndex)!
            let octaveCarry = (tonic.step.rawValue + degree) / 7
            let natural = SpelledPitch(step, alter: 0, octave: tonic.octave + octaveCarry)
            let alter = tonicMidi + interval - natural.midi
            result.append(SpelledPitch(step, alter: alter, octave: natural.octave))
        }
        return result
    }

    /// Ascending scale over `octaves` octaves (ending on the tonic), for a key.
    public static func notes(key: KeySignature, startOctave: Int, octaves: Int = 1,
                             minorForm: [Int] = naturalMinorIntervals) -> [SpelledPitch] {
        var tonic = key.tonic
        tonic.octave = startOctave
        let intervals = key.mode == .major ? majorIntervals : minorForm
        var out: [SpelledPitch] = []
        for o in 0..<max(1, octaves) {
            var t = tonic
            t.octave += o
            out += spell(tonic: t, intervals: intervals)
        }
        var top = tonic
        top.octave += max(1, octaves)
        out.append(top)
        return out
    }
}

// MARK: - Instruments

public enum Instrument: String, CaseIterable, Sendable {
    case violin
    case viola

    public var openStrings: [SpelledPitch] {
        switch self {
        case .violin: return [.init(.g, octave: 3), .init(.d, octave: 4), .init(.a, octave: 4), .init(.e, octave: 5)]
        case .viola: return [.init(.c, octave: 3), .init(.g, octave: 3), .init(.d, octave: 4), .init(.a, octave: 4)]
        }
    }

    public var lowestMidi: Int { openStrings[0].midi }

    /// Upper limit used for sanity checks (roughly 3rd position on the top string, generous for beginners).
    public var highestMidi: Int { openStrings[3].midi + 12 }

    public var clef: String {
        switch self {
        case .violin: return "treble"
        case .viola: return "alto"
        }
    }

    /// Lowest octave in which the tonic is playable, for starting a scale.
    public func scaleStartOctave(for key: KeySignature) -> Int {
        var t = key.tonic
        t.octave = 2
        while t.midi < lowestMidi { t.octave += 1 }
        return t.octave
    }
}

// MARK: - Spelling

extension SpelledPitch {
    /// Spells a MIDI note in a key: scale tones as the key spells them, other notes with
    /// sharps in sharp keys and flats in flat keys.
    public static func spelling(midi: Int, in key: KeySignature) -> SpelledPitch {
        let pc = ((midi % 12) + 12) % 12
        func pitchClass(_ s: SpelledPitch) -> Int { ((s.step.naturalPitchClass + s.alter) % 12 + 12) % 12 }
        func make(_ step: Step, _ alter: Int) -> SpelledPitch {
            SpelledPitch(step, alter: alter, octave: (midi - step.naturalPitchClass - alter) / 12 - 1)
        }
        let majorTonic = KeySignature(fifths: key.fifths, mode: .major).tonic
        if let s = Scale.spell(tonic: majorTonic, intervals: Scale.majorIntervals).first(where: { pitchClass($0) == pc }) {
            return make(s.step, s.alter)
        }
        let sharps: [(Step, Int)] = [(.c, 0), (.c, 1), (.d, 0), (.d, 1), (.e, 0), (.f, 0),
                                     (.f, 1), (.g, 0), (.g, 1), (.a, 0), (.a, 1), (.b, 0)]
        let flats: [(Step, Int)] = [(.c, 0), (.d, -1), (.d, 0), (.e, -1), (.e, 0), (.f, 0),
                                    (.g, -1), (.g, 0), (.a, -1), (.a, 0), (.b, -1), (.b, 0)]
        let (step, alter) = (key.fifths < 0 ? flats : sharps)[pc]
        return make(step, alter)
    }
}

extension KeySignature {
    /// Alteration the key signature gives each letter (e.g. D major: F and C are +1).
    public var alterations: [SpelledPitch.Step: Int] {
        let majorTonic = KeySignature(fifths: fifths, mode: .major).tonic
        var out: [SpelledPitch.Step: Int] = [:]
        for p in Scale.spell(tonic: majorTonic, intervals: Scale.majorIntervals) { out[p.step] = p.alter }
        return out
    }

    /// Display name, e.g. "D major", "B minor", "Bb major".
    public var name: String {
        "\(tonic.name(style: .english, includeOctave: false)) \(mode.rawValue)"
    }
}
