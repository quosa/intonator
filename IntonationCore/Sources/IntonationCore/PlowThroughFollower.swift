import Foundation

/// Follows a score by plowing through it: any note the player holds moves the cursor on to the
/// next expected note, whether or not it was the right one. For beginners who cannot find the
/// note yet, so waiting for it only makes them stop. (`WaitModeFollower` is the strict version.)
///
/// - A note near the expected one is graded like in wait mode.
/// - A different pitch is reported as `.wrongPitch` (with the played pitch, so the app can say
///   high or low) and the cursor moves on.
/// - A pitch that fits one of the next expected notes better means the notes in between were
///   skipped: `.skipped`, then the matched note is graded.
/// - Noise is ignored: sounds too short to be a note (bow scratch at the attack), a quieter octave
///   or twelfth right after a note (the tracker's ghost of a decaying low string), and a repeat of
///   the previous pitch (a bow change within a long note).
public final class PlowThroughFollower: ScoreFollower {
    public struct Parameters: Equatable, Sendable {
        /// A pitch within this many cents of a note ahead of the cursor counts as that note (a skip).
        public var acceptCents: Double = 50
        /// The expected note gets a wider window. Neighbouring notes of a scale are only 100 cents apart,
        /// so an E played 57 cents sharp must not be taken for a flat F with the E skipped; it is a
        /// sharp E, graded as such. Further away than this the pitch is a wrong note, or a skip.
        public var cursorCents: Double = 70
        /// A sound must hold a steady pitch this long to count as a note at all. Shorter ones are
        /// bow scratch or release thumps.
        public var acceptMs: Double = 200
        /// "Steady": all frames of the window within this many cents of each other.
        public var steadyCents: Double = 60
        /// How many notes ahead a played pitch is looked for when it is not the expected note.
        public var lookahead: Int = 2
        /// A quieter octave / twelfth / double octave (+- 12, 19, 24 semitones, within `ghostCents`)
        /// of the previous note, starting within this long after it ended, is the tracker's ghost.
        public var ghostWindowMs: Double = 800
        public var ghostCents: Double = 60
        /// ... and at most this fraction of the previous note's peak level.
        public var ghostLevelRatio: Double = 0.7
        /// A repeat of the previous pitch within this long, when it is not the next expected note,
        /// is the same note re-bowed.
        public var repeatWindowMs: Double = 600

        public init() {}
    }

    public let notes: [ExpectedNote]
    public var tuning: Tuning
    public var thresholds: GradingThresholds
    public let parameters: Parameters
    public private(set) var currentIndex = 0

    private enum Disposition {
        case right(Int)
        case wrong(Int)
        case ignored
    }

    private let segmenter: NoteSegmenter
    private let hopSeconds: Double
    private let acceptFrames: Int
    private var dispositions: [Int: Disposition] = [:]          // segment start frame -> what it was
    private var lastNote: (midi: Double, endFrame: Int, peak: Double)?

    public init(notes: [ExpectedNote], tuning: Tuning = Tuning(),
                thresholds: GradingThresholds = GradingThresholds(),
                parameters: Parameters = Parameters(),
                segmenterParameters: SegmenterParameters = SegmenterParameters(),
                hopSeconds: Double) {
        self.notes = notes.filter(\.isGraded)
        self.tuning = tuning
        self.thresholds = thresholds
        self.parameters = parameters
        self.hopSeconds = hopSeconds
        self.segmenter = NoteSegmenter(parameters: segmenterParameters, hopSeconds: hopSeconds)
        self.acceptFrames = max(2, Int((parameters.acceptMs / (hopSeconds * 1000)).rounded()))
    }

    public func process(_ frames: [PitchFrame]) -> [FollowerEvent] {
        var events: [FollowerEvent] = []
        for frame in frames {
            for range in segmenter.append(frame) {
                events += handleClosed(range)
            }
            events += checkOpenSegment()
        }
        return events
    }

    public func finish() -> [FollowerEvent] {
        segmenter.finish().flatMap { handleClosed($0) }
    }

    // MARK: A sound that has lasted long enough

    private func checkOpenSegment() -> [FollowerEvent] {
        guard currentIndex < notes.count,
              let start = segmenter.openSegmentStart,
              dispositions[start] == nil else { return [] }
        let frames = segmenter.frames
        let end = frames.count
        guard end - start >= acceptFrames else { return [] }
        let window = Array(frames[(end - acceptFrames)..<end])
        guard window.allSatisfy({ $0.isVoiced(minConfidence: thresholds.minConfidence) }) else { return [] }
        let midis = window.map { tuning.midi(frequency: $0.frequency) }
        guard (midis.max()! - midis.min()!) * 100 <= parameters.steadyCents else { return [] }   // still sliding or wobbling
        let played = NoteAnalyzer.median(midis)
        let peak = frames[start..<end].map(\.rms).max() ?? 0

        if isGhost(played: played, start: start, peak: peak) || isRepeat(played: played, start: start) {
            dispositions[start] = .ignored
            return []
        }

        // Which expected note is this? The current one, else one of the next few (the ones
        // in between were skipped), else it is simply the wrong note.
        var match: Int?
        var best = Double.infinity
        for k in 0...parameters.lookahead where currentIndex + k < notes.count {
            let cents = abs(played - Double(notes[currentIndex + k].midi)) * 100
            if k == 0 && cents <= parameters.cursorCents {
                match = currentIndex                // the expected note, however sharp or flat, wins
                break
            }
            if k > 0 && cents <= parameters.acceptCents && cents < best - 1e-9 {
                match = currentIndex + k
                best = cents
            }
        }
        if let m = match {
            var events: [FollowerEvent] = (currentIndex..<m).map { .skipped(noteIndex: $0) }
            dispositions[start] = .right(m)
            currentIndex = m + 1
            events.append(.advanced(to: currentIndex))
            return events
        }
        dispositions[start] = .wrong(currentIndex)
        let index = currentIndex
        currentIndex += 1
        return [.wrongPitch(noteIndex: index, playedMidi: played), .advanced(to: currentIndex)]
    }

    private func isGhost(played: Double, start: Int, peak: Double) -> Bool {
        guard let last = lastNote,
              Double(start - last.endFrame) * hopSeconds * 1000 <= parameters.ghostWindowMs,
              peak <= last.peak * parameters.ghostLevelRatio else { return false }
        let d = abs(played - last.midi)
        return [12.0, 19.02, 24.0].contains { abs(d - $0) * 100 <= parameters.ghostCents }
    }

    private func isRepeat(played: Double, start: Int) -> Bool {
        guard let last = lastNote,
              Double(start - last.endFrame) * hopSeconds * 1000 <= parameters.repeatWindowMs,
              abs(played - last.midi) * 100 <= parameters.acceptCents else { return false }
        // Not a repeat if the score really asks for this pitch next.
        for k in 0...parameters.lookahead where currentIndex + k < notes.count {
            if abs(played - Double(notes[currentIndex + k].midi)) * 100 <= parameters.acceptCents { return false }
        }
        return true
    }

    // MARK: A sound that has ended

    private func handleClosed(_ range: Range<Int>) -> [FollowerEvent] {
        guard let disposition = dispositions.removeValue(forKey: range.lowerBound) else { return [] }
        let frames = Array(segmenter.frames[range])
        switch disposition {
        case .ignored:
            return []
        case .wrong(let index):
            remember(frames: frames, range: range)
            return index == notes.count - 1 ? [.finished] : []
        case .right(let index):
            remember(frames: frames, range: range)
            let note = notes[index]
            let result = NoteAnalyzer.analyze(frames: frames,
                                              targetFrequency: tuning.frequency(midi: Double(note.midi)),
                                              pizzicato: note.flags.contains(.pizzicato),
                                              thresholds: thresholds)
            var events: [FollowerEvent] = [.graded(noteIndex: index, result: result)]
            if index == notes.count - 1 { events.append(.finished) }
            return events
        }
    }

    private func remember(frames: [PitchFrame], range: Range<Int>) {
        let voiced = frames.filter { $0.isVoiced(minConfidence: thresholds.minConfidence) }
        guard !voiced.isEmpty else { return }
        lastNote = (NoteAnalyzer.median(voiced.map { tuning.midi(frequency: $0.frequency) }),
                    range.upperBound, frames.map(\.rms).max() ?? 0)
    }
}
