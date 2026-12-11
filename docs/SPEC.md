# Violin/Viola Practice App — Spec

A personal iPad app for two kids (one violin, one viola). It shows their practice music, listens while they play, and marks each note as in tune, sharp or flat. It also gives timing feedback and offers scale practice. No subscriptions; it's distributed to family iPads via TestFlight.

## Goals (priority order)

1. **Intonation feedback per note** (the main reason for the app): in tune / sharp / flat, a bit vs a lot. Also flag notes that *slide into* pitch.
2. Show the score cleanly (MusicXML/ABC), with an optional note-name overlay.
3. Detect the key and scale; scale practice mode; ear-training game.
4. Timing feedback in play-through mode.
5. Playback of the piece with a violin/viola sound.
6. Photo → score import (last; see "Score input").

Out of scope: vibrato (any wobble counts against steadiness), double stops and polyphony, accompaniment, and grading of dynamics and bowings.

## Tech stack

- SwiftUI, iPadOS 17+.
- **Verovio** (Swift Package Manager, `import VerovioToolkit`) for rendering ABC/MusicXML to SVG, for the timemap, and for MIDI export. Call `toolkit.setResourcePath` with the bundled `VerovioResources.bundle`. Show the SVG in a WKWebView; colour notes via CSS/JS by element id.
- AVAudioEngine input tap; `AVAudioSession` category `.playAndRecord`, mode `.measurement` (turns off auto-gain and noise suppression).
- Playback: Verovio `renderToMIDI()` → `AVMIDIPlayer(data:soundBankURL:)` with a GM SoundFont (violin / viola patch).

### Project layout

```
IntonationCore/            Swift package, pure Swift (Accelerate used only when available)
  Theory.swift             tuning, cents, spelled pitch, EN/FI note names, keys, scales, instruments
  PitchTracker.swift       streaming YIN → PitchFrame (time, frequency, confidence, rms)
  NoteAnalyzer.swift       per-note grading: held pitch, approach, steadiness, drift
  NoteSegmenter.swift      splits the frame stream into played notes (gaps, slur changes)
  WaitModeFollower.swift   wait-mode cursor: accept, advance, grade, wrong notes
  ScoreModel.swift         ExpectedNote, NoteFlags
  ToneSynth.swift          violin-like test/reference tones (also for the ear game)
tools/prototype/proto.py   NumPy reference of the analysis, for tuning on recordings
App/                       SwiftUI app (milestone 1, to come): audio I/O, Verovio view, modes, settings
```

Keep all DSP and grading logic in `IntonationCore` so it can be tested with synthetic signals without a device. Keep `proto.py` in step with it.

## Score model

Build the expected-note list from **Verovio's own output**, so the IDs match the rendered SVG:

- Load ABC/MusicXML → `getMEI()` for the notes (xml:id, pitch, duration, articulations, ties, slurs).
- Use `renderToTimemap()` for onsets in beats (qstamp) per note id. (Check the exact JSON shape of the Verovio version in use.)

```swift
struct ExpectedNote {
  let id: String            // Verovio xml:id, used for colouring
  let midi: Int             // sounding pitch
  let spelled: String       // e.g. "C#5"
  let onsetBeat: Double
  let durationBeats: Double // ties already merged
  var flags: NoteFlags      // pizz, staccato, slurredFromPrevious, fermata, graceNote
  let measure: Int
}
```

Pre-processing: merge tied notes into one; unroll repeats; drop grace notes from grading; treat rests as expected silence.

## Audio analysis

- Sample rate: whatever the hardware gives (usually 48 kHz). Hop **256 samples (~5 ms)**. Frame 2048 (enough for the viola's C3, 130.8 Hz); try 1024 for violin, for sharper time resolution.
- Pitch search range ~120–1500 Hz.
- Each frame outputs `(time, f0, confidence, rms)`. Confidence = 1 − YIN aperiodicity, or the McLeod clarity value.
- Cents vs target: `1200 * log2(f0 / fTarget)`, with `fTarget` from MIDI and a **configurable reference A (440 / 442 Hz)**. Equal temperament.

### Per-note grading (NoteAnalyzer)

Given the frames for one played note:

1. **Drop the bow scratch by confidence, not by a fixed time window.** Skip leading frames while confidence < threshold. Pizzicato has almost no such phase.
2. **Approach**: from the first confident frame, record
   - `startCents`: deviation at the first confident frame
   - `settleMs`: time until the pitch enters the ±15¢ band around the held pitch (the longest plateau spanning ≤ 30¢)
   - `approach`: `.clean | .scoop` (glide into the pitch) `| .lateCorrection` (a flat wrong plateau ≥ 80 ms, then a move) `| .unsteady` (no plateau at all) `| .pizzicato`
   - `driftCents`: set when the note leaves the band after the plateau for ≥ 80 ms (reported alongside the approach)
3. **Final pitch**: median cents over the settled part.
4. **Steadiness**: standard deviation (cents) over the settled part. Any wobble, vibrato included, counts against it.
5. **Length** (only for long bowed notes: half note or longer, not pizz/staccato): flag if played less than ~70% of the written length.

Pizzicato: read the pitch in the first ~150 ms after the pluck (it decays fast); never judge length.

### Thresholds (all user-tunable; starting points)

| Measure | Good | A bit off | A lot off |
|---|---|---|---|
| Final pitch | ≤ 10¢ | 10–25¢ | > 25¢ |
| Settle time | < 80 ms | 80–150 ms | > 150 ms |
| Steadiness (SD) | ≤ 6¢ | 6–12¢ | > 12¢ |
| Timing (fraction of beat) | ≤ 10% | 10–25% | > 25% |

A note's colour is the worst of final pitch, approach and steadiness. The review keeps them separate ("in tune, but found it late").

**Grading presets.** The table is the standard preset. The app uses a **beginner preset** (`GradingThresholds.beginner`): settle limits of 250 / 500 ms instead of 80 / 150, and a late settle only counts as a scoop (a slide into the note, with its hook) when the note really *started* more than 15¢ from the pitch it held. A note that starts on pitch and then wanders before settling is a wobbly start, which is not an approach problem. On four beginner scales (three violin, one viola) this took the share of red notes from 23% to 8%, while real slides, such as a note starting 40¢ sharp and sliding down over half a second, are still flagged. A strictness setting would choose between presets.

## Modes

### Wait mode (pitch only)
The cursor waits on the next expected note. A detected stable pitch within ±50¢ of the target (nearer this note than its neighbours) for ≥100 ms → grade the whole note from its onset, including the approach, then advance. A stable pitch more than 50¢ away = wrong note: mark it and keep waiting. No timing feedback in this mode.

### Plow-through mode (pitch only, the app's default for beginners)
Added after sessions with a viola beginner who could not find the target note: wait mode only makes someone who cannot find the note stop, and a beginner's playing is messy (out of tune, a stray scratch, the tracker hearing the octave, a repeated pitch in one bow). So **any sound moves the cursor on**, and the notes are marked by aligning what was played to the score. Re-running the piece is the way to try again; there is no timeout or skip button. Timing is not graded.

`AlignmentFollower` (IntonationCore), prototype and reasoning in `tools/prototype/follow.py`:

- **Voices.** The stream is split into sounds from the level (a dip in the level is a new bow stroke, the only way to see a repeated pitch) and from steady pitch changes. The tracker's octave flips inside one note are folded into one voice; a sound whose pitch is unclear is still a voice; a voice can hold more than one pitch (a rough note with a ringing string). Sounds under 120 ms are noise.
- **Alignment.** The voices are aligned to the expected notes by sequence alignment (skip, extra, mismatch costs; pitch compared modulo an octave), re-run every ~60 ms on the stream so far. The cursor is one past the last note that has a voice, so it moves while the note still sounds. A stray sound is an extra voice and cannot shift the notes after it.
- **Marks.** When a voice has ended, its note is graded as in wait mode. A voice a semitone or more from its note (folded) is marked **wrong** ("!" with two arrows for too high or too low); a note nobody played, that the player moved past, is **skipped** (grey). The alignment can revise a note when later notes arrive; the last event counts.
- **Cost.** The whole stream is re-analysed on every update: about 1 ms in a Release build for a 17 s piece, about 15 ms in a Debug build, growing with the length of the session. Use one follower per run.
- Two earlier versions are kept: `PlowThroughFollower` (each sound matched to the next note on its own, a ±70¢ window for the expected note; launch with `-greedyPlow`) and the strict wait mode (`WaitModeFollower`, `-waitMode`). The `followMode` default (`alignment`, `plowThrough`, `wait`) also selects one.
- Two strings sounding together (a double stop) is meant to be marked "2" as an unwanted noise. The mark exists; detection is still to do.

### Play-through mode (pitch + timing)
Optional count-in and metronome.

- **Onset detection**: an rms rise for bowed and plucked notes; a **pitch change** for slurred notes (no new bow stroke).
- **Alignment**: match detected notes to expected notes (DTW / sequence alignment on pitch) to tolerate stops, repeats and wrong notes.
- **Tempo**: least-squares fit `onsetSec = a + b * onsetBeat` over aligned notes (per phrase, or a sliding window of ~8 notes to allow tempo drift). Timing error = residual in beats. Leave fermata notes out of the fit and refit after them. The child's own slow tempo is never punished.

### Scale practice
Key comes from the score's key signature. Guess major vs relative minor from the final note. Generate a 1-octave scale in first position for the instrument (2 octaves later). Same engine as wait mode, plus an optional reference tone before each note.

### Ear game
Play a reference note, then a version detuned by ±0/10/25/50¢: "higher, lower, or in tune?" Difficulty adapts.

## Display

- Noteheads coloured by grade: teal = good, amber = a bit off, coral = a lot off.
- **Vertical marks above the staff = pitch**: ▲ sharp, ▼ flat, doubled when a lot off.
- **Horizontal marks below the staff = timing**: → late, ← early.
- **"!" above a note** = it was answered with another note (plow-through mode); the arrows say too high or too low. **"2"** = two strings sounded together.
- **Scoop hook**: a small curve into the notehead (like jazz scoop notation) from the side the pitch came from, coloured by settle time.
- **Review strip** after a take: written length vs played length per note (piano-roll style).
- Per-bar summary for younger players ("bar 5 rushed", "bar 3 high 2nd finger").
- Note-name overlay toggle, English or **Finnish** (H = B♮, B = B♭, Cis, Fis, Es…), drawn as lyric text under the notes.

## Instruments

| Instrument | Open strings | Lowest | Clef |
|---|---|---|---|
| Violin | G3 D4 A4 E5 | G3 196.0 Hz | treble |
| Viola | C3 G3 D4 A4 | C3 130.8 Hz | alto |

Use the ranges to sanity-check transcriptions and to set the pitch search range.

## Score input

- **v1**: type in ABC (beginner pieces are short), or import MusicXML (from MuseScore etc.).
- **v3 photo import**: photo → vision model → ABC → automatic checks → correction view.
  - Checks: every bar adds up to the time signature; all notes are in the instrument's range; accidentals are consistent with the key.
  - Transcribe twice (or with a vision model and homr) and highlight only the bars where the two disagree.
  - Correction view: the photo and the rendered result side by side, with playback; tap a note to fix its pitch or length.
  - Known weak spots of vision models: thin symbols (stems, flags, dots, beams) → rhythm errors; scans/photos are much worse than clean renders. **Don't evaluate with famous tunes**: the model fills them in from memory.

## Milestones

1. **Intonation core (wait mode)**: hard-coded ABC → Verovio render → mic → pitch tracker → NoteAnalyzer → coloured notes + pitch marks + scoop hook. Settings: reference A, thresholds.
   *Done when* playing Happy Birthday colours each note and a deliberate scoop is flagged.
2. Key/scale display, scale practice, ear game, MIDI playback, note names.
3. Play-through mode with timing, review strip, per-bar summary.
4. Score library (save and manage pieces per child), ABC editor.
5. Photo import with checks and the correction view.

## Testing

`IntonationCore` unit tests with **synthetic audio** (generated in the tests):
- steady sine at known cents offsets → final pitch within ±2¢
- noise burst (bow scratch) then a steady tone → no false scoop
- glide from −60¢ to 0 over 150 ms → `.scoop`, settleMs ≈ time to reach −15¢ (~110 ms)
- plateau at −40¢ for 200 ms, then 0 → `.lateCorrection`
- 6 Hz ±20¢ wobble → poor steadiness
- harmonically rich sawtooth-like tone → no octave errors
- decaying pluck → pitch found within 150 ms

Then record real takes from both instruments as regression fixtures.

## Test fixtures

Happy Birthday, violin (D major, A and E strings):

```
X:1
T:Happy Birthday (violin)
M:3/4
L:1/8
Q:1/4=100
K:D
A>A | B2 A2 d2 | c4 A>A | B2 A2 e2 | d4 A>A |
a2 f2 d2 | c2 B2 g>g | f2 d2 e2 | d6 |]
w: A A H A D Cis A A H A E D A A A Fis D Cis H G G Fis D E D
```

Viola (same tune, an octave lower, alto clef):

```
X:2
T:Happy Birthday (viola)
M:3/4
L:1/8
Q:1/4=100
K:D clef=alto
A,>A, | B,2 A,2 D2 | C4 A,>A, | B,2 A,2 E2 | D4 A,>A, |
A2 F2 D2 | C2 B,2 G>G | F2 D2 E2 | D6 |]
```

## Open questions

- Pitch algorithm: YIN vs McLeod. Benchmark both on real recordings of the kids' instruments.
- Reference A: 440 or 442? Ask the teacher.
- Are the practice notes printed or handwritten? (This decides how useful photo import can be.)
- Repeated notes with a quick bow change and no silence: does confidence drop enough to split them, or do we need an RMS-dip onset detector? Check on real recordings.
- Equal temperament only, or later an option to grade against open strings / just intervals?
