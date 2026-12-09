import XCTest
@testable import IntonationCore

final class SegmenterTests: XCTestCase {
    var synth = ToneSynth(sampleRate: sampleRate)

    private func segments(_ samples: [Float]) -> [Range<Int>] {
        NoteSegmenter.segment(frames(samples), hopSeconds: hopSeconds)
    }

    func testGapRepeatAndChange() {
        var s = synth.bowed(centsTrack: synth.constant(0, ms: 300), frequency: hz(Midi.a4), scratchMs: 20)
        s += synth.silence(ms: 40)
        s += synth.bowed(centsTrack: synth.constant(0, ms: 300), frequency: hz(Midi.a4), scratchMs: 20)  // repeated note
        s += synth.bowed(centsTrack: synth.constant(0, ms: 300), frequency: hz(Midi.d5))                 // change, no gap
        XCTAssertEqual(segments(s).count, 3)
    }

    func testScoopStaysOneNote() {
        let s = synth.bowed(centsTrack: track(synth.glide(from: -60, to: 0, ms: 150), synth.constant(0, ms: 400)),
                            frequency: hz(Midi.a4))
        XCTAssertEqual(segments(s).count, 1)
    }

    func testLateCorrectionStaysOneNote() {
        let s = synth.bowed(centsTrack: track(synth.constant(-40, ms: 200), synth.glide(from: -40, to: 0, ms: 20),
                                              synth.constant(0, ms: 400)),
                            frequency: hz(Midi.a4))
        XCTAssertEqual(segments(s).count, 1)
    }

    /// A step to a flat note (E to a flat F: about 58 cents) between two steady plateaus is a new note,
    /// whether quick or a portamento (G4 to F#4: 82 cents in 140 ms), while a slow glide or a smaller step is not.
    private func stepSignal(_ cents: Double, ms: Double) -> [Float] {
        synth.bowed(centsTrack: track(synth.constant(0, ms: 300), synth.glide(from: 0, to: cents, ms: ms),
                                      synth.constant(cents, ms: 300)),
                    frequency: hz(Midi.a4))
    }

    func testQuickStepToFlatNoteSplits() {
        XCTAssertEqual(segments(stepSignal(58, ms: 30)).count, 2)
    }

    func testPortamentoBetweenPlateausSplits() {
        XCTAssertEqual(segments(stepSignal(-82, ms: 140)).count, 2)
    }

    func testSmallQuickStepStaysOneNote() {
        XCTAssertEqual(segments(stepSignal(45, ms: 30)).count, 1)
    }

    func testSlowGlideStaysOneNote() {
        XCTAssertEqual(segments(stepSignal(58, ms: 300)).count, 1)
        XCTAssertEqual(segments(stepSignal(-58, ms: 250)).count, 1)
    }

    func testStepRuleCanBeDisabled() {
        var params = SegmenterParameters()
        params.stepCents = 0
        let s = NoteSegmenter.segment(frames(stepSignal(58, ms: 30)), hopSeconds: hopSeconds, parameters: params)
        XCTAssertEqual(s.count, 1)
    }

    func testWholeToneSlurSplits() {
        let s = synth.bowed(centsTrack: synth.constant(0, ms: 300), frequency: hz(Midi.d5))
            + synth.bowed(centsTrack: synth.constant(0, ms: 300), frequency: hz(Midi.e5))
        XCTAssertEqual(segments(s).count, 2)
    }

    func testSemitoneSlurSplits() {
        let s = synth.bowed(centsTrack: synth.constant(0, ms: 300), frequency: hz(Midi.cs5))
            + synth.bowed(centsTrack: synth.constant(0, ms: 300), frequency: hz(Midi.d5))
        XCTAssertEqual(segments(s).count, 2)
    }
}

final class WaitModeFollowerTests: XCTestCase {
    var synth = ToneSynth(sampleRate: sampleRate)

    private func note(_ id: String, _ step: SpelledPitch.Step, _ octave: Int, alter: Int = 0, beat: Double) -> ExpectedNote {
        ExpectedNote(id: id, pitch: SpelledPitch(step, alter: alter, octave: octave), onsetBeat: beat, durationBeats: 1)
    }

    private func run(_ notes: [ExpectedNote], _ samples: [Float]) -> [WaitModeFollower.Event] {
        let follower = WaitModeFollower(notes: notes, hopSeconds: hopSeconds)
        var events: [WaitModeFollower.Event] = []
        let tracker = PitchTracker(configuration: trackerConfig)
        var i = 0
        while i < samples.count {          // stream like the app does, in buffer-sized chunks
            events += follower.process(tracker.process(Array(samples[i..<min(i + 1024, samples.count)])))
            i += 1024
        }
        return events + follower.finish()
    }

    private func grades(_ events: [WaitModeFollower.Event]) -> [Int: NoteResult] {
        var out: [Int: NoteResult] = [:]
        for case let .graded(i, r) in events { out[i] = r }
        return out
    }

    /// Happy Birthday opening (D major): A A B A D, with the B played 30 cents sharp.
    func testHappyBirthdayOpening() {
        let notes = [note("n1", .a, 4, beat: 0), note("n2", .a, 4, beat: 0.75), note("n3", .b, 4, beat: 1),
                     note("n4", .a, 4, beat: 2), note("n5", .d, 5, beat: 3)]
        let played: [(Int, Double)] = [(Midi.a4, 0), (Midi.a4, 0), (Midi.b4, 30), (Midi.a4, 0), (Midi.d5, -5)]
        var s: [Float] = []
        for (midi, offset) in played {
            s += synth.bowed(centsTrack: synth.constant(offset, ms: 400), frequency: hz(midi), scratchMs: 20)
            s += synth.silence(ms: 40)
        }
        let events = run(notes, s)
        let advances = events.compactMap { (e) -> Int? in
            if case let .advanced(to) = e { return to }
            return nil
        }
        XCTAssertEqual(advances, [1, 2, 3, 4, 5])
        let g = grades(events)
        XCTAssertEqual(g.count, 5)
        XCTAssertEqual(g[2]?.pitchGrade, .wayOff)
        XCTAssertEqual(g[2]?.heldCents ?? .nan, 30, accuracy: 3)
        for i in [0, 1, 3, 4] { XCTAssertEqual(g[i]?.overall, .good, "note \(i)") }
        XCTAssertEqual(events.last, .finished)
        XCTAssertFalse(events.contains { (e) -> Bool in
            if case .wrongNote = e { return true }
            return false
        })
    }

    func testWrongNoteThenRightNote() {
        let notes = [note("n1", .a, 4, beat: 0)]
        var s = synth.bowed(centsTrack: synth.constant(0, ms: 300), frequency: hz(72))   // C5 instead of A4
        s += synth.silence(ms: 60)
        s += synth.bowed(centsTrack: synth.constant(0, ms: 400), frequency: hz(Midi.a4), scratchMs: 20)
        s += synth.silence(ms: 60)
        let events = run(notes, s)
        guard case let .wrongNote(index, played)? = events.first else {
            return XCTFail("expected a wrong note first, got \(events)")
        }
        XCTAssertEqual(index, 0)
        XCTAssertEqual(played, 72, accuracy: 0.1)
        XCTAssertTrue(events.contains(.advanced(to: 1)))
        XCTAssertEqual(grades(events)[0]?.overall, .good)
        XCTAssertEqual(events.last, .finished)
    }

    func testSlurredNotesWithoutGaps() {
        let notes = [note("n1", .d, 5, beat: 0), note("n2", .e, 5, beat: 1), note("n3", .f, 5, alter: 1, beat: 2)]
        var s: [Float] = []
        for midi in [Midi.d5, Midi.e5, 78] {
            s += synth.bowed(centsTrack: synth.constant(0, ms: 350), frequency: hz(midi))
        }
        s += synth.silence(ms: 60)
        let events = run(notes, s)
        XCTAssertEqual(grades(events).count, 3)
        XCTAssertEqual(events.last, .finished)
    }
}
