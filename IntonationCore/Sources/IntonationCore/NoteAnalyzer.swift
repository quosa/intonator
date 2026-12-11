import Foundation

/// How good one aspect of a note was.
public enum Grade: Int, Comparable, Sendable, CaseIterable {
    case good = 0
    case slightlyOff = 1
    case wayOff = 2

    public static func < (lhs: Grade, rhs: Grade) -> Bool { lhs.rawValue < rhs.rawValue }

    static func of(_ value: Double, good: Double, bad: Double) -> Grade {
        let v = abs(value)
        return v <= good ? .good : (v <= bad ? .slightlyOff : .wayOff)
    }
}

/// How the player arrived at the note's pitch.
public enum Approach: String, Sendable {
    /// Landed on the pitch (after the bow scratch) within `cleanMs`.
    case clean
    /// Slid smoothly into the pitch from above or below.
    case scoop
    /// Held a wrong pitch, then moved to the right one.
    case lateCorrection
    /// No steady pitch at all (wobbling); graded by steadiness.
    case unsteady
    /// Plucked: pitch read right after the pluck, no approach grading.
    case pizzicato
}

/// Tunable limits for note grading. Defaults are starting points; tune them by ear.
public struct GradingThresholds: Equatable, Sendable {
    /// Frames below this confidence count as bow scratch or noise.
    public var minConfidence: Double = 0.80
    /// Half-width (cents) of the band in which a pitch counts as settled.
    public var settleTolerance: Double = 15
    /// Minimum length of a wrong plateau before a late correction.
    public var minWrongPlateauMs: Double = 80
    public var cleanSettleMs: Double = 80
    public var audibleSettleMs: Double = 150
    /// A drift must last at least this long to be reported.
    public var minDriftMs: Double = 80
    public var pizzicatoWindowMs: Double = 150
    public var pitchGood: Double = 10
    public var pitchBad: Double = 25
    /// Standard deviation (cents) over the settled part.
    public var steadinessGood: Double = 6
    public var steadinessBad: Double = 12
    /// Frames this far (cents) from the note's pitch are tracker glitches (the estimate jumping to a
    /// subharmonic near a bow release), not playing, and are ignored for steadiness.
    public var steadinessOutlierCents: Double = 200
    /// A late settle only counts as a scoop (a slide into the note) when the note started more than this many
    /// cents from the pitch it held. A note that started on pitch and then wandered before settling is a wobbly
    /// start, not an approach problem. 0 means every late settle is a scoop.
    public var scoopMinStartCents: Double = 0

    public init() {}

    /// For beginners: slower to call a note's approach bad (250/500 ms to settle instead of 80/150), and only a
    /// note that really started off pitch is a scoop. On three beginner violin scales this took the share of red
    /// notes from 23% to 8% while the real slides stay flagged (tools/prototype/dist/what_if_grading.py).
    public static var beginner: GradingThresholds {
        var t = GradingThresholds()
        t.cleanSettleMs = 250
        t.audibleSettleMs = 500
        t.scoopMinStartCents = 15
        return t
    }
}

/// Analysis of one played note against its target.
public struct NoteResult: Equatable, Sendable {
    /// Median cents of the held (settled) part relative to the target. Nil if nothing usable was heard.
    public var heldCents: Double?
    /// Cents at the first clear frame after the bow scratch.
    public var startCents: Double?
    /// Time from the first clear frame until the pitch stayed within the settle band.
    public var settleMs: Double = 0
    public var approach: Approach = .clean
    /// For `.lateCorrection`: cents of the wrong plateau.
    public var wrongPlateauCents: Double?
    /// Pitch change after the held part, if the note drifted away.
    public var driftCents: Double?
    /// Standard deviation (cents) over the settled part.
    public var steadinessCents: Double = 0
    /// Duration (ms) of the clear (voiced) part of the note.
    public var voicedMs: Double = 0

    public var pitchGrade: Grade = .good
    public var approachGrade: Grade = .good
    public var steadinessGrade: Grade = .good

    /// The note's overall colour: the worst of pitch, approach and steadiness.
    public var overall: Grade { max(pitchGrade, approachGrade, steadinessGrade) }

    public var heard: Bool { heldCents != nil }
}

public enum NoteAnalyzer {
    /// Grades the frames of one played note against `targetFrequency`.
    public static func analyze(frames: [PitchFrame], targetFrequency: Double,
                               pizzicato: Bool = false,
                               thresholds th: GradingThresholds = GradingThresholds()) -> NoteResult {
        let voiced = frames.filter { $0.isVoiced(minConfidence: th.minConfidence) }
        guard voiced.count >= 3 else { return NoteResult(heldCents: nil) }

        let t = voiced.map(\.time)
        let c = medianFilter(voiced.map { cents($0.frequency, relativeTo: targetFrequency) }, width: 5)
        // Frame spacing (the smallest gap; non-voiced frames may sit between voiced ones).
        let hopMs = zip(t.dropFirst(), t).map { ($0 - $1) * 1000 }.min() ?? 0
        let voicedMs = Double(c.count) * hopMs

        if pizzicato {
            let window = zip(t, c).filter { ($0.0 - t[0]) * 1000 <= th.pizzicatoWindowMs }.map { $0.1 }
            let held = median(window)
            var r = NoteResult(heldCents: held, startCents: c[0], approach: .pizzicato)
            r.voicedMs = voicedMs
            r.pitchGrade = .of(held, good: th.pitchGood, bad: th.pitchBad)
            return r
        }

        var (i0, i1) = longestBandRun(c, band: 2 * th.settleTolerance)
        let plateauMs = Double(i1 - i0) * hopMs
        let startCents = median(Array(c.prefix(3)))
        var r: NoteResult

        if plateauMs < max(100, 0.4 * voicedMs) {
            r = NoteResult(heldCents: median(c), startCents: startCents, approach: .unsteady)
            r.steadinessCents = steadiness(c, th)
        } else {
            let held = median(Array(c[i0..<i1]))
            // Narrow the plateau to the +-tolerance band around the held pitch.
            while i0 < i1 && abs(c[i0] - held) > th.settleTolerance { i0 += 1 }
            while i1 > i0 && abs(c[i1 - 1] - held) > th.settleTolerance { i1 -= 1 }
            let settleMs = (t[i0] - t[0]) * 1000

            var approach = Approach.clean
            var wrong: Double?
            if settleMs > th.cleanSettleMs {
                // A narrower band than for the held plateau, so a steady glide is not taken for a plateau.
                let (a0, a1) = longestBandRun(Array(c[0..<i0]), band: th.settleTolerance)
                if Double(a1 - a0) * hopMs >= th.minWrongPlateauMs {
                    let slope = fitSlope(Array(t[a0..<a1]), Array(c[a0..<a1]))
                    if abs(slope) * (t[a1 - 1] - t[a0]) <= th.settleTolerance / 2 {
                        let wrongMedian = median(Array(c[a0..<a1]))
                        if abs(wrongMedian - held) > 2 * th.settleTolerance {
                            approach = .lateCorrection
                            wrong = wrongMedian
                        }
                    }
                }
                if approach == .clean && abs(startCents - held) > th.scoopMinStartCents { approach = .scoop }
            }

            var drift: Double?
            let tail = Array(c[i1...])
            if Double(tail.count) * hopMs >= th.minDriftMs {
                let d = median(tail) - held
                if abs(d) > th.settleTolerance { drift = d }
            }

            r = NoteResult(heldCents: held, startCents: startCents, settleMs: settleMs, approach: approach,
                           wrongPlateauCents: wrong, driftCents: drift,
                           steadinessCents: steadiness(Array(c[i0..<i1]), th))
        }

        r.voicedMs = voicedMs
        r.pitchGrade = .of(r.heldCents ?? 0, good: th.pitchGood, bad: th.pitchBad)
        switch r.approach {
        case .scoop, .lateCorrection:
            r.approachGrade = .of(r.settleMs, good: th.cleanSettleMs, bad: th.audibleSettleMs)
        default:
            r.approachGrade = .good
        }
        r.steadinessGrade = .of(r.steadinessCents, good: th.steadinessGood, bad: th.steadinessBad)
        if r.driftCents != nil { r.steadinessGrade = max(r.steadinessGrade, .slightlyOff) }
        return r
    }

    // MARK: - Helpers (internal for tests)

    static func median(_ v: [Double]) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    /// Standard deviation of a settled pitch track, ignoring tracker glitches far from its median.
    static func steadiness(_ v: [Double], _ th: GradingThresholds) -> Double {
        let centre = median(v)
        let kept = v.filter { abs($0 - centre) <= th.steadinessOutlierCents }
        return standardDeviation(kept.count >= 3 ? kept : v)
    }

    static func standardDeviation(_ v: [Double]) -> Double {
        guard v.count > 1 else { return 0 }
        let mean = v.reduce(0, +) / Double(v.count)
        let variance = v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(v.count)
        return variance.squareRoot()
    }

    /// Running median with edge padding.
    static func medianFilter(_ v: [Double], width: Int) -> [Double] {
        guard v.count >= width, width > 1 else { return v }
        let pad = width / 2
        let padded = [Double](repeating: v[0], count: pad) + v + [Double](repeating: v[v.count - 1], count: pad)
        return (0..<v.count).map { median(Array(padded[$0..<($0 + width)])) }
    }

    /// Longest half-open range [i, j) whose values span at most `band`.
    static func longestBandRun(_ c: [Double], band: Double) -> (Int, Int) {
        var best = (0, 0)
        let n = c.count
        for i in 0..<n {
            var lo = c[i], hi = c[i]
            var k = i
            while k < n {
                lo = min(lo, c[k])
                hi = max(hi, c[k])
                if hi - lo > band { break }
                k += 1
            }
            if k - i > best.1 - best.0 { best = (i, k) }
            if k == n { break }
        }
        return best
    }

    /// Least-squares slope of `c` over `t` (cents per second).
    static func fitSlope(_ t: [Double], _ c: [Double]) -> Double {
        guard t.count > 1 else { return 0 }
        let tm = t.reduce(0, +) / Double(t.count)
        let cm = c.reduce(0, +) / Double(c.count)
        var num = 0.0, den = 0.0
        for (ti, ci) in zip(t, c) {
            num += (ti - tm) * (ci - cm)
            den += (ti - tm) * (ti - tm)
        }
        return den > 0 ? num / den : 0
    }
}
