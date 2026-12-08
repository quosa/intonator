import Foundation
import IntonationCore

/// A piece of practice music, with ABC notation per instrument.
struct Piece: Identifiable, Hashable {
    let id: String
    let title: String
    let abc: [Instrument: String]

    func notation(for instrument: Instrument) -> String {
        abc[instrument] ?? abc.values.first ?? ""
    }
}

enum BuiltInPieces {
    static let happyBirthday = Piece(
        id: "happy-birthday",
        title: "Happy Birthday",
        abc: [
            .violin: """
            X:1
            T:Happy Birthday
            M:3/4
            L:1/8
            Q:1/4=100
            K:D
            A>A | B2 A2 d2 | c4 A>A | B2 A2 e2 | d4 A>A |
            a2 f2 d2 | c2 B2 g>g | f2 d2 e2 | d6 |]
            """,
            .viola: """
            X:1
            T:Happy Birthday
            M:3/4
            L:1/8
            Q:1/4=100
            K:D clef=alto
            A,>A, | B,2 A,2 D2 | C4 A,>A, | B,2 A,2 E2 | D4 A,>A, |
            A2 F2 D2 | C2 B,2 G>G | F2 D2 E2 | D6 |]
            """,
        ]
    )

    /// One-octave scales up and down, generated for each instrument.
    static let scaleKeys: [KeySignature] = [
        KeySignature(fifths: 0), KeySignature(fifths: 1), KeySignature(fifths: 2), KeySignature(fifths: 3),
        KeySignature(fifths: -1), KeySignature(fifths: -2),
        KeySignature(fifths: 0, mode: .minor), KeySignature(fifths: -1, mode: .minor),
        KeySignature(fifths: 1, mode: .minor),
    ]

    static func scale(_ key: KeySignature) -> Piece {
        var abc: [Instrument: String] = [:]
        for instrument in Instrument.allCases {
            abc[instrument] = ABCWriter.scale(key, instrument: instrument)
        }
        return Piece(id: "scale-\(key.fifths)-\(key.mode.rawValue)", title: "\(key.name) scale", abc: abc)
    }

    static let all: [Piece] = [happyBirthday] + scaleKeys.map(scale)
}
