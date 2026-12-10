"""Score follow.py (voices + alignment) over a set of recordings, one row each, so a change to the algorithm
can be measured instead of judged on one recording at a time.

    python3 -I tools/prototype/score_recordings.py                      # dist/recordings.tsv (private, gitignored)
    python3 -I tools/prototype/score_recordings.py my.tsv -v            # -v: the alignment of each recording
    python3 -I tools/prototype/score_recordings.py --scales-pack        # the public scale pack (samples/violin-scales)

The manifest is tab separated: path, expected, options. See recordings.example.tsv.
  expected  notes ("D4 D4 E4 D4") or "scale C3" / "scale D3 minor" (one octave up and back down)
  options   "partial" when the take stops before the end of the expected notes
Recordings of the children stay out of the repo: the manifest, the converted audio and the pitch cache all live in
dist/ (gitignored). Columns of the table:
  matched   expected notes that got a voice          skipped   expected notes nobody played
  extra     sounds that are no expected note         |c| mean  mean absolute pitch error of the matched notes (cents)
  >25c      matched notes more than 25 cents off     octave    matched notes the tracker put in another octave
A recording is "clean" when every expected note is matched with no extra sound.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import follow  # noqa: E402
import proto  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
CONVERTED = os.path.join(HERE, "dist", ".converted")


def to_wav(path: str) -> str:
    """The recording as a wav (m4a and friends are converted once, into dist/.converted)."""
    if path.lower().endswith(".wav"):
        return path
    os.makedirs(CONVERTED, exist_ok=True)
    out = os.path.join(CONVERTED, os.path.basename(path).replace(" ", "_") + f".{os.path.getsize(path)}.wav")
    if not os.path.exists(out):
        if shutil.which("afconvert"):
            subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", path, out], check=True)
        elif shutil.which("ffmpeg"):
            subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", path, "-acodec", "pcm_s16le", out], check=True)
        else:
            raise SystemExit(f"need afconvert (macOS) or ffmpeg to convert {path}")
    return out


def expand(expected: str) -> str:
    parts = expected.split()
    if parts and parts[0] == "scale":
        return follow.scale_names(parts[1], parts[2] if len(parts) > 2 else "major")
    return expected


def score(wav: str, expected: str, partial: bool = False, verbose: bool = False) -> dict:
    frames = proto.load_frames(wav)
    voices = follow.find_voices(frames)
    exp = [proto.parse_note(x) for x in expected.split()]
    path = follow.align(voices, exp, free_end=partial)
    pairs = {j: i for i, j in path if i is not None and j is not None}
    cents, octaves = [], 0
    for j, i in pairs.items():
        v = voices[i]
        if v.midi is None:
            continue
        pitch, _ = follow.best_pitch(v, exp[j])
        c, o = follow.fold_cents(pitch, exp[j])
        cents.append(abs(c))
        octaves += (o != 0) or v.octave_flips > 0.1
    last = max(pairs, default=-1)
    skipped = [j for i, j in path if i is None and (not partial or j < last)]
    extras = [i for i, j in path if j is None]
    if verbose:
        follow.report(wav, expected, partial)
    return dict(expected=len(exp), voices=len(voices), matched=len(pairs), skipped=len(skipped), extra=len(extras),
                mean_c=float(np.mean(cents)) if cents else 0.0, over25=sum(c > 25 for c in cents), octave=octaves)


def row(name: str, r: dict) -> str:
    clean = r["skipped"] == 0 and r["extra"] == 0
    return (f"{name[:34]:34} {r['expected']:4d} {r['voices']:6d} {r['matched']:7d} {r['skipped']:7d} {r['extra']:5d} "
            f"{r['mean_c']:7.1f} {r['over25']:5d} {r['octave']:6d}  {'clean' if clean else ''}")


HEADER = f"{'recording':34} {'exp':>4} {'voices':>6} {'matched':>7} {'skipped':>7} {'extra':>5} {'|c|mean':>7} {'>25c':>5} {'octave':>6}"


def total(rows: list[dict]) -> str:
    n = sum(r["expected"] for r in rows)
    m = sum(r["matched"] for r in rows)
    return (f"{'TOTAL':34} {n:4d} {sum(r['voices'] for r in rows):6d} {m:7d} {sum(r['skipped'] for r in rows):7d} "
            f"{sum(r['extra'] for r in rows):5d}   -> {m / n:.1%} of expected notes matched, "
            f"{sum(1 for r in rows if r['skipped'] == 0 and r['extra'] == 0)} of {len(rows)} recordings clean")


def from_manifest(path: str, verbose: bool) -> list[dict]:
    rows = []
    print(HEADER)
    for line in open(path):
        line = line.rstrip("\n")
        if not line.strip() or line.startswith("#"):
            continue
        cols = line.split("\t")
        rec, expected = os.path.expanduser(cols[0]), expand(cols[1])
        partial = len(cols) > 2 and "partial" in cols[2]
        if not os.path.exists(rec):
            print(f"{os.path.basename(rec)[:34]:34} (file not found)")
            continue
        r = score(to_wav(rec), expected, partial, verbose)
        rows.append(r)
        print(row(os.path.basename(rec), r))
    return rows


def from_scales_pack(verbose: bool) -> list[dict]:
    """The public good-scales pack, with the mislabelled and truncated files handled as in proto.py."""
    import glob
    import re
    d = os.environ.get("VIOLIN_SCALES_DIR") or os.path.join(HERE, "samples", "violin-scales")
    rows = []
    print(HEADER)
    for f in sorted(glob.glob(os.path.join(d, "*.wav"))):
        m = re.search(r"/(\d+)__mtg__violin-([adg])-(major|natural-minor)\.wav$", f)
        if not m:
            continue
        tag = m.group(1)
        tonic, mode = proto.SCALE_ACTUAL.get(tag, (m.group(2), m.group(3)))
        up = [proto.SCALE_START[tonic] + i for i in proto.SCALE_STEPS[mode]]
        exp = (up + up[-2::-1])[:proto.SCALE_TRUNCATED.get(tag, 15)]
        r = score(f, " ".join(proto.midi_name(x) for x in exp), partial=tag in proto.SCALE_TRUNCATED)
        rows.append(r)
        print(row(f"{tag} {tonic}-{mode}", r))
    return rows


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("-")]
    verbose = "-v" in sys.argv
    if "--scales-pack" in sys.argv:
        rows = from_scales_pack(verbose)
    else:
        manifest = args[0] if args else os.path.join(HERE, "dist", "recordings.tsv")
        if not os.path.exists(manifest):
            raise SystemExit(f"no manifest at {manifest}; see recordings.example.tsv")
        rows = from_manifest(manifest, verbose)
    if rows:
        print("-" * 100)
        print(total(rows))
