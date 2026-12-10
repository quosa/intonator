import XCTest
@testable import IntonationCore

final class PlowThroughFollowerTests: XCTestCase {
    var synth = ToneSynth(sampleRate: sampleRate)

    private func note(_ id: String, _ midi: Int, beat: Double) -> ExpectedNote {
        let spelled = SpelledPitch.spelling(midi: midi, in: KeySignature(fifths: 0))
        return ExpectedNote(id: id, pitch: spelled, onsetBeat: beat, durationBeats: 1)
    }

    private func notes(_ midis: [Int]) -> [ExpectedNote] {
        midis.enumerated().map { note("n\($0.offset)", $0.element, beat: Double($0.offset)) }
    }

    private func run(_ notes: [ExpectedNote], _ samples: [Float]) -> [FollowerEvent] {
        let follower = PlowThroughFollower(notes: notes, hopSeconds: hopSeconds)
        var events: [FollowerEvent] = []
        let tracker = PitchTracker(configuration: trackerConfig)
        var i = 0
        while i < samples.count {          // stream like the app does, in buffer-sized chunks
            events += follower.process(tracker.process(Array(samples[i..<min(i + 1024, samples.count)])))
            i += 1024
        }
        return events + follower.finish()
    }

    /// A bowed note followed by a short pause.
    private func play(_ midi: Int, ms: Double = 400, cents: Double = 0, amplitude: Double = 0.3,
                               pause: Double = 40) -> [Float] {
        synth.bowed(centsTrack: synth.constant(cents, ms: ms), frequency: hz(midi), amplitude: amplitude, scratchMs: 20)
            + synth.silence(ms: pause)
    }

    private func graded(_ events: [FollowerEvent]) -> [Int: NoteResult] {
        var out: [Int: NoteResult] = [:]
        for case let .graded(i, r) in events { out[i] = r }
        return out
    }

    private func advances(_ events: [FollowerEvent]) -> [Int] {
        events.compactMap { if case let .advanced(to) = $0 { return to } else { return nil } }
    }

    private func wrongPitches(_ events: [FollowerEvent]) -> [(Int, Double)] {
        events.compactMap { if case let .wrongPitch(i, m) = $0 { return (i, m) } else { return nil } }
    }

    private func skipped(_ events: [FollowerEvent]) -> [Int] {
        events.compactMap { if case let .skipped(i) = $0 { return i } else { return nil } }
    }

    func testRightNotesAreGradedLikeWaitMode() {
        var s = play(Midi.a4)
        s += play(Midi.b4, cents: 30)
        let events = run(notes([Midi.a4, Midi.b4]), s)
        XCTAssertEqual(advances(events), [1, 2])
        let g = graded(events)
        XCTAssertEqual(g[0]?.overall, .good)
        XCTAssertEqual(g[1]?.pitchGrade, .wayOff)
        XCTAssertEqual(g[1]?.heldCents ?? .nan, 30, accuracy: 3)
        XCTAssertEqual(events.last, .finished)
        XCTAssertTrue(wrongPitches(events).isEmpty && skipped(events).isEmpty)
    }

    /// The point of the mode: a wrong note does not block, it is marked and the cursor moves on.
    func testWrongNoteIsMarkedAndTheCursorMovesOn() {
        var s = play(72)                       // C5 instead of A4
        s += play(Midi.b4)
        let events = run(notes([Midi.a4, Midi.b4]), s)
        let wrong = wrongPitches(events)
        XCTAssertEqual(wrong.count, 1)
        XCTAssertEqual(wrong.first?.0, 0)
        XCTAssertEqual(wrong.first?.1 ?? .nan, 72, accuracy: 0.3)          // above the target: "too high"
        XCTAssertEqual(advances(events), [1, 2])
        XCTAssertNil(graded(events)[0])
        XCTAssertEqual(graded(events)[1]?.overall, .good)
        XCTAssertEqual(events.last, .finished)
    }

    func testLowWrongNoteIsReportedBelowTheTarget() {
        let events = run(notes([Midi.b4]), play(Midi.a4))
        XCTAssertEqual(wrongPitches(events).first?.1 ?? .nan, 69, accuracy: 0.3)
        XCTAssertEqual(events.last, .finished)                              // a wrong last note still ends the piece
    }

    /// Playing the note after next means the one in between was skipped.
    func testSkippedNoteIsReported() {
        var s = play(Midi.a4)
        s += play(72)                          // C5, the third note
        let events = run(notes([Midi.a4, Midi.b4, 72]), s)
        XCTAssertEqual(skipped(events), [1])
        XCTAssertEqual(Set(graded(events).keys), [0, 2])
        XCTAssertTrue(wrongPitches(events).isEmpty)
        XCTAssertEqual(advances(events), [1, 3])
        XCTAssertEqual(events.last, .finished)
    }

    /// An E played 57 cents sharp (still settling after the bow starts) is a sharp E, not a flat F
    /// with the E skipped. Seen on a real recording, where the cursor jumped two notes.
    func testSharpNoteIsNotTakenForTheNextNote() {
        var s = play(52, cents: 57)
        s += play(53)
        let events = run(notes([52, 53]), s)
        XCTAssertTrue(skipped(events).isEmpty, "\(events)")
        XCTAssertEqual(advances(events), [1, 2])
        let g = graded(events)
        XCTAssertEqual(g[0]?.heldCents ?? .nan, 57, accuracy: 4)
        XCTAssertEqual(g[0]?.pitchGrade, .wayOff)
        XCTAssertEqual(g[1]?.overall, .good)
    }

    func testFlatNoteIsNotTakenForThePreviousNoteEither() {
        let events = run(notes([53, 54]), play(53, cents: -57) + play(54))
        XCTAssertTrue(skipped(events).isEmpty && wrongPitches(events).isEmpty, "\(events)")
        XCTAssertEqual(graded(events)[0]?.heldCents ?? .nan, -57, accuracy: 4)
    }

    /// ... but a D 92 cents sharp, nearly D#, is still a wrong note.
    func testVerySharpNoteIsStillWrong() {
        let events = run(notes([50, 52]), play(50, cents: 92) + play(52))
        XCTAssertEqual(wrongPitches(events).first?.0, 0)
        XCTAssertEqual(wrongPitches(events).first?.1 ?? .nan, 50.92, accuracy: 0.1)
        XCTAssertTrue(skipped(events).isEmpty)
    }

    /// Scratch and a pitch sweep before the string speaks (seen on a viola's open D) are not notes.
    func testAttackFragmentsAreIgnored() {
        var s = play(Midi.b4, ms: 130, pause: 25)
        s += play(Midi.cs5, ms: 150, pause: 25)
        s += play(Midi.d5, ms: 600)
        let events = run(notes([Midi.d5]), s)
        XCTAssertTrue(wrongPitches(events).isEmpty)
        XCTAssertEqual(graded(events)[0]?.overall, .good)
        XCTAssertEqual(events.last, .finished)
    }

    func testShortBurstIsNotANote() {
        XCTAssertTrue(run(notes([Midi.a4]), play(Midi.a4, ms: 120)).isEmpty)
        XCTAssertTrue(run(notes([Midi.a4]), synth.silence(ms: 500)).isEmpty)
    }

    /// The tracker reads the ringing of a low string an octave up after the bow lifts. That is
    /// not the next note and must not be reported as a wrong one.
    func testQuieterOctaveGhostAfterANoteIsIgnored() {
        var s = play(Midi.a4, ms: 800, pause: 10)
        s += play(Midi.a4 + 12, ms: 500, amplitude: 0.08, pause: 150)     // ghost: an octave up, quieter
        s += play(Midi.b4)
        let events = run(notes([Midi.a4, Midi.b4]), s)
        XCTAssertTrue(wrongPitches(events).isEmpty, "\(events)")
        XCTAssertEqual(Set(graded(events).keys), [0, 1])
        XCTAssertEqual(advances(events), [1, 2])
    }

    func testTwelfthGhostIsIgnoredToo() {
        var s = play(Midi.d4, ms: 800, pause: 10)
        s += play(Midi.d4 + 19, ms: 500, amplitude: 0.08, pause: 150)
        s += play((Midi.d4 + 2))
        let events = run(notes([Midi.d4, (Midi.d4 + 2)]), s)
        XCTAssertTrue(wrongPitches(events).isEmpty, "\(events)")
        XCTAssertEqual(Set(graded(events).keys), [0, 1])
    }

    /// An octave jump that is as loud as the note before is a real note, not a ghost.
    func testLoudOctaveLeapIsRealNote() {
        var s = play(Midi.a4, ms: 500)
        s += play(Midi.a4 + 12, ms: 500)
        let events = run(notes([Midi.a4, Midi.a4 + 12]), s)
        XCTAssertEqual(Set(graded(events).keys), [0, 1])
        XCTAssertTrue(wrongPitches(events).isEmpty)
    }

    /// A bow change in the middle of a long note comes out as the same pitch twice.
    func testRepeatedPitchIsABowChange() {
        var s = play(Midi.a4, ms: 500, pause: 40)
        s += play(Midi.a4, ms: 500, pause: 40)
        s += play(Midi.b4)
        let events = run(notes([Midi.a4, Midi.b4]), s)
        XCTAssertTrue(wrongPitches(events).isEmpty, "\(events)")
        XCTAssertEqual(Set(graded(events).keys), [0, 1])
        XCTAssertEqual(advances(events), [1, 2])
    }

    func testRepeatedNoteInTheScoreStillAdvances() {
        var s = play(Midi.a4, ms: 400)
        s += play(Midi.a4, ms: 400)
        let events = run(notes([Midi.a4, Midi.a4]), s)
        XCTAssertEqual(advances(events), [1, 2])
        XCTAssertEqual(Set(graded(events).keys), [0, 1])
        XCTAssertEqual(events.last, .finished)
    }

    func testWaitModeStillWaits() {
        // The strict follower is kept as it was: a wrong note does not move the cursor.
        let follower = WaitModeFollower(notes: notes([Midi.a4]), hopSeconds: hopSeconds)
        let tracker = PitchTracker(configuration: trackerConfig)
        var events = follower.process(tracker.process(play(72)))
        events += follower.finish()
        XCTAssertFalse(events.contains { if case .advanced = $0 { return true } else { return false } })
        XCTAssertEqual(follower.currentIndex, 0)
    }
}
