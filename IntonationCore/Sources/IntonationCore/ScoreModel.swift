import Foundation

/// Articulation and notation flags that change how a note is analysed.
public struct NoteFlags: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let pizzicato = NoteFlags(rawValue: 1 << 0)
    public static let staccato = NoteFlags(rawValue: 1 << 1)
    /// Under a slur from the previous note: no new bow stroke, detect the start from the pitch change.
    public static let slurredFromPrevious = NoteFlags(rawValue: 1 << 2)
    public static let fermata = NoteFlags(rawValue: 1 << 3)
    public static let grace = NoteFlags(rawValue: 1 << 4)
}

/// A note the player is expected to play, as written in the score.
public struct ExpectedNote: Hashable, Sendable, Identifiable {
    /// Element id in the rendered score (Verovio xml:id), used to colour the note.
    public var id: String
    public var pitch: SpelledPitch
    public var onsetBeat: Double
    /// Length in beats; tied notes already merged.
    public var durationBeats: Double
    public var flags: NoteFlags
    public var measure: Int

    public init(id: String, pitch: SpelledPitch, onsetBeat: Double, durationBeats: Double,
                flags: NoteFlags = [], measure: Int = 0) {
        self.id = id
        self.pitch = pitch
        self.onsetBeat = onsetBeat
        self.durationBeats = durationBeats
        self.flags = flags
        self.measure = measure
    }

    public var midi: Int { pitch.midi }

    /// Notes that should be graded at all (grace notes are skipped).
    public var isGraded: Bool { !flags.contains(.grace) }
}
