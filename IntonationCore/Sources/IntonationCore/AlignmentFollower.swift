import Foundation

/// Follows a score by plowing through it, for beginners: every sound moves the cursor on, and the notes are
/// graded by aligning what was played to the score, not by matching each sound to the next note on its own
/// (which lets one stray sound shift every note after it).
///
/// While the player plays, the voices found so far (see ``VoiceFinder``) are re-aligned to the expected notes
/// (see ``VoiceAligner``) every few dozen milliseconds:
/// - the cursor is one past the last expected note that has a voice;
/// - a voice that has ended gets its note graded (`.graded`), or, if it is a semitone or more from the note
///   (folded into one octave), `.wrongPitch` with the pitch that was played, so the app can say high or low;
/// - an expected note the player moved past without a voice is `.skipped`;
/// - sounds that match no note (scratch, the ring of a string) are ignored.
///
/// The alignment can change its mind when later notes arrive, so an event for a note can be followed by another
/// one for the same note; the last one counts. The whole stream is kept and re-analysed, which is cheap for a
/// practice piece but grows with the session: call `finish()` and start a new follower for each run.
///
/// The prototype, with the recordings it was tuned on, is `tools/prototype/follow.py`.
public final class AlignmentFollower: ScoreFollower {
    public struct Parameters: Equatable, Sendable {
        /// Re-run the voice finder and the alignment every this many frames (about 60 ms).
        public var updateFrames = 12
        /// A voice is graded once it ended at least this long ago (so it cannot grow any more).
        public var settleMs: Double = 150
        /// A matched voice at least this far from its note, in cents folded into one octave, is a wrong note.
        public var wrongCents: Double = 100

        public init() {}
    }

    public let notes: [ExpectedNote]
    public var tuning: Tuning
    public var thresholds: GradingThresholds
    public let parameters: Parameters
    public let voiceParameters: VoiceParameters
    public let alignmentParameters: AlignmentParameters
    public private(set) var currentIndex = 0

    /// What was last reported for a note: the voice it was for (by where it sits in time), or "skipped".
    private enum Emitted: Equatable {
        case voice(t0: Double, t1: Double)
        case skipped
    }

    private let hopSeconds: Double
    private let settleFrames: Int
    private var frames: [PitchFrame] = []
    private var sinceUpdate = 0
    private var emitted: [Int: Emitted] = [:]
    private var finishedSent = false

    public init(notes: [ExpectedNote], tuning: Tuning = Tuning(),
                thresholds: GradingThresholds = GradingThresholds(),
                parameters: Parameters = Parameters(),
                voiceParameters: VoiceParameters = VoiceParameters(),
                alignmentParameters: AlignmentParameters = AlignmentParameters(),
                hopSeconds: Double) {
        self.notes = notes.filter(\.isGraded)
        self.tuning = tuning
        self.thresholds = thresholds
        self.parameters = parameters
        self.voiceParameters = voiceParameters
        self.alignmentParameters = alignmentParameters
        self.hopSeconds = hopSeconds
        self.settleFrames = max(1, Int((parameters.settleMs / (hopSeconds * 1000)).rounded()))
    }

    public func process(_ newFrames: [PitchFrame]) -> [FollowerEvent] {
        frames.append(contentsOf: newFrames)
        sinceUpdate += newFrames.count
        guard sinceUpdate >= parameters.updateFrames else { return [] }
        sinceUpdate = 0
        return update(final: false)
    }

    /// Ends the stream: a voice still sounding is graded too.
    public func finish() -> [FollowerEvent] {
        update(final: true)
    }

    // MARK: -

    private func update(final: Bool) -> [FollowerEvent] {
        guard !notes.isEmpty else { return [] }
        let voices = VoiceFinder.find(frames: frames, tuning: tuning, parameters: voiceParameters)
        guard !voices.isEmpty else { return [] }
        let pairs = VoiceAligner.align(voices: voices, expected: notes.map(\.midi),
                                       parameters: alignmentParameters, freeEnd: true)
        var voiceOf: [Int: Int] = [:]
        for pair in pairs {
            if let v = pair.voice, let n = pair.note { voiceOf[n] = v }
        }
        let lastMatched = voiceOf.keys.max() ?? -1

        var events: [FollowerEvent] = []
        if lastMatched + 1 != currentIndex {
            currentIndex = lastMatched + 1
            events.append(.advanced(to: currentIndex))
        }
        for j in 0..<notes.count where j <= lastMatched {
            if let vi = voiceOf[j] {
                let voice = voices[vi]
                guard final || voice.endFrame <= frames.count - settleFrames else { continue }   // still sounding
                // The same voice keeps its identity while its edges shift by a frame or two as the stream grows (the
                // loudness statistics change), so a note is reported once per voice, not once per update.
                if case let .voice(t0, t1)? = emitted[j], Self.sameSound(t0, t1, voice.t0, voice.t1) { continue }
                emitted[j] = .voice(t0: voice.t0, t1: voice.t1)
                events.append(result(for: j, voice: voice).0)
            } else if emitted[j] != .skipped {
                emitted[j] = .skipped
                events.append(.skipped(noteIndex: j))
            }
        }
        if !finishedSent, emitted[notes.count - 1] != nil {
            finishedSent = true
            events.append(.finished)
        }
        return events
    }

    /// Two voices are the same sound when they overlap by at least half of the shorter one.
    static func sameSound(_ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double) -> Bool {
        let overlap = min(a1, b1) - max(a0, b0)
        return overlap > 0 && overlap >= 0.5 * min(a1 - a0, b1 - b0)
    }

    /// The event for a note and its voice, and whether it is a wrong note.
    private func result(for index: Int, voice: Voice) -> (FollowerEvent, Bool) {
        let note = notes[index]
        var chosen: Double?
        if voice.midi != nil, let best = VoiceAligner.bestPitch(voice, target: note.midi) {
            chosen = best.midi
            let cents = VoiceAligner.foldCents(played: best.midi, target: note.midi).cents
            if abs(cents) >= parameters.wrongCents {
                return (.wrongPitch(noteIndex: index, playedMidi: Double(note.midi) + cents / 100), true)
            }
        }
        let analysed = framesForAnalysis(voice: voice, target: note.midi, pitch: chosen)
        let result = NoteAnalyzer.analyze(frames: analysed, targetFrequency: tuning.frequency(midi: Double(note.midi)),
                                          pizzicato: note.flags.contains(.pizzicato), thresholds: thresholds)
        return (.graded(noteIndex: index, result: result), false)
    }

    /// The frames of a voice as the note analyzer should see them: the tracker's octave flips folded into the
    /// target's octave, and the frames of any other pitch in the voice (a ringing string) left out.
    private func framesForAnalysis(voice: Voice, target: Int, pitch: Double?) -> [PitchFrame] {
        let slice = Array(frames[voice.startFrame..<voice.endFrame])
        guard let pitch else { return slice }
        let targetMidi = Double(target)
        let wanted = pitch - 12 * Double(pyRound((pitch - targetMidi) / 12))
        let minConfidence = voice.weak ? voiceParameters.weakConfidence : thresholds.minConfidence
        return slice.map { frame in
            var out = frame
            guard frame.frequency > 0, frame.confidence >= minConfidence else {
                out.confidence = 0
                return out
            }
            let midi = tuning.midi(frequency: frame.frequency)
            let folded = midi - 12 * Double(pyRound((midi - targetMidi) / 12))
            if abs(folded - wanted) <= 0.7 {
                out.frequency = tuning.frequency(midi: folded)
                if voice.weak { out.confidence = max(frame.confidence, thresholds.minConfidence) }
            } else {
                out.confidence = 0
            }
            return out
        }
    }
}
