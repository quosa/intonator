# Sample attribution

Real recordings used by the checks in `tools/prototype/proto.py`. All are from
Freesound and used under Creative Commons Attribution licenses. They are **not**
stored in git: `tools/prototype/fetch_samples.sh` downloads them from a GitHub
release, and `package_samples.sh` builds that release archive from this directory.
This file is also packed into the archive. Files are unmodified.

## violin-d5.wav

Violin - D5 by MTG -- https://freesound.org/s/356181/ -- License: Attribution 3.0
(https://creativecommons.org/licenses/by/3.0/)

24-bit mono 48 kHz. A single sustained D5, tuned about 10 cents sharp of A=440
(about A=442).

## violin-g4-bad-pitch.wav

Violin - G4 - bad-pitch by MTG -- https://freesound.org/s/356183/ -- License: Attribution 3.0
(https://creativecommons.org/licenses/by/3.0/)

24-bit mono 48 kHz. A sustained G4 that starts about 60 cents flat and slides up into
pitch over more than a second. The approach should be flagged as a bad scoop, even
though the settled pitch is fine.

## violin-single-notes/

Violin single notes (pack 20224) by MTG -- https://freesound.org/people/MTG/packs/20224/
-- License: Attribution 3.0 (https://creativecommons.org/licenses/by/3.0/)

141 single-note violin recordings from the good-sounds.org project (Music Technology
Group, Universitat Pompeu Fabra), 24-bit mono 48 kHz, tuning reference A=442. Per-sound
URLs and licenses are in `violin-single-notes/_readme_and_license.txt`. The
`overall-quality-of-single-note-*` file names drop the "sharp" of sharp notes, so only the
plain `violin-<note>.wav` files are used by the checks.

## violin-single-notes-played-badly/

Violin single notes (played badly) (pack 20223) by MTG -- https://freesound.org/people/MTG/packs/20223/
-- License: Attribution 3.0 (https://creativecommons.org/licenses/by/3.0/)

658 single-note violin recordings from the good-sounds.org project (Music Technology
Group, Universitat Pompeu Fabra), 24-bit mono 48 kHz, played with deliberate defects named
in the file (`bad-pitch`, `bad-attack`, `bad-dynamics[-crescendo|-decrescendo|-tremolo]`,
`bad-richness`, `bad-timbre`). Per-sound URLs and licenses are in
`violin-single-notes-played-badly/_readme_and_license.txt`. This pack includes
`violin-g4-bad-pitch.wav` (Freesound 356183), also kept as a standalone copy above. The
`overall-quality-of-single-note-*` files have the same name problem as in pack 20224.

## hoochie_violin.wav

hoochie_violin.wav by FreqMan -- https://freesound.org/s/42954/ -- License: Attribution 4.0
(https://creativecommons.org/licenses/by/4.0/)

16-bit stereo 44.1 kHz, 55 s. Solo violin, a short impression of "The Streets of Cairo",
played by Howard Geisel (per the Freesound description).
