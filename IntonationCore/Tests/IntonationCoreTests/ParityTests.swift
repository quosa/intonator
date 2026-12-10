import XCTest
@testable import IntonationCore

/// The Swift voice finder and aligner against the Python prototype, on real frames (see Fixtures/README.md).
final class ParityTests: XCTestCase {
    struct Fixture: Decodable {
        struct Expected: Decodable {
            var t0: Double
            var t1: Double
            var midi: Double?
            var candidates: [[Double]]
            var weak: Bool
            var octaveFlips: Double
        }
        var expected: [Int]
        var frames: [[Double]]
        var voices: [Expected]
        var pairs: [[Int?]]
    }

    private func load(_ name: String) throws -> Fixture {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    private func verify(_ name: String) throws {
        let f = try load(name)
        let frames = f.frames.map { PitchFrame(time: $0[0], frequency: $0[1], confidence: $0[2], rms: $0[3]) }
        let voices = VoiceFinder.find(frames: frames)
        XCTAssertEqual(voices.count, f.voices.count, "number of voices")
        for (i, (v, p)) in zip(voices, f.voices).enumerated() {
            XCTAssertEqual(v.t0, p.t0, accuracy: 0.02, "voice \(i) start")
            XCTAssertEqual(v.t1, p.t1, accuracy: 0.02, "voice \(i) end")
            XCTAssertEqual(v.midi ?? .nan, p.midi ?? .nan, accuracy: 0.05, "voice \(i) pitch")
            XCTAssertEqual(v.candidates.count, p.candidates.count, "voice \(i) pitches")
            XCTAssertEqual(v.weak, p.weak, "voice \(i) weak")
            XCTAssertEqual(v.octaveFlips, p.octaveFlips, accuracy: 0.05, "voice \(i) octave flips")
        }
        let pairs = VoiceAligner.align(voices: voices, expected: f.expected, freeEnd: true)
        XCTAssertEqual(pairs.map { [$0.voice, $0.note] }, f.pairs, "alignment")
    }

    /// Streamed the way the app does, a real recording reports each note about once, not once per update.
    private func eventsPerNote(_ name: String) throws -> [Int: Int] {
        let f = try load(name)
        let notes = f.expected.enumerated().map {
            ExpectedNote(id: "n\($0.offset)", pitch: SpelledPitch.spelling(midi: $0.element, in: KeySignature(fifths: 0)),
                         onsetBeat: Double($0.offset), durationBeats: 1)
        }
        let frames = f.frames.map { PitchFrame(time: $0[0], frequency: $0[1], confidence: $0[2], rms: $0[3]) }
        let follower = AlignmentFollower(notes: notes, hopSeconds: 0.0053)
        var events: [FollowerEvent] = []
        var i = 0
        while i < frames.count {
            events += follower.process(Array(frames[i..<min(i + 4, frames.count)]))     // ~1024 samples per tap callback
            i += 4
        }
        events += follower.finish()
        var counts: [Int: Int] = [:]
        for e in events {
            switch e {
            case .graded(let n, _), .wrongPitch(let n, _), .skipped(let n): counts[n, default: 0] += 1
            default: break
            }
        }
        return counts
    }

    func testRealRecordingsReportEachNoteAboutOnce() throws {
        for name in ["parity-356431", "parity-356192", "parity-356437"] {
            let counts = try eventsPerNote(name)
            XCTAssertEqual(counts.count, 15, name)
            XCTAssertLessThanOrEqual(counts.values.max() ?? 0, 2, "\(name): \(counts)")
        }
    }

    func testCleanScale() throws { try verify("parity-356431") }
    func testSlurredDescentThatUsedToLoseANote() throws { try verify("parity-356192") }
    func testOctaveFlips() throws { try verify("parity-356437") }
}
