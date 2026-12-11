import Foundation
import IntonationCore
import SwiftUI

/// What the score shows on one graded note.
struct NoteMark: Codable, Equatable {
    /// 0 good, 1 a bit off, 2 a lot off, -1 not heard.
    var grade: Int
    /// -1 flat, 0 in tune, +1 sharp.
    var pitchDir: Int
    /// 0 none, 1 one arrow, 2 two arrows.
    var pitchLevel: Int
    /// 0 no hook, -1 slid up from below, +1 slid down from above.
    var scoopFrom: Int
    var scoopGrade: Int
    /// A "!" above the note: it was answered with another note (the arrows say too high or low).
    var wrong: Bool = false
    /// A "2" above the note: two strings sounded together, an unwanted noise.
    var noise: Bool = false

    init(_ r: NoteResult) {
        guard let held = r.heldCents else {
            self.init(grade: -1, pitchDir: 0, pitchLevel: 0, scoopFrom: 0, scoopGrade: 0)
            return
        }
        let level = r.pitchGrade.rawValue
        var scoop = 0
        if (r.approach == .scoop || r.approach == .lateCorrection) && r.approachGrade > .good {
            let start = r.wrongPlateauCents ?? r.startCents ?? held
            scoop = start > held ? 1 : -1
        }
        self.init(grade: r.overall.rawValue,
                  pitchDir: level == 0 ? 0 : (held > 0 ? 1 : -1),
                  pitchLevel: level,
                  scoopFrom: scoop,
                  scoopGrade: r.approachGrade.rawValue)
    }

    init(grade: Int, pitchDir: Int, pitchLevel: Int, scoopFrom: Int, scoopGrade: Int,
         wrong: Bool = false, noise: Bool = false) {
        self.grade = grade
        self.pitchDir = pitchDir
        self.pitchLevel = pitchLevel
        self.scoopFrom = scoopFrom
        self.scoopGrade = scoopGrade
        self.wrong = wrong
        self.noise = noise
    }
}

/// One practice run through a piece: score, listening state and results.
@MainActor
final class PracticeSession: ObservableObject {
    enum NameDisplay: String, CaseIterable, Identifiable {
        case off, english, finnish
        var id: String { rawValue }
        var label: String {
            switch self {
            case .off: return "Off"
            case .english: return "English (B, C#)"
            case .finnish: return "Finnish (H, Cis)"
            }
        }
    }

    @Published var piece: Piece = BuiltInPieces.happyBirthday { didSet { reload() } }
    @Published var instrument: Instrument {
        didSet { UserDefaults.standard.set(instrument.rawValue, forKey: "instrument"); reload() }
    }
    @Published var referenceA: Double {
        didSet { UserDefaults.standard.set(referenceA, forKey: "referenceA") }
    }
    @Published var nameDisplay: NameDisplay {
        didSet { UserDefaults.standard.set(nameDisplay.rawValue, forKey: "nameDisplay") }
    }

    @Published private(set) var score: RenderedScore?
    @Published private(set) var marks: [String: NoteMark] = [:]
    @Published private(set) var currentIndex = 0
    @Published private(set) var isListening = false
    @Published private(set) var feedback: String?
    @Published private(set) var live = AudioListener.Live(midi: nil, level: 0)
    @Published private(set) var summary: String?
    @Published var errorMessage: String?

    private let isDemo: Bool
    private let followMode: FollowMode
    private let engine = ScoreEngine()
    private let listener = AudioListener()
    private var results: [Int: NoteResult] = [:]
    private var renderWidth: Double = 0

    init() {
        let defaults = UserDefaults.standard
        instrument = Instrument(rawValue: defaults.string(forKey: "instrument") ?? "") ?? .violin
        let storedA = defaults.double(forKey: "referenceA")
        referenceA = storedA > 0 ? storedA : 440
        nameDisplay = NameDisplay(rawValue: defaults.string(forKey: "nameDisplay") ?? "") ?? .off

        // Launch arguments used by CI screenshots: -demo [-viola] [-names]
        let args = ProcessInfo.processInfo.arguments
        isDemo = args.contains("-demo")
        if args.contains("-waitMode") {
            followMode = .wait
        } else if args.contains("-greedyPlow") {
            followMode = .plowThrough
        } else {
            followMode = defaults.string(forKey: "followMode").flatMap(FollowMode.init(rawValue:)) ?? .alignment
        }
        if args.contains("-viola") { instrument = .viola }
        if args.contains("-names") { nameDisplay = .finnish }

        listener.onEvents = { [weak self] events in self?.handle(events) }
        listener.onLive = { [weak self] live in self?.live = live }
    }

    var notes: [ExpectedNote] { score?.notes ?? [] }

    var currentNote: ExpectedNote? {
        currentIndex < notes.count ? notes[currentIndex] : nil
    }

    var tuning: Tuning { Tuning(referenceA: referenceA) }

    /// Note names to draw under the notes, keyed by note id.
    var noteNames: [String: String] {
        guard nameDisplay != .off else { return [:] }
        let style: NoteNameStyle = nameDisplay == .finnish ? .finnish : .english
        var out: [String: String] = [:]
        for n in notes { out[n.id] = n.pitch.name(style: style, includeOctave: false) }
        return out
    }

    /// Cents of the live pitch from the current target, if both exist.
    var liveCents: Double? {
        guard let midi = live.midi, let target = currentNote else { return nil }
        let c = (midi - Double(target.midi)) * 100
        return abs(c) <= 100 ? c : nil
    }

    func name(of pitch: SpelledPitch) -> String {
        pitch.name(style: nameDisplay == .finnish ? .finnish : .english, includeOctave: false)
    }

    // MARK: Score

    func layout(width: Double) {
        guard width > 0, abs(width - renderWidth) > 40 || score == nil else { return }
        renderWidth = width
        reload()
    }

    private func reload() {
        guard renderWidth > 0 else { return }
        stop()
        do {
            score = try engine.render(piece.notation(for: instrument), widthPoints: renderWidth)
            errorMessage = nil
        } catch {
            score = nil
            errorMessage = error.localizedDescription
        }
        resetResults()
        if isDemo { applyDemo() }
    }

    /// Sample marks on the first notes, to check the drawing without playing.
    private func applyDemo() {
        let demo = [
            NoteMark(grade: 0, pitchDir: 0, pitchLevel: 0, scoopFrom: 0, scoopGrade: 0),
            NoteMark(grade: 0, pitchDir: 0, pitchLevel: 0, scoopFrom: 0, scoopGrade: 0),
            NoteMark(grade: 2, pitchDir: 1, pitchLevel: 2, scoopFrom: 0, scoopGrade: 0),
            NoteMark(grade: 1, pitchDir: -1, pitchLevel: 1, scoopFrom: 0, scoopGrade: 0),
            NoteMark(grade: 2, pitchDir: 0, pitchLevel: 0, scoopFrom: -1, scoopGrade: 2),
            NoteMark(grade: 1, pitchDir: 0, pitchLevel: 0, scoopFrom: 1, scoopGrade: 1),
            NoteMark(grade: 2, pitchDir: 1, pitchLevel: 2, scoopFrom: 0, scoopGrade: 0, wrong: true),
            NoteMark(grade: -1, pitchDir: 0, pitchLevel: 0, scoopFrom: 0, scoopGrade: 0),
            NoteMark(grade: 1, pitchDir: 0, pitchLevel: 0, scoopFrom: 0, scoopGrade: 0, noise: true),
        ]
        for (i, mark) in demo.enumerated() where i < notes.count { marks[notes[i].id] = mark }
        currentIndex = min(demo.count, notes.count)
        feedback = "Demo: in tune, in tune, sharp, a bit flat, slid in from below, slid in from above, wrong (too high), skipped, two strings"
    }

    // MARK: Listening

    func toggleListening() {
        if isListening { stop() } else { Task { await start() } }
    }

    func start() async {
        guard let score, !isListening else { return }
        guard await AudioListener.requestPermission() else {
            errorMessage = "Intonator needs the microphone. Allow it in Settings → Privacy → Microphone."
            return
        }
        if currentIndex >= score.notes.count { resetResults() }
        do {
            // Resume from the current note.
            // Beginner grading for now; a strictness setting would choose between presets here.
            try listener.start(notes: Array(score.notes[currentIndex...]), tuning: tuning, mode: followMode,
                               thresholds: .beginner)
            listenOffset = currentIndex
            isListening = true
            feedback = nil
            summary = nil
        } catch {
            errorMessage = "Couldn't start the microphone: \(error.localizedDescription)"
        }
    }

    func stop() {
        guard isListening else { return }
        listener.stop()
        isListening = false
        live = AudioListener.Live(midi: nil, level: 0)
    }

    func restart() {
        stop()
        resetResults()
    }

    private var listenOffset = 0

    private func resetResults() {
        results = [:]
        marks = [:]
        currentIndex = 0
        feedback = nil
        summary = nil
    }

    private func handle(_ events: [FollowerEvent]) {
        for event in events {
            switch event {
            case .advanced(let to):
                currentIndex = min(notes.count, listenOffset + to)
            case .graded(let i, let result):
                let index = listenOffset + i
                guard index < notes.count else { continue }
                results[index] = result
                marks[notes[index].id] = NoteMark(result)
                feedback = describe(result, note: notes[index])
            case .wrongNote(let i, let playedMidi):
                let index = listenOffset + i
                guard index < notes.count else { continue }
                let played = SpelledPitch.spelling(midi: Int(playedMidi.rounded()), in: score?.key ?? KeySignature(fifths: 0))
                feedback = "That was \(name(of: played)). Looking for \(name(of: notes[index].pitch))."
            case .wrongPitch(let i, let playedMidi):
                // Plow-through: the cursor moves on, the note is marked "!" with arrows for too high / low.
                let index = listenOffset + i
                guard index < notes.count else { continue }
                let played = SpelledPitch.spelling(midi: Int(playedMidi.rounded()), in: score?.key ?? KeySignature(fifths: 0))
                let high = playedMidi > Double(notes[index].midi)
                marks[notes[index].id] = NoteMark(grade: 2, pitchDir: high ? 1 : -1, pitchLevel: 2,
                                                  scoopFrom: 0, scoopGrade: 0, wrong: true)
                feedback = "Played \(name(of: played)), wanted \(name(of: notes[index].pitch)): too \(high ? "high" : "low")."
            case .skipped(let i):
                let index = listenOffset + i
                guard index < notes.count else { continue }
                marks[notes[index].id] = NoteMark(grade: -1, pitchDir: 0, pitchLevel: 0, scoopFrom: 0, scoopGrade: 0)
                feedback = "Skipped \(name(of: notes[index].pitch))."
            case .finished:
                stop()
                summary = makeSummary()
            }
        }
    }

    private func describe(_ r: NoteResult, note: ExpectedNote) -> String {
        let noteName = self.name(of: note.pitch)
        guard let held = r.heldCents else { return "\(noteName): couldn't hear it clearly." }
        let cents = Int(held.rounded())
        var text = "\(noteName): "
        switch r.pitchGrade {
        case .good: text += "in tune (\(cents >= 0 ? "+" : "")\(cents)¢)"
        case .slightlyOff: text += "a bit \(held > 0 ? "sharp" : "flat") (\(cents >= 0 ? "+" : "")\(cents)¢)"
        case .wayOff: text += "\(held > 0 ? "sharp" : "flat") (\(cents >= 0 ? "+" : "")\(cents)¢)"
        }
        switch r.approach {
        case .scoop where r.approachGrade > .good:
            let start = Int((r.startCents ?? held).rounded())
            text += ", slid in from \(start > 0 ? "above" : "below") (\(Int(r.settleMs)) ms)"
        case .lateCorrection where r.approachGrade > .good:
            text += ", found it late (started \(Int((r.wrongPlateauCents ?? 0).rounded()))¢ off)"
        case .unsteady:
            text += ", wobbly"
        default:
            break
        }
        if let drift = r.driftCents {
            text += ", then drifted \(drift > 0 ? "up" : "down")"
        }
        return text
    }

    private func makeSummary() -> String {
        let graded = results.values
        let good = graded.filter { $0.overall == .good }.count
        let pitchGood = graded.filter { $0.heard && $0.pitchGrade == .good }.count
        return "Done! \(good) of \(notes.count) notes clean, \(pitchGood) in tune."
    }
}
