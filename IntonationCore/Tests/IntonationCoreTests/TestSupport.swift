import XCTest
@testable import IntonationCore

let sampleRate = 48_000.0
let trackerConfig = PitchTracker.Configuration(sampleRate: sampleRate)
let hopSeconds = Double(trackerConfig.hopSize) / sampleRate
let tuning = Tuning()

func hz(_ midi: Int) -> Double { tuning.frequency(midi: Double(midi)) }

func frames(_ samples: [Float]) -> [PitchFrame] {
    PitchTracker.track(samples, configuration: trackerConfig)
}

func analyze(_ samples: [Float], midi: Int, pizzicato: Bool = false) -> NoteResult {
    NoteAnalyzer.analyze(frames: frames(samples), targetFrequency: hz(midi), pizzicato: pizzicato)
}

/// Concatenate pitch tracks.
func track(_ parts: [Double]...) -> [Double] { parts.flatMap { $0 } }

enum Midi {
    static let c3 = 48, g3 = 55, d4 = 62, a4 = 69, b4 = 71, cs5 = 73, d5 = 74, e5 = 76
}
