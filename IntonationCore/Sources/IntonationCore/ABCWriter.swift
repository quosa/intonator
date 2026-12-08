import Foundation

/// Writes simple ABC notation (for generated exercises such as scales).
public enum ABCWriter {
    /// ABC pitch token, with an accidental only where the key signature doesn't already give it.
    public static func pitch(_ p: SpelledPitch, in key: KeySignature) -> String {
        var accidental = ""
        if p.alter != (key.alterations[p.step] ?? 0) {
            switch p.alter {
            case 2: accidental = "^^"
            case 1: accidental = "^"
            case 0: accidental = "="
            case -1: accidental = "_"
            default: accidental = "__"
            }
        }
        let letter: String
        if p.octave >= 5 {
            letter = p.step.letter.lowercased() + String(repeating: "'", count: p.octave - 5)
        } else {
            letter = p.step.letter + String(repeating: ",", count: 4 - p.octave)
        }
        return accidental + letter
    }

    /// ABC K: field value, e.g. "D", "Bm", "Bb", with the instrument's clef.
    public static func keyField(_ key: KeySignature, instrument: Instrument) -> String {
        let tonic = key.tonic.name(style: .english, includeOctave: false)
        let mode = key.mode == .minor ? "m" : ""
        let clef = instrument == .viola ? " clef=alto" : ""
        return tonic + mode + clef
    }

    /// A scale up and down in quarter notes, four to a bar, the last note filling its bar.
    public static func scale(_ key: KeySignature, instrument: Instrument, octaves: Int = 1) -> String {
        let start = instrument.scaleStartOctave(for: key)
        let up = Scale.notes(key: key, startOctave: start, octaves: octaves)
        let notes = up + up.dropLast().reversed()
        var body = ""
        for (i, n) in notes.enumerated() {
            let isLast = i == notes.count - 1
            let length = isLast ? 4 - (i % 4) : 1
            body += pitch(n, in: key) + (length > 1 ? String(length) : "")
            if isLast {
                body += " |]"
            } else {
                body += (i % 4 == 3) ? " | " : " "
            }
        }
        return """
        X:1
        T:\(key.name) scale
        M:4/4
        L:1/4
        Q:1/4=72
        K:\(keyField(key, instrument: instrument))
        \(body)
        """
    }
}
