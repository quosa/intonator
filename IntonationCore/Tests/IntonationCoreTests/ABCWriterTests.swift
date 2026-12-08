import XCTest
@testable import IntonationCore

final class ABCWriterTests: XCTestCase {
    func testPitchTokens() {
        let d = KeySignature(fifths: 2)
        XCTAssertEqual(ABCWriter.pitch(SpelledPitch(.a, octave: 4), in: d), "A")
        XCTAssertEqual(ABCWriter.pitch(SpelledPitch(.c, alter: 1, octave: 5), in: d), "c")    // in the key
        XCTAssertEqual(ABCWriter.pitch(SpelledPitch(.c, octave: 5), in: d), "=c")             // natural against the key
        XCTAssertEqual(ABCWriter.pitch(SpelledPitch(.a, octave: 5), in: d), "a")
        XCTAssertEqual(ABCWriter.pitch(SpelledPitch(.e, octave: 6), in: d), "e'")
        XCTAssertEqual(ABCWriter.pitch(SpelledPitch(.a, octave: 3), in: d), "A,")
        XCTAssertEqual(ABCWriter.pitch(SpelledPitch(.c, octave: 3), in: d), "=C,")             // natural against the key
        XCTAssertEqual(ABCWriter.pitch(SpelledPitch(.b, alter: -1, octave: 4), in: KeySignature(fifths: 0)), "_B")
    }

    func testKeyField() {
        XCTAssertEqual(ABCWriter.keyField(KeySignature(fifths: 2), instrument: .violin), "D")
        XCTAssertEqual(ABCWriter.keyField(KeySignature(fifths: 2, mode: .minor), instrument: .viola), "Bm clef=alto")
        XCTAssertEqual(ABCWriter.keyField(KeySignature(fifths: -2), instrument: .violin), "Bb")
    }

    func testDMajorScaleViolin() {
        let abc = ABCWriter.scale(KeySignature(fifths: 2), instrument: .violin)
        XCTAssertTrue(abc.contains("K:D\n"), abc)
        XCTAssertTrue(abc.hasSuffix("D E F G | A B c d | c B A G | F E D2 |]"), abc)
    }

    func testCMajorScaleViola() {
        let abc = ABCWriter.scale(KeySignature(fifths: 0), instrument: .viola)
        XCTAssertTrue(abc.contains("K:C clef=alto"), abc)
        XCTAssertTrue(abc.hasSuffix("C, D, E, F, | G, A, B, C | B, A, G, F, | E, D, C,2 |]"), abc)
    }

    func testSpellingInKey() {
        XCTAssertEqual(SpelledPitch.spelling(midi: 73, in: KeySignature(fifths: 2)).description, "C#5")
        XCTAssertEqual(SpelledPitch.spelling(midi: 70, in: KeySignature(fifths: -1)).description, "Bb4")
        XCTAssertEqual(SpelledPitch.spelling(midi: 71, in: KeySignature(fifths: 2)).description, "B4")
        XCTAssertEqual(SpelledPitch.spelling(midi: 68, in: KeySignature(fifths: 0, mode: .minor)).description, "G#4")
        XCTAssertEqual(SpelledPitch.spelling(midi: 63, in: KeySignature(fifths: -3)).description, "Eb4")
        XCTAssertEqual(SpelledPitch.spelling(midi: 59, in: KeySignature(fifths: -7)).description, "Cb4")
    }

    func testKeyAlterations() {
        let a = KeySignature(fifths: 2).alterations
        XCTAssertEqual(a[.f], 1)
        XCTAssertEqual(a[.c], 1)
        XCTAssertEqual(a[.g], 0)
        XCTAssertEqual(KeySignature(fifths: -2, mode: .minor).name, "G minor")
    }
}
