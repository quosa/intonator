import Foundation
import IntonationCore
import VerovioToolkit

/// A rendered score: SVG pages plus the notes to follow.
struct RenderedScore: Equatable {
    var svgPages: [String]
    var notes: [ExpectedNote]
    var key: KeySignature
    /// Standard MIDI file of the piece (for playback later).
    var midiBase64: String
}

enum ScoreError: LocalizedError {
    case loadFailed(String)
    case noNotes

    var errorDescription: String? {
        switch self {
        case .loadFailed(let log): return "Couldn't read the music. \(log)"
        case .noNotes: return "The music has no notes to follow."
        }
    }
}

/// Wraps Verovio: renders ABC / MusicXML / MEI to SVG and extracts the notes with their ids.
@MainActor
final class ScoreEngine {
    private let resourcePath = VerovioResources.bundle.url(forResource: "data", withExtension: nil)?.path

    /// A fresh toolkit for every piece. Verovio's ABC import keeps the previous piece's key
    /// accidentals when a toolkit is reused: C major loaded after F major plays every B as B-flat,
    /// which would show wrong note names and grade correct notes as wrong.
    private func makeToolkit() -> VerovioToolkit {
        let toolkit = VerovioToolkit()
        if let resourcePath { _ = toolkit.setResourcePath(resourcePath) }
        return toolkit
    }

    /// - Parameters:
    ///   - zoom: Verovio scale in percent; larger means bigger notes and fewer bars per line.
    ///   - widthPoints: width of the view the score is shown in.
    func render(_ data: String, widthPoints: Double, zoom: Int = 75) throws -> RenderedScore {
        let options: [String: Any] = [
            "scale": zoom,
            "pageWidth": max(600, Int(widthPoints * 100 / Double(zoom))),
            "pageHeight": 60000,
            "adjustPageHeight": true,
            "svgViewBox": true,
            "breaks": "auto",
            "header": "none",
            "footer": "none",
            "pageMarginTop": 40,
            "pageMarginBottom": 80,
            "pageMarginLeft": 40,
            "pageMarginRight": 40,
        ]
        let toolkit = makeToolkit()
        _ = toolkit.setOptions(Self.json(options))
        guard toolkit.loadData(data) else { throw ScoreError.loadFailed(toolkit.getLog()) }

        let pageCount = max(1, toolkit.getPageCount())
        let pages = (1...pageCount).map { toolkit.renderToSVG($0, false) }
        let midi = toolkit.renderToMIDI()      // also prepares the MIDI values used below
        let key = Self.keySignature(fromMEI: toolkit.getMEI("{}"))
        let notes = expectedNotes(toolkit, key: key)
        guard !notes.isEmpty else { throw ScoreError.noNotes }
        return RenderedScore(svgPages: pages, notes: notes, key: key, midiBase64: midi)
    }

    /// Notes in playing order, from Verovio's timemap (onsets in quarter notes) and MIDI values.
    private func expectedNotes(_ toolkit: VerovioToolkit, key: KeySignature) -> [ExpectedNote] {
        guard let data = toolkit.renderToTimemap("{\"includeMeasures\": true}").data(using: .utf8),
              let entries = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }

        var onsets: [(id: String, qstamp: Double, measure: Int)] = []
        var offsets: [String: Double] = [:]
        var measure = 0
        for entry in entries {
            let q = (entry["qstamp"] as? NSNumber)?.doubleValue ?? 0
            if entry["measureOn"] != nil { measure += 1 }
            for id in entry["on"] as? [String] ?? [] { onsets.append((id, q, measure)) }
            for id in entry["off"] as? [String] ?? [] { offsets[id] = q }
        }

        var notes: [ExpectedNote] = []
        for onset in onsets {
            guard let values = toolkit.getMIDIValuesForElement(onset.id).data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: values)) as? [String: Any],
                  let pitch = (object["pitch"] as? NSNumber)?.intValue, pitch > 0 else { continue }
            let duration = max(0, (offsets[onset.id] ?? onset.qstamp) - onset.qstamp)
            notes.append(ExpectedNote(id: onset.id,
                                      pitch: SpelledPitch.spelling(midi: pitch, in: key),
                                      onsetBeat: onset.qstamp,
                                      durationBeats: duration,
                                      measure: onset.measure))
        }
        return notes.sorted { $0.onsetBeat < $1.onsetBeat }
    }

    /// Reads the first key signature (`sig="2s"`, `key.sig="1f"`, `sig="0"`) from MEI.
    static func keySignature(fromMEI mei: String) -> KeySignature {
        guard let regex = try? NSRegularExpression(pattern: #"sig="(\d)([sf]?)""#),
              let match = regex.firstMatch(in: mei, range: NSRange(mei.startIndex..., in: mei)),
              let countRange = Range(match.range(at: 1), in: mei),
              let count = Int(mei[countRange]) else { return KeySignature(fifths: 0) }
        let flat = Range(match.range(at: 2), in: mei).map { mei[$0] == "f" } ?? false
        return KeySignature(fifths: flat ? -count : count)
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }
}
