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

    func testCleanScale() throws { try verify("parity-356431") }
    func testSlurredDescentThatUsedToLoseANote() throws { try verify("parity-356192") }
    func testOctaveFlips() throws { try verify("parity-356437") }
}
