# Parity fixtures

`parity-*.json` hold the pitch frames (numbers only, no audio) of three recordings from the public scale pack,
and what the Python prototype `tools/prototype/follow.py` makes of them (voices and alignment). `ParityTests`
feeds the same frames to `VoiceFinder` and `VoiceAligner` and expects the same answer, so the Swift port cannot
drift from the prototype unnoticed. Regenerate them with `python3 -I tools/prototype/make_parity_fixtures.py`
(needs the samples: `tools/prototype/fetch_samples.sh scales`).

The frames come from recordings by MTG, Freesound pack 20226 "Violin scales", licensed CC BY 3.0
(https://creativecommons.org/licenses/by/3.0/); see `tools/prototype/samples/ATTRIBUTION.md`.
