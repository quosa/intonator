# Parity fixtures

`parity-*.json` hold the pitch frames (numbers only, no audio) of three recordings from the public scale pack,
and what the Python prototype `tools/prototype/follow.py` makes of them (voices, alignment, and the grade of each
note with the beginner thresholds). `parity-wobbly.json` is the clean scale with a +-25 cent wobble added to the
start of every note, so that the beginner grading rule is exercised (the pack's players do not wobble). `ParityTests`
feeds the same frames to `VoiceFinder` and `VoiceAligner` (and streams them through `AlignmentFollower`) and expects the
same answer, so the Swift port cannot
drift from the prototype unnoticed. Regenerate them with `python3 -I tools/prototype/make_parity_fixtures.py`
(needs the samples: `tools/prototype/fetch_samples.sh scales`).

The frames come from recordings by MTG, Freesound pack 20226 "Violin scales", licensed CC BY 3.0
(https://creativecommons.org/licenses/by/3.0/); see `tools/prototype/samples/ATTRIBUTION.md`.
