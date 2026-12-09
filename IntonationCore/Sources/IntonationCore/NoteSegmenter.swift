import Foundation

public struct SegmenterParameters: Equatable, Sendable {
    public var minConfidence: Double = 0.80
    /// A run of non-clear frames (bow change, silence, rest) at least this long ends a note.
    public var gapMs: Double = 20
    /// A steady pitch at least this far from the current note starts a new note (slurs).
    public var changeCents: Double = 70
    public var changeMs: Double = 40
    public var minNoteMs: Double = 60
    /// Two steady plateaus (`plateauMs` long, within `plateauCents`) more than `stepCents` apart, joined
    /// by a transition of at most `transitionMs`, are two notes, even when the pitch moved less than
    /// `changeCents` (a flat F after E is only about 55 to 75 cents away) or the move was a quick
    /// portamento (G4 to F#4 in about 140 ms). A scoop has no steady first plateau, so it stays one
    /// note. 0 disables it.
    public var stepCents: Double = 55
    public var plateauMs: Double = 70
    public var plateauCents: Double = 12
    public var transitionMs: Double = 230

    public init() {}
}

/// Splits a stream of pitch frames into played notes.
///
/// A note ends at a run of non-clear frames (bow change, silence, rest) or when the pitch
/// jumps to a new steady value (a slurred note change), or moves between two steady plateaus
/// `stepCents` or more apart. Small or slow glides inside a note (scoops, late corrections) stay in one note.
public final class NoteSegmenter {
    public let parameters: SegmenterParameters
    /// Every frame appended so far; segment ranges index into this array.
    public private(set) var frames: [PitchFrame] = []

    private let gapFrames: Int
    private let changeFrames: Int
    private let minNoteFrames: Int
    private let plateauFrames: Int
    private let transitionFrames: Int

    private var inNote = false
    private var start = 0
    private var badRun = 0
    private var reference: Double?          // MIDI of the current note, once established
    private var history: [(index: Int, midi: Double)] = []
    private var lastPlateau: Double?        // median of the previous steady plateau of this note
    private var lastPlateauEnd = 0          // history.count when it was last seen
    private var inPlateau = false

    public init(parameters: SegmenterParameters = SegmenterParameters(), hopSeconds: Double) {
        self.parameters = parameters
        let hopMs = hopSeconds * 1000
        gapFrames = max(1, Int((parameters.gapMs / hopMs).rounded()))
        changeFrames = max(1, Int((parameters.changeMs / hopMs).rounded()))
        minNoteFrames = max(1, Int((parameters.minNoteMs / hopMs).rounded()))
        plateauFrames = max(2, Int((parameters.plateauMs / hopMs).rounded()))
        transitionFrames = max(1, Int((parameters.transitionMs / hopMs).rounded()))
    }

    /// Start index of the note currently sounding, if any.
    public var openSegmentStart: Int? { inNote ? start : nil }

    /// Appends one frame; returns the notes that ended with it (frame index ranges).
    public func append(_ frame: PitchFrame) -> [Range<Int>] {
        frames.append(frame)
        let k = frames.count - 1
        var closed: [Range<Int>] = []
        let good = frame.isVoiced(minConfidence: parameters.minConfidence)

        guard inNote else {
            if good { begin(at: k, history: [(k, midi(of: frame))]) }
            return closed
        }

        guard good else {
            badRun += 1
            if badRun >= gapFrames {
                close(end: k - badRun + 1, into: &closed)
                inNote = false
            }
            return closed
        }

        badRun = 0
        history.append((k, midi(of: frame)))
        if reference == nil && history.count >= minNoteFrames {
            reference = recentMedian(minNoteFrames)
        }
        if let ref = reference, history.count > changeFrames {
            let recent = history.suffix(changeFrames)
            let midis = recent.map { $0.midi }
            let allFar = midis.allSatisfy { abs($0 - ref) * 100 > parameters.changeCents }
            let spread = (midis.max()! - midis.min()!) * 100
            if allFar && spread < parameters.changeCents {
                let newStart = recent.first!.index
                close(end: newStart, into: &closed)
                begin(at: newStart, history: Array(recent))
                return closed
            }
            if parameters.stepCents > 0 && history.count >= plateauFrames {
                let window = history.suffix(plateauFrames).map { $0.midi }
                if (window.max()! - window.min()!) * 100 < parameters.plateauCents {     // steady for plateauMs
                    let med = NoteAnalyzer.median(window)
                    if !inPlateau, let last = lastPlateau,
                       history.count - lastPlateauEnd <= transitionFrames + plateauFrames,
                       abs(med - last) * 100 > parameters.stepCents {
                        let newStart = history[history.count - plateauFrames].index
                        close(end: newStart, into: &closed)
                        begin(at: newStart, history: Array(history.suffix(plateauFrames)))
                        return closed
                    }
                    inPlateau = true
                    lastPlateau = med
                    lastPlateauEnd = history.count
                } else {
                    inPlateau = false
                }
            }
            if history.count % minNoteFrames == 0 {
                reference = recentMedian(minNoteFrames)
            }
        }
        return closed
    }

    public func append(contentsOf newFrames: [PitchFrame]) -> [Range<Int>] {
        newFrames.flatMap { append($0) }
    }

    /// Ends the stream; returns the note that was still sounding, if long enough.
    public func finish() -> [Range<Int>] {
        var closed: [Range<Int>] = []
        if inNote {
            close(end: frames.count - badRun, into: &closed)
            inNote = false
        }
        return closed
    }

    /// Convenience: segment a complete frame list.
    public static func segment(_ frames: [PitchFrame], hopSeconds: Double,
                               parameters: SegmenterParameters = SegmenterParameters()) -> [Range<Int>] {
        let s = NoteSegmenter(parameters: parameters, hopSeconds: hopSeconds)
        return s.append(contentsOf: frames) + s.finish()
    }

    private func begin(at index: Int, history: [(index: Int, midi: Double)]) {
        inNote = true
        start = index
        badRun = 0
        reference = nil
        lastPlateau = nil
        lastPlateauEnd = 0
        inPlateau = false
        self.history = history
    }

    private func close(end: Int, into closed: inout [Range<Int>]) {
        if end - start >= minNoteFrames {
            closed.append(start..<end)
        }
    }

    private func recentMedian(_ count: Int) -> Double {
        NoteAnalyzer.median(history.suffix(count).map { $0.midi })
    }

    private func midi(of frame: PitchFrame) -> Double {
        69 + 12 * log2(frame.frequency / 440)
    }
}
