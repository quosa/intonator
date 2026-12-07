import XCTest
@testable import IntonationCore

final class TheoryTests: XCTestCase {
    func testFrequencyAndMidi() {
        XCTAssertEqual(Tuning().frequency(midi: 69), 440, accuracy: 1e-9)
        XCTAssertEqual(Tuning(referenceA: 442).frequency(midi: 69), 442, accuracy: 1e-9)
        XCTAssertEqual(Tuning().frequency(midi: 60), 261.6256, accuracy: 1e-3)
        XCTAssertEqual(Tuning().midi(frequency: 261.6256), 60, accuracy: 1e-4)
    }

    func testCents() {
        XCTAssertEqual(cents(445, relativeTo: 440), 19.56, accuracy: 0.01)
        XCTAssertEqual(cents(440, relativeTo: 880), -1200, accuracy: 1e-9)
    }

    func testSpelledMidi() {
        XCTAssertEqual(SpelledPitch(.c, octave: 4).midi, 60)
        XCTAssertEqual(SpelledPitch(.a, octave: 4).midi, 69)
        XCTAssertEqual(SpelledPitch(.b, alter: -1, octave: 3).midi, 58)
        XCTAssertEqual(SpelledPitch(.c, alter: 1, octave: 5).midi, 73)
        XCTAssertEqual(SpelledPitch(.b, alter: 1, octave: 3).midi, 60)
    }

    func testEnglishNames() {
        XCTAssertEqual(SpelledPitch(.c, alter: 1, octave: 5).name(style: .english), "C#5")
        XCTAssertEqual(SpelledPitch(.b, alter: -1, octave: 3).name(style: .english), "Bb3")
    }

    func testFinnishNames() {
        func fi(_ s: SpelledPitch.Step, _ alter: Int) -> String {
            SpelledPitch(s, alter: alter, octave: 4).name(style: .finnish, includeOctave: false)
        }
        XCTAssertEqual(fi(.b, 0), "H")
        XCTAssertEqual(fi(.b, -1), "B")
        XCTAssertEqual(fi(.c, 1), "Cis")
        XCTAssertEqual(fi(.f, 1), "Fis")
        XCTAssertEqual(fi(.e, -1), "Es")
        XCTAssertEqual(fi(.a, -1), "As")
        XCTAssertEqual(fi(.d, -1), "Des")
        XCTAssertEqual(fi(.g, -1), "Ges")
        XCTAssertEqual(fi(.e, -2), "Eses")
        XCTAssertEqual(fi(.d, 0), "D")
    }

    func testKeyTonics() {
        XCTAssertEqual(KeySignature(fifths: 0).tonic.name(style: .english, includeOctave: false), "C")
        XCTAssertEqual(KeySignature(fifths: 2).tonic.name(style: .english, includeOctave: false), "D")
        XCTAssertEqual(KeySignature(fifths: -1).tonic.name(style: .english, includeOctave: false), "F")
        XCTAssertEqual(KeySignature(fifths: -3).tonic.name(style: .english, includeOctave: false), "Eb")
        XCTAssertEqual(KeySignature(fifths: 6).tonic.name(style: .english, includeOctave: false), "F#")
        XCTAssertEqual(KeySignature(fifths: 2, mode: .minor).tonic.name(style: .english, includeOctave: false), "B")
        XCTAssertEqual(KeySignature(fifths: -2, mode: .minor).tonic.name(style: .english, includeOctave: false), "G")
        XCTAssertEqual(KeySignature(fifths: 4, mode: .minor).tonic.name(style: .english, includeOctave: false), "C#")
    }

    func testDMajorScale() {
        let names = Scale.notes(key: KeySignature(fifths: 2), startOctave: 4).map(\.description)
        XCTAssertEqual(names, ["D4", "E4", "F#4", "G4", "A4", "B4", "C#5", "D5"])
    }

    func testGMinorScale() {
        let names = Scale.notes(key: KeySignature(fifths: -2, mode: .minor), startOctave: 4).map(\.description)
        XCTAssertEqual(names, ["G4", "A4", "Bb4", "C5", "D5", "Eb5", "F5", "G5"])
    }

    func testTwoOctaveScale() {
        let notes = Scale.notes(key: KeySignature(fifths: 1), startOctave: 3, octaves: 2)
        XCTAssertEqual(notes.count, 15)
        XCTAssertEqual(notes.first?.description, "G3")
        XCTAssertEqual(notes.last?.description, "G5")
    }

    func testGuessMode() {
        XCTAssertEqual(KeySignature.guess(fifths: 0, finalNote: SpelledPitch(.a, octave: 4)).mode, .minor)
        XCTAssertEqual(KeySignature.guess(fifths: 0, finalNote: SpelledPitch(.c, octave: 4)).mode, .major)
        XCTAssertEqual(KeySignature.guess(fifths: 2, finalNote: SpelledPitch(.d, octave: 5)).mode, .major)
    }

    func testScaleStartOctave() {
        XCTAssertEqual(Instrument.violin.scaleStartOctave(for: KeySignature(fifths: 2)), 4)
        XCTAssertEqual(Instrument.violin.scaleStartOctave(for: KeySignature(fifths: 1)), 3)
        XCTAssertEqual(Instrument.viola.scaleStartOctave(for: KeySignature(fifths: 0)), 3)
        XCTAssertEqual(Instrument.viola.lowestMidi, 48)
    }
}
