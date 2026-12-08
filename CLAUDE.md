# Intonator

iPad app that listens to a child playing violin or viola and marks each note of the practice piece as in tune, sharp or flat (a bit / a lot), flags notes that slide into pitch, and later adds timing feedback and scale practice. Personal project, distributed to family iPads via TestFlight.

The full spec, with decisions and milestones, is in `docs/SPEC.md`. Read it before larger changes.

## Layout

- `IntonationCore/`: Swift package with all audio analysis and grading. Pure Swift; uses Accelerate only behind `#if canImport(Accelerate)`, so it builds and tests on Linux too.
- `tools/prototype/proto.py`: NumPy reference implementation of the same analysis. Use it to tune thresholds and to analyse real recordings (`python3 -I tools/prototype/proto.py take.wav 69`).
- `App/`: SwiftUI app (not started yet; milestone 1 in the spec).

## Commands

```sh
cd IntonationCore && swift test          # unit tests (synthetic signals)
python3 -I tools/prototype/proto.py      # prototype checks (needs numpy)
```

CI (`.github/workflows/core.yml`) runs the Swift tests on Linux and macOS and the prototype checks.

## Conventions

- Test analysis behaviour with synthetic signals from `ToneSynth` (known pitch tracks: glides, plateaus, wobble, scratch). Add a test for every behaviour change.
- When changing an analysis algorithm or threshold, change `proto.py` to match and keep both test suites passing.
- Thresholds live in `GradingThresholds` / `SegmenterParameters` / `WaitModeFollower.Parameters`; they are meant to be user-tunable, so don't hard-code them elsewhere.
- Don't commit recordings or photos of the children or their sheet music. The repo is public.
- No attribution lines in commit messages or PR descriptions: no "Generated with Claude Code", `Co-Authored-By` or `Claude-Session` trailers.
