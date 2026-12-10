# Intonator

iPad app that listens to a child playing violin or viola and marks each note of the practice piece as in tune, sharp or flat (a bit / a lot), flags notes that slide into pitch, and later adds timing feedback and scale practice. Personal project, distributed to family iPads via TestFlight.

The full spec, with decisions and milestones, is in `docs/SPEC.md`. Read it before larger changes.

## Layout

- `IntonationCore/`: Swift package with all audio analysis and grading. Pure Swift; uses Accelerate only behind `#if canImport(Accelerate)`, so it builds and tests on Linux too.
- `tools/prototype/proto.py`: NumPy reference implementation of the same analysis. Use it to tune thresholds and to analyse real recordings (`python3 -I tools/prototype/proto.py take.wav 69`).
- `App/`: SwiftUI app. `project.yml` is the XcodeGen spec; the Xcode project and `Info.plist` are generated, not committed. Verovio (score rendering) comes in via SwiftPM, pinned to a commit.
  - `ScoreEngine`: Verovio → SVG pages + `ExpectedNote`s (timemap + MIDI values)
  - `ScoreWebView`: SVG in a WKWebView; JS `applyState` colours notes and draws arrows, scoop hooks and names
  - `AudioListener`: mic → `PitchTracker` → `WaitModeFollower` on a background queue
  - `PracticeSession`: app state, settings, feedback text

## Commands

```sh
cd IntonationCore && swift test          # unit tests (synthetic signals)
python3 -I tools/prototype/proto.py      # prototype checks (needs numpy)
App/open-xcode.sh                        # app: generate project, open Xcode (macOS, needs xcodegen)
```

CI:
- `core.yml`: Swift tests on Linux and macOS, prototype checks.
- `app.yml`: builds the app for an iPad simulator and uploads screenshots of the `-demo` launch mode (sample marks) as an artifact. Check them after UI changes.
- `release.yml` (manual): signed build to TestFlight or an Ad Hoc .ipa, using the App Store Connect API key secrets.

## Conventions

- Test analysis behaviour with synthetic signals from `ToneSynth` (known pitch tracks: glides, plateaus, wobble, scratch). Add a test for every behaviour change.
- When changing an analysis algorithm or threshold, change `proto.py` to match and keep both test suites passing.
- The voice finder and aligner (`Voices.swift`, `VoiceAligner.swift`) are ports of `tools/prototype/follow.py`. Change them together, keep `test_follow.py` and `ParityTests` passing, and regenerate the parity fixtures with `tools/prototype/make_parity_fixtures.py`. `score_recordings.py` measures a change on recordings (the children's stay out of the repo).
- Thresholds live in `GradingThresholds` / `SegmenterParameters` / `WaitModeFollower.Parameters`; they are meant to be user-tunable, so don't hard-code them elsewhere.
- Don't commit recordings or photos of the children or their sheet music. The repo is public.
- No attribution lines in commit messages or PR descriptions: no "Generated with Claude Code", `Co-Authored-By` or `Claude-Session` trailers.
