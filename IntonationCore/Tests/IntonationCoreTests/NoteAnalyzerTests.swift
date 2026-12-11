import XCTest
@testable import IntonationCore

/// Synthetic notes with known pitch behaviour. Mirrors tools/prototype/proto.py.
final class NoteAnalyzerTests: XCTestCase {
    var synth = ToneSynth(sampleRate: sampleRate)

    func testSteadyNoteHeldPitch() {
        for offset in [0.0, 7, -12, 30] {
            let r = analyze(synth.bowed(centsTrack: synth.constant(offset, ms: 500), frequency: hz(Midi.a4)), midi: Midi.a4)
            XCTAssertEqual(r.heldCents ?? .nan, offset, accuracy: 2, "offset \(offset)")
            XCTAssertEqual(r.approach, .clean)
        }
    }

    func testPitchGrades() {
        let good = analyze(synth.bowed(centsTrack: synth.constant(7, ms: 500), frequency: hz(Midi.a4)), midi: Midi.a4)
        let slight = analyze(synth.bowed(centsTrack: synth.constant(-18, ms: 500), frequency: hz(Midi.a4)), midi: Midi.a4)
        let bad = analyze(synth.bowed(centsTrack: synth.constant(35, ms: 500), frequency: hz(Midi.a4)), midi: Midi.a4)
        XCTAssertEqual(good.pitchGrade, .good)
        XCTAssertEqual(slight.pitchGrade, .slightlyOff)
        XCTAssertEqual(bad.pitchGrade, .wayOff)
        XCTAssertEqual(bad.overall, .wayOff)
    }

    func testBowScratchIsNotAScoop() {
        let r = analyze(synth.bowed(centsTrack: synth.constant(0, ms: 500), frequency: hz(Midi.a4), scratchMs: 40), midi: Midi.a4)
        XCTAssertEqual(r.approach, .clean)
        XCTAssertEqual(r.heldCents ?? .nan, 0, accuracy: 2)
        XCTAssertEqual(r.overall, .good)
    }

    func testScoopFromBelow() {
        let r = analyze(synth.bowed(centsTrack: track(synth.glide(from: -60, to: 0, ms: 150), synth.constant(0, ms: 450)),
                                    frequency: hz(Midi.a4), scratchMs: 20), midi: Midi.a4)
        XCTAssertEqual(r.approach, .scoop)
        XCTAssertGreaterThan(r.settleMs, 80)
        XCTAssertLessThan(r.settleMs, 160)
        XCTAssertLessThan(r.startCents ?? 0, -30)
        XCTAssertEqual(r.heldCents ?? .nan, 0, accuracy: 2)
        XCTAssertEqual(r.pitchGrade, .good)
        XCTAssertGreaterThanOrEqual(r.approachGrade, .slightlyOff)
    }

    func testScoopFromAbove() {
        let r = analyze(synth.bowed(centsTrack: track(synth.glide(from: 50, to: 0, ms: 200), synth.constant(0, ms: 400)),
                                    frequency: hz(Midi.a4), scratchMs: 20), midi: Midi.a4)
        XCTAssertEqual(r.approach, .scoop)
        XCTAssertGreaterThan(r.startCents ?? 0, 15)
    }

    func testSlowGlideIsScoopNotLateCorrection() {
        let r = analyze(synth.bowed(centsTrack: track(synth.glide(from: -60, to: 0, ms: 300), synth.constant(0, ms: 400)),
                                    frequency: hz(Midi.a4)), midi: Midi.a4)
        XCTAssertEqual(r.approach, .scoop)
        XCTAssertEqual(r.approachGrade, .wayOff)
    }

    func testQuickFixIsClean() {
        let r = analyze(synth.bowed(centsTrack: track(synth.glide(from: -60, to: 0, ms: 40), synth.constant(0, ms: 450)),
                                    frequency: hz(Midi.a4)), midi: Midi.a4)
        XCTAssertEqual(r.approach, .clean)
    }

    func testLateCorrection() {
        let r = analyze(synth.bowed(centsTrack: track(synth.constant(-40, ms: 200), synth.glide(from: -40, to: 0, ms: 20),
                                                      synth.constant(0, ms: 400)),
                                    frequency: hz(Midi.a4)), midi: Midi.a4)
        XCTAssertEqual(r.approach, .lateCorrection)
        XCTAssertEqual(r.wrongPlateauCents ?? .nan, -40, accuracy: 3)
        XCTAssertEqual(r.heldCents ?? .nan, 0, accuracy: 2)
        XCTAssertEqual(r.approachGrade, .wayOff)
    }

    func testDrift() {
        let r = analyze(synth.bowed(centsTrack: track(synth.constant(0, ms: 350), synth.glide(from: 0, to: -35, ms: 100),
                                                      synth.constant(-35, ms: 200)),
                                    frequency: hz(Midi.a4)), midi: Midi.a4)
        XCTAssertEqual(r.heldCents ?? .nan, 0, accuracy: 2)
        XCTAssertLessThan(r.driftCents ?? 0, -20)
        XCTAssertGreaterThanOrEqual(r.steadinessGrade, .slightlyOff)
    }

    func testWobbleIsUnsteady() {
        let r = analyze(synth.bowed(centsTrack: synth.wobble(depth: 20, rateHz: 6, ms: 600), frequency: hz(Midi.a4)), midi: Midi.a4)
        XCTAssertEqual(r.steadinessGrade, .wayOff)
        XCTAssertEqual(r.overall, .wayOff)
    }

    /// A few frames at a subharmonic (seen near bow releases on real recordings) must not make a steady note unsteady.
    func testTrackerGlitchFramesAreIgnoredForSteadiness() {
        var f = frames(synth.bowed(centsTrack: synth.constant(0, ms: 600), frequency: hz(Midi.a4)))
        for i in [f.count - 40, f.count - 39, f.count - 20, f.count - 19, f.count - 18] { f[i].frequency /= 3 }
        let r = NoteAnalyzer.analyze(frames: f, targetFrequency: hz(Midi.a4))
        XCTAssertLessThan(r.steadinessCents, 3)
        XCTAssertEqual(r.steadinessGrade, .good)
    }

    private func analyzeBeginner(_ samples: [Float], midi: Int) -> NoteResult {
        NoteAnalyzer.analyze(frames: frames(samples), targetFrequency: hz(midi), thresholds: .beginner)
    }

    /// Starts on pitch, wanders +-25 cents for half a second, then settles: a scoop by the standard thresholds, a
    /// wobbly start (no approach problem) for a beginner.
    func testWobblyStartOnPitchIsNotAScoopForABeginner() {
        let s = synth.bowed(centsTrack: track(synth.constant(0, ms: 100), synth.wobble(depth: 25, rateHz: 5, ms: 400), synth.constant(0, ms: 600)),
                            frequency: hz(Midi.a4))
        let standard = analyze(s, midi: Midi.a4)
        XCTAssertEqual(standard.approach, .scoop)
        XCTAssertEqual(standard.approachGrade, .wayOff)
        let beginner = analyzeBeginner(s, midi: Midi.a4)
        XCTAssertEqual(beginner.approach, .clean)
        XCTAssertEqual(beginner.approachGrade, .good)
    }

    func testARealSlideIsStillAScoopForABeginner() {
        let slide = synth.bowed(centsTrack: track(synth.glide(from: -45, to: 0, ms: 400), synth.constant(0, ms: 600)),
                                frequency: hz(Midi.a4))
        let r = analyzeBeginner(slide, midi: Midi.a4)
        XCTAssertEqual(r.approach, .scoop)
        XCTAssertEqual(r.approachGrade, .slightlyOff)             // 250 to 500 ms
        let slow = synth.bowed(centsTrack: track(synth.glide(from: -45, to: 0, ms: 800), synth.constant(0, ms: 600)),
                               frequency: hz(Midi.a4))
        XCTAssertEqual(analyzeBeginner(slow, midi: Midi.a4).approachGrade, .wayOff)
    }

    func testNoisySteadyNote() {
        let r = analyze(synth.bowed(centsTrack: synth.constant(-8, ms: 500), frequency: hz(Midi.a4), scratchMs: 30, noiseDB: -25),
                        midi: Midi.a4)
        XCTAssertEqual(r.heldCents ?? .nan, -8, accuracy: 3)
        XCTAssertEqual(r.approach, .clean)
    }

    func testViolaLowCWithScratch() {
        let r = analyze(synth.bowed(centsTrack: synth.constant(10, ms: 500), frequency: hz(Midi.c3), scratchMs: 40), midi: Midi.c3)
        XCTAssertEqual(r.heldCents ?? .nan, 10, accuracy: 2)
        XCTAssertEqual(r.approach, .clean)
    }

    func testPizzicato() {
        let r = analyze(synth.plucked(frequency: hz(Midi.d4), ms: 500), midi: Midi.d4, pizzicato: true)
        XCTAssertEqual(r.approach, .pizzicato)
        XCTAssertEqual(r.heldCents ?? .nan, 0, accuracy: 3)
        XCTAssertEqual(r.overall, .good)
    }

    func testSilenceIsNotHeard() {
        let r = analyze(synth.silence(ms: 300), midi: Midi.a4)
        XCTAssertFalse(r.heard)
    }

    func testHelpers() {
        XCTAssertEqual(NoteAnalyzer.median([3, 1, 2]), 2)
        XCTAssertEqual(NoteAnalyzer.median([4, 1, 2, 3]), 2.5)
        XCTAssertEqual(NoteAnalyzer.medianFilter([0, 0, 100, 0, 0, 0], width: 5), [0, 0, 0, 0, 0, 0])
        let run = NoteAnalyzer.longestBandRun([50, 40, 0, 1, 2, 3, 80], band: 5)
        XCTAssertEqual(run.0, 2)
        XCTAssertEqual(run.1, 6)
        XCTAssertEqual(NoteAnalyzer.fitSlope([0, 1, 2], [1, 3, 5]), 2, accuracy: 1e-12)
    }
}
