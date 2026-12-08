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
    private let toolkit: VerovioToolkit

    init() {
        toolkit = VerovioToolkit()
        if let url = VerovioResources.bundle.url(forResource: "data", withExtension: nil) {
            _ = toolkit.setResourcePath(url.path)
        }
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
        _ = toolkit.setOptions(Self.json(options))
        guard toolkit.loadData(data) else { throw ScoreError.loadFailed(toolkit.getLog()) }

        let pageCount = max(1, toolkit.getPageCount())
        let pages = (1...pageCount).map { toolkit.renderToSVG($0, false) }
        let midi = toolkit.renderToMIDI()      // also prepares the MIDI values used as a fallback
        let mei = toolkit.getMEI("{}")
        let key = MEIReader.keySignature(mei)
        let notes = expectedNotes(key: key, pitches: MEIReader.pitches(mei, key: key))
        guard !notes.isEmpty else { throw ScoreError.noNotes }
        return RenderedScore(svgPages: pages, notes: notes, key: key, midiBase64: midi)
    }

    /// Notes in playing order: onsets (in quarter notes) from Verovio's timemap, pitches from
    /// the written notes (`MEIReader`; Verovio's own MIDI pitches can be wrong for ABC input).
    private func expectedNotes(key: KeySignature, pitches: [String: SpelledPitch]) -> [ExpectedNote] {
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
            guard let pitch = pitches[onset.id] ?? midiPitch(of: onset.id, key: key) else { continue }
            let duration = max(0, (offsets[onset.id] ?? onset.qstamp) - onset.qstamp)
            notes.append(ExpectedNote(id: onset.id, pitch: pitch, onsetBeat: onset.qstamp,
                                      durationBeats: duration, measure: onset.measure))
        }
        return notes.sorted { $0.onsetBeat < $1.onsetBeat }
    }

    /// Fallback for notes MEIReader didn't find: Verovio's MIDI pitch, spelled in the key.
    private func midiPitch(of id: String, key: KeySignature) -> SpelledPitch? {
        guard let values = toolkit.getMIDIValuesForElement(id).data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: values)) as? [String: Any],
              let midi = (object["pitch"] as? NSNumber)?.intValue, midi > 0 else { return nil }
        return SpelledPitch.spelling(midi: midi, in: key)
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }
}
