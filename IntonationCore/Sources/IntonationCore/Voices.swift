import Foundation

/// Settings of ``VoiceFinder``. Port of `VoiceParams` in `tools/prototype/follow.py`.
public struct VoiceParameters: Equatable, Sendable {
    /// Shorter sounds are noise (scratch, ghost).
    public var minMs: Double = 120
    /// A frame is "sound" when its level is above this fraction of the loud level of the recording.
    public var activeFloor: Double = 0.05
    /// A quieter stretch shorter than this does not end a sound.
    public var gapMs: Double = 40
    /// A level dip below this fraction of the louder neighbour splits a repeated note (a new bow stroke).
    public var valleyRatio: Double = 0.5
    public var valleyWindowMs: Double = 150
    /// A steady pitch change at least this big (in cents) splits, unless it is an octave flip.
    public var splitCents: Double = 70
    /// Pitch confidence good enough to guess a pitch when little of a sound is confident.
    public var weakConfidence: Double = 0.5
    /// Absolute level (full scale = 1) below which nothing is sound.
    public var minLevel: Double = 0.002
    /// Below this share of confident frames, a voice's pitch comes from the weaker estimates.
    public var minConfidentShare: Double = 0.35
    /// A frame whose pitch confidence is at least this is trusted.
    public var minConfidence: Double = 0.8

    public init() {}
}

/// One sound the player made: a stretch of the recording with its pitch (or pitches), level and quality.
///
/// A beginner's recording is messy, so a voice is deliberately forgiving: its pitch can be unclear, it can
/// hold more than one pitch (a note and a ringing string), and the tracker's octave flips inside it are
/// folded into one octave.
public struct Voice: Equatable, Sendable {
    public struct Candidate: Equatable, Sendable {
        public var midi: Double
        /// Share of the voice's pitched frames at this pitch.
        public var share: Double
    }

    /// Frame indices into the stream the voice was found in; `endFrame` is exclusive.
    public var startFrame: Int
    public var endFrame: Int
    public var t0: Double
    public var t1: Double
    /// The dominant pitch (fractional MIDI, folded into one octave); nil when the pitch is unclear.
    public var midi: Double?
    /// Every pitch with a real share, dominant first.
    public var candidates: [Candidate]
    /// The pitch is a guess from low-confidence frames.
    public var weak: Bool
    /// Fraction of the pitched frames the tracker put in another octave.
    public var octaveFlips: Double
    public var level: Double
    public var sdCents: Double

    public var duration: Double { t1 - t0 }
}

/// Finds the voices in a stream of pitch frames: separate sounds, from the level (a dip in the level is a new
/// bow stroke, which is the only way to tell a repeated pitch) and from steady pitch changes.
///
/// This works on a whole recording, and is re-run on the growing stream while someone plays. Port of
/// `find_voices` in `tools/prototype/follow.py`, which has the reasoning and the recordings behind it.
public enum VoiceFinder {
    public static func find(frames: [PitchFrame], tuning: Tuning = Tuning(),
                            parameters p: VoiceParameters = VoiceParameters()) -> [Voice] {
        let n = frames.count
        guard n >= 10 else { return [] }
        let hop = frames[1].time - frames[0].time
        let rms = frames.map(\.rms)
        let sortedRms = rms.sorted()
        let loud = percentile(sortedRms, 95)
        // The noise floor is a low percentile, but a take that starts playing at once has little silence, so it
        // is capped relative to the loud level, and nothing below an absolute minimum counts as sound.
        let floor = min(percentile(sortedRms, 10), 0.02 * loud)
        let threshold = max(floor * 4, p.activeFloor * loud, p.minLevel)
        let gapFrames = max(1, pyRound(p.gapMs / 1000 / hop))
        var active = rms.map { $0 > threshold }
        // close short quiet gaps
        var i = 0
        while i < n {
            if !active[i] {
                var j = i
                while j < n && !active[j] { j += 1 }
                if i > 0 && j < n && j - i <= gapFrames {
                    for x in i..<j { active[x] = true }
                }
                i = j
            } else {
                i += 1
            }
        }
        // 7-frame moving average of the level (zero padded, like numpy's convolve in "same" mode)
        var smooth = [Double](repeating: 0, count: n)
        for x in 0..<n {
            var sum = 0.0
            for d in -3...3 where x + d >= 0 && x + d < n { sum += rms[x + d] }
            smooth[x] = sum / 7
        }

        // steady-pitch stretches (confident frames only), each with its median pitch
        struct Steady { var start: Int; var end: Int; var midi: Double }
        let steady: [Steady] = NoteSegmenter.segment(frames, hopSeconds: hop).compactMap { r in
            let ms = r.compactMap { x -> Double? in
                frames[x].isVoiced(minConfidence: p.minConfidence) ? tuning.midi(frequency: frames[x].frequency) : nil
            }
            return ms.isEmpty ? nil : Steady(start: r.lowerBound, end: r.upperBound, midi: NoteAnalyzer.median(ms))
        }

        var voices: [Voice] = []
        let valleyWindow = pyRound(p.valleyWindowMs / 1000 / hop)
        i = 0
        while i < n {
            if !active[i] { i += 1; continue }
            var j = i
            while j < n && active[j] { j += 1 }
            let runStart = i, runEnd = j
            i = j
            if Double(runEnd - runStart) * hop * 1000 < p.minMs { continue }

            var cuts: [Int] = []
            // 1. level dips = a new bow stroke (a repeated pitch has no pitch change to show it)
            let from = runStart + valleyWindow / 3, to = runEnd - valleyWindow / 3
            if from < to {
                for x in from..<to {
                    let lo = max(runStart, x - valleyWindow), hi = min(runEnd, x + valleyWindow)
                    let nearby = smooth[max(runStart, x - 10)..<min(runEnd, x + 11)]
                    if smooth[x] > nearby.min()! + 1e-12 { continue }
                    guard let left = smooth[lo..<x].max(), let right = smooth[x..<hi].max() else { continue }
                    if smooth[x] <= p.valleyRatio * min(left, right) && (cuts.isEmpty || x - cuts[cuts.count - 1] > valleyWindow / 2) {
                        cuts.append(x)
                    }
                }
            }
            // 2. a steady pitch change that is not an octave flip: cut where the level is lowest between the two
            let inside = steady.filter {
                $0.start < runEnd && $0.end > runStart && Double($0.end - $0.start) * hop * 1000 >= 60
            }
            for k in 0..<max(0, inside.count - 1) {
                let a = inside[k], b = inside[k + 1]
                if abs(a.midi - b.midi) * 100 >= p.splitCents && !equivalent(a.midi, b.midi) {
                    if b.start > a.end {
                        let gap = smooth[a.end..<max(a.end + 1, b.start)]
                        var best = a.end
                        for x in gap.indices where smooth[x] < smooth[best] { best = x }
                        cuts.append(best)
                    } else {
                        cuts.append(b.start)
                    }
                }
            }
            let ordered = Array(Set(cuts.filter { $0 > runStart && $0 < runEnd })).sorted()
            let edges = [runStart] + ordered + [runEnd]
            for k in 0..<(edges.count - 1) {
                let a = edges[k], b = edges[k + 1]
                if Double(b - a) * hop * 1000 < p.minMs { continue }
                voices.append(makeVoice(frames: frames, from: a, to: b, tuning: tuning, parameters: p))
            }
        }
        return voices
    }

    /// The same note an octave, a twelfth or two octaves apart: the tracker's usual confusion. Not "the same
    /// pitch": that would swallow a step of 70 to 80 cents, a different note (D5 +9c to C#5 +30c is 79 cents).
    static func equivalent(_ a: Double, _ b: Double, toleranceCents: Double = 80) -> Bool {
        let d = abs(a - b)
        return [12.0, 19.02, 24.0].contains { abs(d - $0) * 100 <= toleranceCents }
    }

    /// The pitches present in a voice: repeatedly take the densest stretch (+-`radius` semitones), as long as it
    /// holds at least `minShare` of the frames. A rough note or a drone can hold two (the note and a ringing string).
    static func pitchClusters(_ values: [Double], radius: Double = 0.7, minShare: Double = 0.2) -> [Voice.Candidate] {
        var left = values.sorted()
        var out: [Voice.Candidate] = []
        let total = Double(values.count)
        while !left.isEmpty {
            // the value with the most neighbours within `radius` (the first one if several tie); `left` is sorted,
            // so the neighbours of each value are a window that only moves forward
            var best = left[0]
            var bestCount = -1
            var lo = 0, hi = 0
            for (index, c) in left.enumerated() {
                while c - left[lo] > radius { lo += 1 }
                if hi < index { hi = index }
                while hi + 1 < left.count && left[hi + 1] - c <= radius { hi += 1 }
                let count = hi - lo + 1
                if count > bestCount { best = c; bestCount = count }
            }
            let members = left.filter { abs($0 - best) <= radius }
            let share = Double(members.count) / total
            if !out.isEmpty && share < minShare { break }
            out.append(Voice.Candidate(midi: NoteAnalyzer.median(members), share: share))
            left = left.filter { abs($0 - best) > radius }
        }
        return out
    }

    private static func makeVoice(frames: [PitchFrame], from a: Int, to b: Int, tuning: Tuning,
                                  parameters p: VoiceParameters) -> Voice {
        let slice = frames[a..<b]
        func pitches(minConfidence: Double) -> [Double] {
            slice.compactMap { $0.frequency > 0 && $0.confidence >= minConfidence ? tuning.midi(frequency: $0.frequency) : nil }
        }
        var good = pitches(minConfidence: p.minConfidence)
        var weak = false
        if Double(good.count) < p.minConfidentShare * Double(slice.count) {
            // Only a sliver of the sound has a confident pitch (often a misreading, such as a subharmonic of a
            // rough G string), so the many weaker estimates are the better evidence.
            let more = pitches(minConfidence: p.weakConfidence)
            if more.count > good.count {
                good = more
                weak = true
            }
        }
        var flips = 0.0
        var midi: Double?
        var sd = 0.0
        var candidates: [Voice.Candidate] = []
        if !good.isEmpty {
            let med = NoteAnalyzer.median(good)
            let folded = good.map { abs($0 - med) > 6 ? $0 - 12 * Double(pyRound(($0 - med) / 12)) : $0 }
            flips = Double(good.filter { abs($0 - med) > 6 }.count) / Double(good.count)
            candidates = pitchClusters(folded)
            let dominant = candidates[0].midi
            midi = dominant
            let near = folded.filter { abs($0 - dominant) < 0.7 }
            if !near.isEmpty {
                let mean = near.reduce(0, +) / Double(near.count)
                sd = (near.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(near.count)).squareRoot() * 100
            }
        }
        return Voice(startFrame: a, endFrame: b, t0: frames[a].time, t1: frames[b - 1].time, midi: midi,
                     candidates: candidates, weak: weak, octaveFlips: flips,
                     level: slice.map(\.rms).max() ?? 0, sdCents: sd)
    }

    /// Like numpy.percentile: linear interpolation between the closest ranks of an already sorted array.
    static func percentile(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let position = q / 100 * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(sorted.count - 1, lower + 1)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
    }
}

/// Python's round(): halves go to the even number, which matters only for exact halves.
@inline(__always)
func pyRound(_ x: Double) -> Int { Int(x.rounded(.toNearestOrEven)) }
