import Foundation

/// Follows a score note by note, waiting for each note to be played (no timing feedback).
///
/// The cursor advances as soon as the expected note is held steadily; the note is graded
/// when it ends, so the grade covers its whole length, including how it was approached.
public final class WaitModeFollower {
    public enum Event: Equatable, Sendable {
        /// The cursor moved; `to` is the index of the next expected note (== notes.count when done).
        case advanced(to: Int)
        /// A note finished and was graded.
        case graded(noteIndex: Int, result: NoteResult)
        /// A steady note was played that is not the expected one; the cursor stays.
        case wrongNote(noteIndex: Int, playedMidi: Double)
        /// The last note has been graded.
        case finished
    }

    public struct Parameters: Equatable, Sendable {
        /// A pitch within this many cents of the target counts as the expected note.
        public var acceptCents: Double = 50
        /// ... when held this long.
        public var acceptMs: Double = 100
        /// Shorter non-matching notes are ignored rather than reported as wrong.
        public var wrongNoteMinMs: Double = 100

        public init() {}
    }

    public let notes: [ExpectedNote]
    public var tuning: Tuning
    public var thresholds: GradingThresholds
    public let parameters: Parameters
    public private(set) var currentIndex = 0

    private let segmenter: NoteSegmenter
    private let hopSeconds: Double
    private let acceptFrames: Int
    private var acceptedFor: [Int: Int] = [:]      // segment start frame -> note index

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
        self.acceptFrames = max(1, Int((parameters.acceptMs / (hopSeconds * 1000)).rounded()))
    }

    public var isFinished: Bool { currentIndex >= notes.count && acceptedFor.isEmpty }

    public func process(_ frames: [PitchFrame]) -> [Event] {
        var events: [Event] = []
        for frame in frames {
            for range in segmenter.append(frame) {
                events += handleClosed(range)
            }
            events += checkAcceptance()
        }
        return events
    }

    /// Ends the stream (e.g. the player pressed stop); grades a note still sounding.
    public func finish() -> [Event] {
        segmenter.finish().flatMap { handleClosed($0) }
    }

    private func checkAcceptance() -> [Event] {
        guard currentIndex < notes.count,
              let start = segmenter.openSegmentStart,
              acceptedFor[start] == nil else { return [] }
        let frames = segmenter.frames
        let end = frames.count
        guard end - start >= acceptFrames else { return [] }
        let target = tuning.frequency(midi: Double(notes[currentIndex].midi))
        let window = frames[(end - acceptFrames)..<end]
        let matches = window.allSatisfy {
            $0.isVoiced(minConfidence: thresholds.minConfidence)
                && abs(cents($0.frequency, relativeTo: target)) <= parameters.acceptCents
        }
        guard matches else { return [] }
        acceptedFor[start] = currentIndex
        currentIndex += 1
        return [.advanced(to: currentIndex)]
    }

    private func handleClosed(_ range: Range<Int>) -> [Event] {
        let frames = Array(segmenter.frames[range])
        if let noteIndex = acceptedFor.removeValue(forKey: range.lowerBound) {
            let note = notes[noteIndex]
            let result = NoteAnalyzer.analyze(frames: frames,
                                              targetFrequency: tuning.frequency(midi: Double(note.midi)),
                                              pizzicato: note.flags.contains(.pizzicato),
                                              thresholds: thresholds)
            var events: [Event] = [.graded(noteIndex: noteIndex, result: result)]
            if noteIndex == notes.count - 1 { events.append(.finished) }
            return events
        }
        guard currentIndex < notes.count else { return [] }
        let voiced = frames.filter { $0.isVoiced(minConfidence: thresholds.minConfidence) }
        guard Double(voiced.count) * hopSeconds * 1000 >= parameters.wrongNoteMinMs else { return [] }
        let played = NoteAnalyzer.median(voiced.map { tuning.midi(frequency: $0.frequency) })
        return [.wrongNote(noteIndex: currentIndex, playedMidi: played)]
    }
}
