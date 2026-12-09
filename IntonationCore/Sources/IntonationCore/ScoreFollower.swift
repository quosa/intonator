import Foundation

/// What a follower tells the app while the player works through a score.
public enum FollowerEvent: Equatable, Sendable {
    /// The cursor moved; `to` is the index of the next expected note (== notes.count when done).
    case advanced(to: Int)
    /// A note finished and was graded.
    case graded(noteIndex: Int, result: NoteResult)
    /// A steady note was played that is not the expected one; the cursor stays (wait mode).
    case wrongNote(noteIndex: Int, playedMidi: Double)
    /// The expected note was answered with a different pitch and the cursor moved on
    /// (plow-through mode); `playedMidi` is fractional, so the direction and distance are known.
    case wrongPitch(noteIndex: Int, playedMidi: Double)
    /// The player moved past this note without playing it (plow-through mode).
    case skipped(noteIndex: Int)
    /// The last note has been dealt with.
    case finished
}

/// Follows a score from a stream of pitch frames.
public protocol ScoreFollower: AnyObject {
    /// Index of the next expected note.
    var currentIndex: Int { get }
    func process(_ frames: [PitchFrame]) -> [FollowerEvent]
    /// Ends the stream (e.g. the player pressed stop); deals with a note still sounding.
    func finish() -> [FollowerEvent]
}
