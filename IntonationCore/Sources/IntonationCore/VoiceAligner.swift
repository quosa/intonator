import Foundation

/// Costs of ``VoiceAligner``, in semitones of pitch mismatch. Port of `AlignParams` in `tools/prototype/follow.py`.
public struct AlignmentParameters: Equatable, Sendable {
    /// An expected note nobody played.
    public var skipCost: Double = 2.4
    /// A sound that is no expected note.
    public var extraCost: Double = 1.8
    /// ... but cheap when it only repeats the neighbouring voice's pitch (a bow change)
    public var extraRepeatCost: Double = 0.5
    /// ... or is very short.
    public var extraShortCost: Double = 0.8
    /// A voice of unclear pitch matched to a note.
    public var unclearCost: Double = 1.3
    /// Matched an octave away.
    public var octaveCost: Double = 0.3
    /// More than a semitone off the target (folded into one octave).
    public var farCost: Double = 1.0
    /// Extra cost of matching a very short voice.
    public var shortMatchCost: Double = 0.6
    /// Matched the voice's second pitch (a rough note with a ringing string).
    public var secondaryCost: Double = 0.5

    public init() {}
}

/// Matches the sounds a beginner made (voices) to the notes of the score by sequence alignment, so one stray
/// sound cannot derail everything after it. Pitch is compared modulo an octave, since the tracker often hears the
/// octave on a viola; timing is not used at all. Port of `align` in `tools/prototype/follow.py`.
public enum VoiceAligner {
    /// One step of the alignment: a voice matched to a note, a sound that is no note, or a note nobody played.
    public struct Pair: Equatable, Sendable {
        public var voice: Int?
        public var note: Int?
    }

    /// Cents of `played` from `target`, folded into +-600, and the number of octaves removed.
    public static func foldCents(played: Double, target: Int) -> (cents: Double, octave: Int) {
        let d = played - Double(target)
        let octave = pyRound(d / 12)
        return ((d - 12 * Double(octave)) * 100, octave)
    }

    public static func matchCost(_ v: Voice, target: Int, _ a: AlignmentParameters) -> Double {
        guard v.midi != nil else { return a.unclearCost }
        var best = 1e9
        for (k, candidate) in v.candidates.enumerated() {
            let (cents, octave) = foldCents(played: candidate.midi, target: target)
            var c = min(abs(cents), 300) / 100
            if abs(cents) > 100 { c += a.farCost }
            if octave != 0 { c += a.octaveCost }
            if k > 0 { c += a.secondaryCost }       // a secondary pitch is a worse explanation than the dominant one
            best = min(best, c)
        }
        if v.weak { best += 0.3 }
        if v.duration < 0.45 {                       // short sounds make poor notes: prefer the long voice of two close ones
            best += (0.45 - v.duration) / 0.45 * a.shortMatchCost
        }
        return best
    }

    /// The pitch of the voice that fits `target` best, and whether it is a secondary one.
    public static func bestPitch(_ v: Voice, target: Int) -> (midi: Double, secondary: Bool)? {
        guard !v.candidates.isEmpty else { return nil }
        var bestIndex = 0
        var bestScore = Double.infinity
        for (i, c) in v.candidates.enumerated() {
            let score = abs(foldCents(played: c.midi, target: target).cents) + (i > 0 ? 40 : 0)
            if score < bestScore {
                bestScore = score
                bestIndex = i
            }
        }
        return (v.candidates[bestIndex].midi, bestIndex > 0)
    }

    /// `freeEnd`: the player may not have reached the end yet (live use), so trailing expected notes are free.
    public static func align(voices: [Voice], expected: [Int], parameters a: AlignmentParameters = AlignmentParameters(),
                             freeEnd: Bool = false) -> [Pair] {
        let nv = voices.count, ne = expected.count
        let inf = 1e9

        func extraCost(_ vi: Int) -> Double {
            let v = voices[vi]
            if v.duration < 0.25 { return a.extraShortCost }
            for nb in [vi - 1, vi + 1] {
                // the shorter of two voices of the same pitch is the extra one (a bow change or a slide's sliver)
                if nb >= 0 && nb < nv, let other = voices[nb].midi, let mine = v.midi,
                   abs(other - mine) * 100 < 60, v.duration <= voices[nb].duration {
                    return a.extraRepeatCost
                }
            }
            return a.extraCost
        }

        enum Step: UInt8 { case none, match, extra, skip }
        let width = ne + 1
        var cost = [Double](repeating: inf, count: (nv + 1) * width)
        var step = [Step](repeating: .none, count: (nv + 1) * width)
        cost[0] = 0
        for i in 0...nv {
            for j in 0...ne {
                let c0 = cost[i * width + j]
                if c0 >= inf { continue }
                if i < nv && j < ne {
                    let c = c0 + matchCost(voices[i], target: expected[j], a)
                    if c < cost[(i + 1) * width + j + 1] {
                        cost[(i + 1) * width + j + 1] = c
                        step[(i + 1) * width + j + 1] = .match
                    }
                }
                if i < nv {
                    let c = c0 + extraCost(i)
                    if c < cost[(i + 1) * width + j] {
                        cost[(i + 1) * width + j] = c
                        step[(i + 1) * width + j] = .extra
                    }
                }
                if j < ne {
                    let c = c0 + a.skipCost
                    if c < cost[i * width + j + 1] {
                        cost[i * width + j + 1] = c
                        step[i * width + j + 1] = .skip
                    }
                }
            }
        }
        // end state: all voices consumed; trailing expected notes are free when still playing
        var jEnd = ne
        if freeEnd {
            var bestCost = Double.infinity
            for j in 0...ne where cost[nv * width + j] < bestCost {
                bestCost = cost[nv * width + j]
                jEnd = j
            }
        }
        var path: [Pair] = []
        var i = nv, j = jEnd
        while i > 0 || j > 0 {
            switch step[i * width + j] {
            case .match:
                path.append(Pair(voice: i - 1, note: j - 1)); i -= 1; j -= 1
            case .extra:
                path.append(Pair(voice: i - 1, note: nil)); i -= 1
            case .skip:
                path.append(Pair(voice: nil, note: j - 1)); j -= 1
            case .none:
                return path.reversed()
            }
        }
        return path.reversed()
    }
}
