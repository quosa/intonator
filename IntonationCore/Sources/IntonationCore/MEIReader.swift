import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Reads what the app needs from MEI (Verovio's internal format): the key signature and
/// the written pitch of every note.
///
/// Pitches are worked out here from the written notes, the key signature and accidentals
/// carried through the bar, ignoring the MEI's gestural accidentals (`accid.ges`).
/// Verovio's ABC import keeps the previous piece's key accidentals in global variables and
/// does not reset them for a key without accidentals: C major loaded after F major gets
/// `accid.ges="f"` on every B, so its MIDI pitches would be wrong.
public enum MEIReader {
    /// The first key signature in the document (`sig="2s"`, `key.sig="1f"`); C major if there is none.
    public static func keySignature(_ mei: String) -> KeySignature {
        guard let regex = try? NSRegularExpression(pattern: #"sig="(\d)([sf]?)""#),
              let match = regex.firstMatch(in: mei, range: NSRange(mei.startIndex..., in: mei)),
              let countRange = Range(match.range(at: 1), in: mei),
              let count = Int(mei[countRange]) else { return KeySignature(fifths: 0) }
        let flat = Range(match.range(at: 2), in: mei).map { mei[$0] == "f" } ?? false
        return KeySignature(fifths: flat ? -count : count)
    }

    /// Written pitch of every note, keyed by `xml:id`.
    public static func pitches(_ mei: String, key: KeySignature) -> [String: SpelledPitch] {
        let collector = NoteCollector()
        let parser = XMLParser(data: Data(mei.utf8))
        parser.delegate = collector
        _ = parser.parse()

        let keyAlterations = key.alterations
        var out: [String: SpelledPitch] = [:]
        var carried: [String: Int] = [:]
        var measure = -1
        for note in collector.notes {
            if note.measure != measure {
                carried = [:]
                measure = note.measure
            }
            let slot = "\(note.step.rawValue)/\(note.octave)"
            let alter: Int
            if let written = note.written {
                alter = written
                carried[slot] = written
            } else {
                alter = carried[slot] ?? keyAlterations[note.step] ?? 0
            }
            out[note.id] = SpelledPitch(note.step, alter: alter, octave: note.octave)
        }
        return out
    }
}

private final class NoteCollector: NSObject, XMLParserDelegate {
    struct Note {
        var id: String
        var step: SpelledPitch.Step
        var octave: Int
        var written: Int?
        var measure: Int
    }

    private(set) var notes: [Note] = []
    private var measure = 0
    private var current: Int?

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "measure":
            measure += 1
        case "note":
            guard let id = attributeDict["xml:id"],
                  let step = attributeDict["pname"].flatMap(Self.step),
                  let octave = attributeDict["oct"].flatMap({ Int($0) }) else {
                current = nil
                return
            }
            notes.append(Note(id: id, step: step, octave: octave,
                              written: attributeDict["accid"].flatMap(Self.alter), measure: measure))
            current = notes.count - 1
        case "accid":
            if let i = current, let alter = attributeDict["accid"].flatMap(Self.alter) {
                notes[i].written = alter
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        if elementName == "note" { current = nil }
    }

    static func step(_ pname: String) -> SpelledPitch.Step? {
        switch pname.lowercased() {
        case "c": return .c
        case "d": return .d
        case "e": return .e
        case "f": return .f
        case "g": return .g
        case "a": return .a
        case "b": return .b
        default: return nil
        }
    }

    static func alter(_ accid: String) -> Int? {
        switch accid {
        case "s": return 1
        case "f": return -1
        case "n": return 0
        case "ss", "x": return 2
        case "ff": return -2
        default: return nil
        }
    }
}
