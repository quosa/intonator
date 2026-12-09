# Test samples

Real violin recordings for the checks in `tools/prototype/proto.py`. The audio is **not in git**
(about 360 MB): it is published as assets of a GitHub release and downloaded into this directory,
which is gitignored except for this file and `ATTRIBUTION.md`. All recordings come from Freesound
under CC BY 3.0 / 4.0; see `ATTRIBUTION.md` for the credit lines and keep it up to date.

## Getting the samples

```sh
tools/prototype/fetch_samples.sh              # latest samples-* release, set "core" (38 MB)
tools/prototype/fetch_samples.sh all          # every set: core, badly, scales, scales-badly (357 MB)
tools/prototype/fetch_samples.sh -t samples-v1 core   # a specific release
```

"Latest" is the newest published release whose tag starts with `samples-`. Downloads are checked
against the `.sha256` assets, and a set already fetched at that tag is skipped. Without the
samples, `python3 -I tools/prototype/proto.py` still passes: the real-recording checks print `SKIP`.
The release holds only files that a check uses; the full Freesound packs (about 1.2 GB) are not needed.
CI fetches the `core` set only (`.github/workflows/core.yml`, job `prototype`).

## What is where, and what uses it

| Path | Set | What it is | Used by |
|---|---|---|---|
| `violin-d5.wav` | core | one sustained D5, about A=442 | `run_checks`: "real D5" checks (one note, near A=440, graded good at A=442, steady) |
| `violin-g4-bad-pitch.wav` | core | G4 that slides up from about 60 cents flat | `run_checks`: "real G4 bad pitch" checks (scoop, bad approach, settled pitch fine). Also in the `badly` pack. |
| `violin-single-notes/` | core | 141 single notes, A=442. Only the 73 `violin-<note>.wav` files are used; the `overall-quality-of-single-note-*` names drop the "sharp", so the note cannot be read from the name | `check_single_note_pack`: target note parsed from the file name; name matches, held pitch within 35 cents, median error under 10 cents, at most 5% flagged as non-clean approach. Notes above `F_MAX` (G6) are skipped. Override the directory with `$VIOLIN_SINGLE_NOTES_DIR`. |
| `hoochie_violin.wav` | core | 55 s solo, "Streets of Cairo" impression | `check_hoochie`: 17 per-figure cases (`HOOCHIE_CASES` in `proto.py`), each a short run of the tune with its expected notes. Also usable by hand: `python3 -I tools/prototype/proto.py --notes <file> [--expect "D4 E4 ..."]` |
| `violin-single-notes-played-badly/` | badly | single notes with a named defect; only `bad-pitch` and `bad-dynamics-tremolo` are in the release | `check_played_badly_pack`: `bad-pitch` is caught in at least 90% and `bad-dynamics-tremolo` is flagged unsteady in at least 50%. Override with `$VIOLIN_SINGLE_NOTES_BADLY_DIR`. |
| `violin-scales/` | scales | 74 scales (A, D, G major and natural minor), one octave up and back down, A=442 | `check_scales_pack`: the 15 notes come out in order in at least 90% of the files, and at most 5% / 3% / 2% of notes are graded bad on pitch / approach / steadiness. Graded at A=440. Every third file unless `$SCALES_ALL=1`. Override with `$VIOLIN_SCALES_DIR`. |
| `violin-scales-played-badly/` | scales-badly | the scales with a named defect; only `bad-pitch-staccato` is in the release | `check_scales_pack`: more than 20% of notes are over 25 cents off in at least 90% of the files. Override with `$VIOLIN_SCALES_BADLY_DIR`. |

### Known issues in the hoochie cases

Cases flagged `known_issue` print `XFAIL` instead of failing, and **fail once they start passing**, so the
flag gets removed when a fix lands. One is left:

- **Octave error after a jump up** (16.0-16.5 s). The tracker reports D4 and E4 for notes that are
  really D5 and E5 (a spectrum check shows no energy at E4).

Fixed: **notes slurring into one** (E to a flat F, G4 down to F#4 in the scales). The player's flat F is only
55-75 cents from E, under the segmenter's 70 cent threshold, and the G4 to F#4 move is a 140 ms portamento.
`step_cents` (prototype `SegParams`, Swift `SegmenterParameters`, default 55) with `plateau_ms`, `plateau_cents`
and `transition_ms` now splits when two steady plateaus that far apart are joined by a short transition. Slow
glides (scoops) have no steady first plateau and are not affected. If it proves too finicky on real beginners,
raise `step_cents` or set it to 0.

The score itself (songscription.ai, picture only) was read by hand; bars 20-23 (26-31 s) are left out of
the cases because the performance there does not line up with it, and the closing cadence after 46 s is not in the score.

The scale pack has eight mislabelled files and one that ends early; `SCALE_ACTUAL` and `SCALE_TRUNCATED` in
`proto.py` list them. Notes after the last expected note are ignored: they are release noise, and the follower is done by then.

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
