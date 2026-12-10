import XCTest
@testable import IntonationCore

/// The voice finder on synthetic playing: separate sounds from the level and from steady pitch changes.
final class VoiceFinderTests: XCTestCase {
    var synth = ToneSynth(sampleRate: sampleRate)

    private func play(_ midi: Int, ms: Double = 500, cents: Double = 0, amplitude: Double = 0.3, pause: Double = 60) -> [Float] {
        synth.bowed(centsTrack: synth.constant(cents, ms: ms), frequency: hz(midi), amplitude: amplitude)
            + synth.silence(ms: pause)
    }

    private func voices(_ samples: [Float]) -> [Voice] { VoiceFinder.find(frames: frames(samples)) }

    func testSeparatesNotesWithPausesAndFindsTheirPitch() {
        let v = voices(synth.silence(ms: 300) + play(48) + play(50) + play(52))
        XCTAssertEqual(v.count, 3)
        for (voice, midi) in zip(v, [48.0, 50, 52]) { XCTAssertEqual(voice.midi ?? .nan, midi, accuracy: 0.15) }
    }

    func testSlurredNotesAreSeparateVoices() {
        let v = voices(synth.silence(ms: 300) + [48, 50, 52, 53, 55].flatMap { play($0, pause: 0) })
        XCTAssertEqual(v.count, 5)
    }

    /// A take that starts playing at once has little silence: the noise floor must not become the tone itself.
    func testNoiseFloorWhenThereIsLittleSilence() {
        let v = voices(synth.silence(ms: 300) + [48, 50, 52, 53, 55].flatMap { play($0, pause: 0) })
        XCTAssertFalse(v.isEmpty)
    }

    /// A 79 cent step (D5 +9c to C#5 +30c) is a different note, not "about the same pitch".
    func testStepOfSeventyNineCentsBetweenSlurredNotesSplits() {
        let v = voices(synth.silence(ms: 300) + play(74, cents: 9, pause: 0) + play(73, cents: 30, pause: 0) + play(71, cents: 10))
        XCTAssertEqual(v.count, 3)
    }

    func testSliverIsNotAVoice() {
        XCTAssertEqual(voices(synth.silence(ms: 300) + play(48) + play(66, ms: 40, amplitude: 0.1) + play(50)).count, 2)
    }

    /// The same pitch twice in one bow: nothing but a dip in the level shows the second note.
    func testRepeatedPitchSplitsAtALevelDip() {
        let tone = synth.bowed(centsTrack: synth.constant(0, ms: 1000), frequency: hz(57))
        let dipped = tone.enumerated().map { (i, s) -> Float in
            let t = Double(i) / sampleRate
            return s * Float(1 - 0.95 * exp(-pow((t - 0.5) / 0.03, 2)))
        }
        XCTAssertEqual(voices(synth.silence(ms: 300) + dipped + synth.silence(ms: 80)).count, 2)
    }

    /// The tracker puts a stretch of one note in the octave above: still one voice, with the flips counted.
    func testOctaveFlipsInsideANoteStayOneVoice() {
        var f = frames(synth.silence(ms: 300) + play(48, ms: 1200))
        for i in f.indices where f[i].time > 1.2 && f[i].time < 1.5 { f[i].frequency *= 2 }
        let v = VoiceFinder.find(frames: f)
        XCTAssertEqual(v.count, 1)
        XCTAssertGreaterThan(v[0].octaveFlips, 0.1)
        XCTAssertEqual(v[0].midi ?? .nan, 48, accuracy: 0.2)
    }

    /// A rough note (low pitch confidence) with a clear fragment of another string in it, as in a real recording
    /// of a rough G3 with the open C ringing: the voice carries both pitches, the dominant one first.
    func testVoiceCarriesASecondPitch() throws {
        var f = frames(synth.silence(ms: 300) + play(55, ms: 1000))
        for i in f.indices where f[i].time > 0.3 && f[i].time < 1.3 {
            if f[i].time < 0.6 {
                f[i].frequency *= hz(48) / hz(55)       // a clear C3 for the first 30%
                f[i].confidence = 0.9
            } else {
                f[i].confidence = 0.6                   // the rest is G3 at a doubtful confidence
            }
        }
        let v = VoiceFinder.find(frames: f)
        XCTAssertEqual(v.count, 1)
        let voice = try XCTUnwrap(v.first)
        XCTAssertTrue(voice.weak)
        XCTAssertEqual(voice.candidates.count, 2)
        XCTAssertEqual(voice.midi ?? .nan, 55, accuracy: 0.2)
        // pitches more than six semitones from the median are folded into its octave, so the C3 is kept as C4
        if voice.candidates.count == 2 { XCTAssertEqual(voice.candidates[1].midi, 60, accuracy: 0.2) }
        // ... and the aligner folds again relative to the note it is matched to
        XCTAssertEqual(VoiceAligner.bestPitch(voice, target: 48)?.secondary, true)
        XCTAssertEqual(VoiceAligner.foldCents(played: voice.candidates.last?.midi ?? 0, target: 48).cents, 0, accuracy: 20)
    }

    func testSilenceHasNoVoices() {
        XCTAssertTrue(voices(synth.silence(ms: 2000)).isEmpty)
    }
}

/// The alignment on hand-built voices.
final class VoiceAlignerTests: XCTestCase {
    private func voice(_ midi: Double?, dur: Double = 0.6, weak: Bool = false, also: [Double] = []) -> Voice {
        var candidates: [Voice.Candidate] = midi.map { [Voice.Candidate(midi: $0, share: 0.8)] } ?? []
        candidates += also.map { Voice.Candidate(midi: $0, share: 0.3) }
        return Voice(startFrame: 0, endFrame: 1, t0: 0, t1: dur, midi: midi, candidates: candidates, weak: weak,
                     octaveFlips: 0, level: 0.1, sdCents: 0)
    }

    private func pairs(_ voices: [Voice], _ expected: [Int], freeEnd: Bool = false) -> [[Int?]] {
        VoiceAligner.align(voices: voices, expected: expected, freeEnd: freeEnd).map { [$0.voice, $0.note] }
    }

    func testInOrder() {
        XCTAssertEqual(pairs([voice(48), voice(50), voice(52)], [48, 50, 52]), [[0, 0], [1, 1], [2, 2]])
    }

    func testOutOfTuneNotesStayInPlace() {
        XCTAssertEqual(pairs([voice(48.45), voice(49.6), voice(52.3)], [48, 50, 52]), [[0, 0], [1, 1], [2, 2]])
    }

    func testSkippedNote() {
        XCTAssertEqual(pairs([voice(48), voice(52)], [48, 50, 52]), [[0, 0], [nil, 1], [1, 2]])
    }

    func testStrayWrongNoteBetweenTwoNotesIsExtra() {
        XCTAssertEqual(pairs([voice(48), voice(61, dur: 0.3), voice(50)], [48, 50]), [[0, 0], [1, nil], [2, 1]])
    }

    func testNotesAfterAStraySoundAreNotShifted() {
        let result = pairs([voice(48), voice(50), voice(61, dur: 0.4), voice(52), voice(53), voice(55)], [48, 50, 52, 53, 55])
        XCTAssertEqual(result.compactMap { $0[0] != nil && $0[1] != nil ? $0[1] : nil }, [0, 1, 2, 3, 4])
    }

    func testOctaveIsFoldedAtASmallCost() {
        let a = AlignmentParameters()
        XCTAssertEqual(VoiceAligner.matchCost(voice(60), target: 48, a), a.octaveCost, accuracy: 1e-9)
        XCTAssertEqual(pairs([voice(60), voice(50)], [48, 50]), [[0, 0], [1, 1]])
    }

    func testSecondaryPitchOfAVoiceCanMatch() {
        let v = voice(48, also: [55])
        XCTAssertEqual(pairs([v], [55]), [[0, 0]])
        XCTAssertEqual(VoiceAligner.bestPitch(v, target: 55)?.secondary, true)
        XCTAssertEqual(VoiceAligner.bestPitch(v, target: 48)?.secondary, false)
    }

    func testVoiceOfUnclearPitchTakesItsPlaceInTheSequence() {
        XCTAssertEqual(pairs([voice(48), voice(nil), voice(52)], [48, 50, 52]), [[0, 0], [1, 1], [2, 2]])
    }

    func testBowChangeOnTheSamePitchIsACheapExtra() {
        XCTAssertEqual(pairs([voice(57, dur: 0.8), voice(57, dur: 0.4)], [57]), [[0, 0], [1, nil]])
    }

    func testFreeEndDoesNotCountTrailingNotesAsSkipped() {
        XCTAssertEqual(pairs([voice(48), voice(50)], [48, 50, 52, 53], freeEnd: true), [[0, 0], [1, 1]])
        XCTAssertEqual(pairs([voice(48), voice(50)], [48, 50, 52, 53]), [[0, 0], [1, 1], [nil, 2], [nil, 3]])
    }

    func testFoldedCents() {
        let sharp = VoiceAligner.foldCents(played: 52.57, target: 52)
        XCTAssertEqual(sharp.cents, 57, accuracy: 1e-6)
        XCTAssertEqual(sharp.octave, 0)
        let octaveUp = VoiceAligner.foldCents(played: 64.1, target: 52)
        XCTAssertEqual(octaveUp.cents, 10, accuracy: 1e-6)
        XCTAssertEqual(octaveUp.octave, 1)
    }
}
