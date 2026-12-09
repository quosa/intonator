# Test samples

Real violin recordings for the checks in `tools/prototype/proto.py`. The audio is **not in git**
(about 530 MB): it is published as assets of a GitHub release and downloaded into this directory,
which is gitignored except for this file and `ATTRIBUTION.md`. All recordings come from Freesound
under CC BY 3.0 / 4.0; see `ATTRIBUTION.md` for the credit lines and keep it up to date.

## Getting the samples

```sh
tools/prototype/fetch_samples.sh              # latest samples-* release, set "core" (83 MB)
tools/prototype/fetch_samples.sh all          # also the "badly" set (+445 MB)
tools/prototype/fetch_samples.sh -t samples-v1 core   # a specific release
```

"Latest" is the newest published release whose tag starts with `samples-`. Downloads are checked
against the `.sha256` assets, and a set already fetched at that tag is skipped. Without the
samples, `python3 -I tools/prototype/proto.py` still passes: the real-recording checks print `SKIP`.
CI fetches the `core` set only (`.github/workflows/core.yml`, job `prototype`).

## What is where, and what uses it

| Path | Set | What it is | Used by |
|---|---|---|---|
| `violin-d5.wav` | core | one sustained D5, about A=442 | `run_checks`: "real D5" checks (one note, near A=440, graded good at A=442, steady) |
| `violin-g4-bad-pitch.wav` | core | G4 that slides up from about 60 cents flat | `run_checks`: "real G4 bad pitch" checks (scoop, bad approach, settled pitch fine). Also in the `badly` pack. |
| `violin-single-notes/` | core | 141 single notes, A=442. Only the 73 `violin-<note>.wav` files are used; the `overall-quality-of-single-note-*` names drop the "sharp", so the note cannot be read from the name | `check_single_note_pack`: target note parsed from the file name; name matches, held pitch within 35 cents, median error under 10 cents, at most 5% flagged as non-clean approach. Notes above `F_MAX` (G6) are skipped. Override the directory with `$VIOLIN_SINGLE_NOTES_DIR`. |
| `hoochie_violin.wav` | core | 55 s solo, "Streets of Cairo" impression | `check_hoochie`: 17 per-figure cases (`HOOCHIE_CASES` in `proto.py`), each a short run of the tune with its expected notes. Also usable by hand: `python3 -I tools/prototype/proto.py --notes <file> [--expect "D4 E4 ..."]` |
| `violin-single-notes-played-badly/` | badly | 658 notes with a named defect (`bad-pitch`, `bad-attack`, `bad-dynamics*`, `bad-richness`, `bad-timbre`) | `check_played_badly_pack`: only `bad-pitch` (caught in at least 90%) and `bad-dynamics-tremolo` (flagged unsteady in at least 50%). The other defects and the `overall-quality-*` files are unused. Override with `$VIOLIN_SINGLE_NOTES_BADLY_DIR`. |

### Known issues in the hoochie cases

Cases flagged `known_issue` print `XFAIL` instead of failing, and **fail once they start passing**, so the
flag gets removed when a fix lands. One is left:

- **Octave error after a jump up** (16.0-16.5 s). The tracker reports D4 and E4 for notes that are
  really D5 and E5 (a spectrum check shows no energy at E4).

Fixed: **E and F slurring into one note** (four cases). The player's F is 25-40 cents flat, so the step
from E is only about 55-75 cents, under the segmenter's 70 cent change threshold, and the segmenter's
reference pitch followed the step. `step_cents` (prototype `SegParams`, Swift `SegmenterParameters`,
default 55) now splits on a quick, steady step of that size; slow glides (scoops) are not affected.
Side effect measured on the sample packs: 1 of 71 single notes gains a 0.14 s tail segment, and 5 of
71 bad-pitch / tremolo files split once. If it proves too finicky on real beginners, raise it or set it to 0.

The score itself (songscription.ai, picture only) was read by hand; bars 20-23 (26-31 s) are left out of
the cases because the performance there does not line up with it, and the closing cadence after 46 s is not in the score.

Nothing on the Swift side (`IntonationCore`) uses these yet. A check added to `proto.py` should get
the same behaviour in the Swift tests when it covers an algorithm change.

## Making a new release

Do this when a sample is added, replaced or removed, or a set is added.

1. Change the files in this directory. Keep the names the checks expect (see the table).
2. Update `ATTRIBUTION.md`: title, author, Freesound URL and license for every file or pack,
   and note anything you modified (CC BY requires saying so). Do not add recordings of the
   children or their sheet music: the repo is public.
3. A new set, or a changed one, also needs `package_samples.sh` (a `pack <name> <paths...>` line)
   and `fetch_samples.sh` (the `ALL_SETS` list). Keep `core` small, since CI downloads it on every run.
4. Build the archives and checksums into `tools/prototype/dist/` (gitignored):
   ```sh
   tools/prototype/package_samples.sh
   ```
5. Publish under a **new** tag `samples-vN`. The `samples-` prefix is required, or
   `fetch_samples.sh` will not find the release. Never replace the assets of an existing tag: CI and
   other checkouts may rely on it. Needs write access to the repo.
   ```sh
   gh release create samples-vN tools/prototype/dist/samples-* \
     --repo quosa/intonator --target main \
     --title "Test samples vN" \
     --notes "What changed. Freesound recordings, CC BY; see ATTRIBUTION.md inside the archives."
   ```
   Keep the asset names `samples-<set>.tar.gz` and `samples-<set>.tar.gz.sha256` exactly.
6. Check it from a clean place (a fresh clone, or move `samples/` aside), then run the suite:
   ```sh
   tools/prototype/fetch_samples.sh -t samples-vN all
   python3 -I tools/prototype/proto.py
   ```
7. Commit the code and `ATTRIBUTION.md` / `README.md` changes. `fetch_samples.sh` without `-t` picks
   up the new release as soon as it is published, so merge the matching `proto.py` changes first
   or together, or the old checks may fail against the new audio.
