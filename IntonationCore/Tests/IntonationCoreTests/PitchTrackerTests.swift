import XCTest
@testable import IntonationCore

final class PitchTrackerTests: XCTestCase {
    private func medianCents(_ samples: [Float], midi: Int) -> Double {
        let voiced = frames(samples).filter { $0.isVoiced(minConfidence: 0.8) }
        XCTAssertFalse(voiced.isEmpty)
        return NoteAnalyzer.median(voiced.map { cents($0.frequency, relativeTo: hz(midi)) })
    }

    func testSteadyOffsets() {
        for offset in [0.0, 7, -12, 30] {
            var synth = ToneSynth(sampleRate: sampleRate)
            let s = synth.bowed(centsTrack: synth.constant(offset, ms: 400), frequency: hz(Midi.a4))
            XCTAssertEqual(medianCents(s, midi: Midi.a4), offset, accuracy: 2, "offset \(offset)")
        }
    }

    func testViolaLowC() {
        var synth = ToneSynth(sampleRate: sampleRate)
        let s = synth.bowed(centsTrack: synth.constant(5, ms: 400), frequency: hz(Midi.c3))
        XCTAssertEqual(medianCents(s, midi: Midi.c3), 5, accuracy: 2)
    }

    func testRichToneHasNoOctaveErrors() {
        var synth = ToneSynth(sampleRate: sampleRate)
        let s = synth.bowed(centsTrack: synth.constant(0, ms: 400), frequency: hz(Midi.g3), harmonics: 30)
        for f in frames(s) where f.isVoiced(minConfidence: 0.8) {
            XCTAssertLessThan(abs(cents(f.frequency, relativeTo: hz(Midi.g3))), 50)
        }
    }

    func testSilenceIsUnvoiced() {
        var synth = ToneSynth(sampleRate: sampleRate)
        let f = frames(synth.silence(ms: 200))
        XCTAssertFalse(f.isEmpty)
        XCTAssertTrue(f.allSatisfy { !$0.isVoiced(minConfidence: 0.8) })
    }

    func testStreamingMatchesBatch() {
        var synth = ToneSynth(sampleRate: sampleRate)
        let s = synth.bowed(centsTrack: synth.glide(from: -30, to: 10, ms: 300), frequency: hz(Midi.d5))
        let batch = frames(s)
        let tracker = PitchTracker(configuration: trackerConfig)
        var streamed: [PitchFrame] = []
        var i = 0
        while i < s.count {
            let chunk = Array(s[i..<min(i + 441, s.count)])   // odd chunk size on purpose
            streamed += tracker.process(chunk)
            i += 441
        }
        XCTAssertEqual(batch.count, streamed.count)
        for (a, b) in zip(batch, streamed) {
            XCTAssertEqual(a.time, b.time, accuracy: 1e-9)
            XCTAssertEqual(a.frequency, b.frequency, accuracy: 1e-6)
        }
    }

    func testFrameTimes() {
        var synth = ToneSynth(sampleRate: sampleRate)
        let f = frames(synth.silence(ms: 100))
        XCTAssertEqual(f[0].time, Double(trackerConfig.frameSize / 2) / sampleRate, accuracy: 1e-9)
        XCTAssertEqual(f[1].time - f[0].time, hopSeconds, accuracy: 1e-9)
    }
}
