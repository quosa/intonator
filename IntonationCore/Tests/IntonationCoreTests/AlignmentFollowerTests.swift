import XCTest
@testable import IntonationCore

final class AlignmentFollowerTests: XCTestCase {
    var synth = ToneSynth(sampleRate: sampleRate)

    private func notes(_ midis: [Int]) -> [ExpectedNote] {
        midis.enumerated().map {
            ExpectedNote(id: "n\($0.offset)", pitch: SpelledPitch.spelling(midi: $0.element, in: KeySignature(fifths: 0)),
                         onsetBeat: Double($0.offset), durationBeats: 1)
        }
    }

    private func play(_ midi: Int, ms: Double = 500, cents: Double = 0, amplitude: Double = 0.3, pause: Double = 60) -> [Float] {
        synth.bowed(centsTrack: synth.constant(cents, ms: ms), frequency: hz(midi), amplitude: amplitude)
            + synth.silence(ms: pause)
    }

    /// Streams the samples through the tracker in app-sized chunks; `finishing` calls finish() at the end.
    private func run(_ expected: [Int], _ samples: [Float], finishing: Bool = true) -> [FollowerEvent] {
        let follower = AlignmentFollower(notes: notes(expected), hopSeconds: hopSeconds)
        let tracker = PitchTracker(configuration: trackerConfig)
        var events: [FollowerEvent] = []
        var i = 0
        while i < samples.count {
            events += follower.process(tracker.process(Array(samples[i..<min(i + 1024, samples.count)])))
            i += 1024
        }
        return finishing ? events + follower.finish() : events
    }

    /// The last event for each note: the alignment may revise a note, and the last word counts.
    private func final(_ events: [FollowerEvent]) -> [Int: FollowerEvent] {
        var out: [Int: FollowerEvent] = [:]
        for e in events {
            switch e {
            case .graded(let i, _), .wrongPitch(let i, _), .skipped(let i): out[i] = e
            default: break
            }
        }
        return out
    }

    private func result(_ e: FollowerEvent?) -> NoteResult? {
        if case let .graded(_, r)? = e { return r }
        return nil
    }

    private let lead: [Float] = []

    func testNotesInOrderAreGradedAndTheCursorFollows() {
        let scale = [48, 50, 52, 53, 55]
        let events = run(scale, synth.silence(ms: 300) + scale.flatMap { play($0) })
        let f = final(events)
        for j in 0..<5 { XCTAssertEqual(result(f[j])?.overall, .good, "note \(j): \(String(describing: f[j]))") }
        let advances = events.compactMap { if case let .advanced(to) = $0 { return to } else { return nil } }
        XCTAssertEqual(advances.last, 5)
        XCTAssertEqual(advances, advances.sorted())
        XCTAssertEqual(events.last, .finished)
    }

    func testTheCursorMovesWhileTheNoteIsStillSounding() {
        // 350 ms into a one second note: the cursor has moved on, but the note is not graded until it ends
        let events = run([48, 50], synth.silence(ms: 300) + play(48, ms: 350, pause: 0), finishing: false)
        XCTAssertTrue(events.contains(.advanced(to: 1)))
        XCTAssertTrue(final(events).isEmpty)
    }

    func testFinishGradesTheNoteStillSounding() {
        let events = run([48], synth.silence(ms: 300) + play(48, ms: 600, pause: 0))
        XCTAssertEqual(result(final(events)[0])?.overall, .good)
        XCTAssertEqual(events.last, .finished)
    }

    /// The point of plowing through: a wrong note is marked and the cursor moves on, with the played pitch known.
    func testAWrongNoteIsMarkedWithItsPitchAndTheCursorMovesOn() {
        let events = run([57, 59, 61], synth.silence(ms: 300) + play(58) + play(59) + play(61))
        guard case let .wrongPitch(0, played)? = final(events)[0] else { return XCTFail("\(events)") }
        XCTAssertEqual(played, 58, accuracy: 0.3)
        XCTAssertEqual(result(final(events)[1])?.overall, .good)
        XCTAssertEqual(result(final(events)[2])?.overall, .good)
    }

    func testASkippedNoteIsReported() {
        let events = run([48, 50, 52, 53, 55], synth.silence(ms: 300) + [48, 50, 53, 55].flatMap { play($0) })
        let f = final(events)
        XCTAssertEqual(f[2], .skipped(noteIndex: 2))
        XCTAssertEqual(Set(f.keys), [0, 1, 2, 3, 4])
    }

    /// A strayed sound between two notes must not shift the notes after it.
    func testAStrayNoteDoesNotShiftTheRest() {
        let events = run([48, 50, 52, 53], synth.silence(ms: 300) + play(48) + play(50) + play(61, ms: 300) + play(52) + play(53))
        let f = final(events)
        for j in 0..<4 { XCTAssertEqual(result(f[j])?.overall, .good, "note \(j): \(String(describing: f[j]))") }
    }

    /// An E played 57 cents sharp is a sharp E (graded way off), not a skipped note.
    func testASharpNoteStaysItself() {
        let events = run([52, 53], synth.silence(ms: 300) + play(52, cents: 57) + play(53))
        let f = final(events)
        XCTAssertEqual(result(f[0])?.heldCents ?? .nan, 57, accuracy: 6)
        XCTAssertEqual(result(f[0])?.pitchGrade, .wayOff)
        XCTAssertEqual(result(f[1])?.overall, .good)
    }

    /// ... and a note 92 cents sharp is still its note, graded, not a wrong note: that needs a full semitone.
    func testANoteJustUnderASemitoneOffIsGradedNotWrong() {
        let events = run([48, 50, 52], synth.silence(ms: 300) + play(48) + play(50, cents: 92) + play(52))
        let f = final(events)
        XCTAssertEqual(result(f[1])?.pitchGrade, .wayOff)
        XCTAssertEqual(result(f[1])?.heldCents ?? .nan, 92, accuracy: 8)
    }

    /// The tracker's octave ghost right after a note: absorbed, the note keeps its pitch and its place.
    func testAnOctaveGhostIsAbsorbed() {
        let events = run([48, 50, 52], synth.silence(ms: 300) + play(48) + play(50, pause: 10)
                         + play(50 + 12, ms: 400, amplitude: 0.04) + play(52))
        let f = final(events)
        for j in 0..<3 { XCTAssertEqual(result(f[j])?.overall, .good, "note \(j): \(String(describing: f[j]))") }
    }

    /// A repeated pitch in one bow, only a dip in the level between the two notes.
    func testARepeatedPitchIsTwoNotes() {
        let tone = synth.bowed(centsTrack: synth.constant(0, ms: 1000), frequency: hz(57))
        let dipped = tone.enumerated().map { (i, s) -> Float in
            let t = Double(i) / sampleRate
            return s * Float(1 - 0.95 * exp(-pow((t - 0.5) / 0.03, 2)))
        }
        let events = run([57, 57], synth.silence(ms: 300) + dipped + synth.silence(ms: 300))
        let f = final(events)
        XCTAssertEqual(result(f[0])?.overall, .good)
        XCTAssertEqual(result(f[1])?.overall, .good)
    }

    func testNotesNotReachedYetAreLeftAlone() {
        let events = run([48, 50, 52, 53, 55], synth.silence(ms: 300) + play(48) + play(50))
        XCTAssertEqual(Set(final(events).keys), [0, 1])
        XCTAssertFalse(events.contains(.finished))
    }

    /// Steady playing is reported once per note, not again each time the stream grows and the voice edges move.
    func testEachNoteIsReportedOnce() {
        let scale = [48, 50, 52, 53, 55, 57, 59, 60]
        let events = run(scale, synth.silence(ms: 300) + scale.flatMap { play($0, ms: 600) })
        let reported = events.compactMap { e -> Int? in
            switch e {
            case .graded(let i, _), .wrongPitch(let i, _): return i
            default: return nil
            }
        }
        XCTAssertEqual(reported.sorted(), Array(0..<8), "\(reported)")
    }

    func testSilenceDoesNothing() {
        XCTAssertTrue(run([48, 50], synth.silence(ms: 2000)).isEmpty)
    }

    func testResultsAreSameWhateverTheChunkSize() {
        // the follower re-analyses on a timer of frames, so how the audio arrives must not change the answer
        let samples = synth.silence(ms: 300) + [48, 50, 52].flatMap { play($0) }
        let a = final(run([48, 50, 52], samples))
        let b = final({ () -> [FollowerEvent] in
            let follower = AlignmentFollower(notes: notes([48, 50, 52]), hopSeconds: hopSeconds)
            let tracker = PitchTracker(configuration: trackerConfig)
            var events: [FollowerEvent] = []
            var i = 0
            while i < samples.count {
                events += follower.process(tracker.process(Array(samples[i..<min(i + 333, samples.count)])))
                i += 333
            }
            return events + follower.finish()
        }())
        XCTAssertEqual(Set(a.keys), Set(b.keys))
        for j in a.keys { XCTAssertEqual(result(a[j])?.overall, result(b[j])?.overall) }
    }
}
