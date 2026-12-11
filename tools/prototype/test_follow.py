"""Checks for follow.py (voices + alignment) on synthetic playing.

    python3 -I tools/prototype/test_follow.py

Each check builds a played sequence from synth_bowed tones (with the messiness of a beginner: out of tune,
an octave ghost, a stray sliver, a skipped note, a repeated pitch in one bow) and says what the voices and the
alignment should make of it. Real recordings are checked by score_recordings.py (they stay out of the repo).
"""

from __future__ import annotations

import math
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import follow  # noqa: E402
import proto  # noqa: E402

SR = proto.SR
ok = True


def check(name: str, cond: bool, info: str = "") -> None:
    global ok
    ok &= bool(cond)
    print(f"{'PASS' if cond else 'FAIL'}  {name}  {info}")


def hz(midi: int) -> float:
    return proto.midi_to_hz(midi)


def play(midi: int, ms: float = 500, cents: float = 0.0, amp: float = 0.3, gap: float = 60) -> np.ndarray:
    tone = proto.synth_bowed(proto.track_const(cents, ms), hz(midi), amp=amp)
    return np.concatenate([tone, proto.silence(gap)])


def run(signal: np.ndarray, expected: list[int], free_end: bool = False):
    frames = proto.track(signal)
    voices = follow.find_voices(frames)
    path = follow.align(voices, expected, free_end=free_end)
    matched = {j: i for i, j in path if i is not None and j is not None}
    skipped = [j for i, j in path if i is None]
    extras = [i for i, j in path if j is None]
    return voices, matched, skipped, extras


SCALE = [48, 50, 52, 53, 55]          # C3 D3 E3 F3 G3 on a viola


def main() -> bool:
    lead = proto.silence(300)

    # notes in order
    s = np.concatenate([lead] + [play(m) for m in SCALE])
    voices, matched, skipped, extras = run(s, SCALE)
    check("in order: every note matched, nothing extra", len(matched) == 5 and not skipped and not extras,
          f"{len(voices)} voices, matched {sorted(matched)}")

    # slurred: no pause at all between the notes, only the pitch changes
    s = np.concatenate([lead] + [play(m, gap=0) for m in SCALE])
    voices, matched, skipped, extras = run(s, SCALE)
    check("slurred notes (no pause) are separate voices", len(matched) == 5 and not skipped and not extras,
          f"{len(voices)} voices")

    # out of tune by up to 45 cents: still the right notes, with the right cents
    off = [+45, -40, +30, -45, +35]
    s = np.concatenate([lead] + [play(m, cents=c) for m, c in zip(SCALE, off)])
    voices, matched, skipped, extras = run(s, SCALE)
    cents = [follow.fold_cents(follow.best_pitch(voices[matched[j]], SCALE[j])[0], SCALE[j])[0] for j in sorted(matched)]
    check("out of tune: matched in order with the right cents",
          len(matched) == 5 and all(abs(c - o) < 12 for c, o in zip(cents, off)), f"{[round(c) for c in cents]}")

    # a quiet octave ghost right after a note (the tracker hearing the ring of a low string): absorbed into the note
    s = np.concatenate([lead, play(48), play(50, gap=10), play(50 + 12, ms=400, amp=0.04), play(52), play(53), play(55)])
    voices, matched, skipped, extras = run(s, SCALE)
    check("octave ghost: all five notes matched in order, none lost to the ghost", len(matched) == 5 and not skipped,
          f"matched {sorted(matched)}, extras {extras}")
    d3 = voices[matched[1]]
    check("octave ghost: absorbed as octave flips, the note is still D3", d3.octave_flips > 0.1 and abs(follow.fold_cents(d3.midi, 50)[0]) < 15,
          f"flips {d3.octave_flips:.0%}, {proto.midi_name(round(d3.midi))}")

    # a short stray sound between two notes must not consume an expected note (it may count as an extra voice)
    s = np.concatenate([lead, play(48), play(50), play(66, ms=80, amp=0.1), play(52), play(53), play(55)])
    voices, matched, skipped, extras = run(s, SCALE)
    check("a short sliver does not derail the notes after it", len(matched) == 5 and not skipped,
          f"{len(voices)} voices, matched {sorted(matched)}, extras {extras}")

    # a louder, longer stray note of the wrong pitch between two notes is an extra voice, not the next note
    s = np.concatenate([lead, play(48), play(50), play(61, ms=300), play(52), play(53), play(55)])
    voices, matched, skipped, extras = run(s, SCALE)
    check("a stray wrong note between two notes is extra, and the rest still matches", len(matched) == 5 and len(extras) == 1,
          f"matched {sorted(matched)}, extras {extras}")

    # one expected note not played
    s = np.concatenate([lead, play(48), play(50), play(53), play(55)])
    voices, matched, skipped, extras = run(s, SCALE)
    check("a skipped note is reported as skipped", skipped == [2] and len(matched) == 4, f"skipped {skipped}")

    # the take stops before the end: trailing notes are not reported as skipped
    s = np.concatenate([lead, play(48), play(50), play(52)])
    _, matched, skipped, _ = run(s, SCALE, free_end=True)
    _, _, skipped_full, _ = run(s, SCALE, free_end=False)
    check("a take that stops early (free end) has no trailing skips", not skipped and len(matched) == 3
          and skipped_full == [3, 4], f"free {skipped}, strict {skipped_full}")

    # the tracker puts a stretch of one note in the octave above: still one voice, graded at its folded pitch
    sig = np.concatenate([lead, play(48, ms=1200)])
    frames = proto.track(sig)
    t = np.array([f.t for f in frames])
    flipped = [proto.Frame(f.t, f.f0 * 2 if 0.9 < f.t < 1.2 else f.f0, f.conf, f.rms) for f in frames]
    voices = follow.find_voices(flipped)
    check("octave flips inside a note: still one voice", len(voices) == 1 and voices[0].octave_flips > 0.1,
          f"{len(voices)} voices, flips {voices[0].octave_flips:.0%}" if voices else "no voices")
    if voices:
        c, o = follow.fold_cents(voices[0].midi, 48)
        check("octave flips inside a note: pitch folded to the real note", abs(c) < 10 and o == 0, f"{c:+.0f}c, octave {o:+d}")

    # a repeated pitch in one bow, only a dip in the level between the two (no gap, no pitch change)
    tone = proto.synth_bowed(proto.track_const(0, 1000), hz(57))
    tt = np.arange(len(tone)) / SR
    dip = 1 - 0.95 * np.exp(-(((tt - 0.5) / 0.03) ** 2))
    s = np.concatenate([lead, tone * dip, proto.silence(80)])
    voices, matched, skipped, extras = run(s, [57, 57])
    check("repeated pitch split at a level dip: two voices, both matched", len(voices) == 2 and len(matched) == 2,
          f"{len(voices)} voices")
    voices, matched, skipped, extras = run(s, [57, 59])
    check("... and when the score has no repeat, the second A is not taken for the next note",
          1 not in matched or voices[matched[1]].midi is None or abs(voices[matched[1]].midi - 59) > 1, f"matched {matched}")

    # a sharp second note is the second note, not a skip (the E that was 57 cents sharp on a real recording)
    s = np.concatenate([lead, play(48), play(52, cents=57), play(53)])
    voices, matched, skipped, extras = run(s, [48, 52, 53])
    check("a note 57 cents sharp stays itself", len(matched) == 3 and not skipped, f"matched {sorted(matched)}")

    # a semitone step between two slurred notes, the second one sharper than the first (D5 +9c to C#5 +30c is 79c)
    s = np.concatenate([lead, play(74, cents=9, gap=0), play(73, cents=30, gap=0), play(71, cents=10)])
    voices, matched, skipped, extras = run(s, [74, 73, 71])
    check("a 79 cent step between slurred notes is two voices", len(matched) == 3 and not skipped, f"{len(voices)} voices")

    # a note nearly a semitone sharp (a D at +92 cents on a real recording) is still that note, not a skipped
    # note plus an extra voice, as long as it is the sound in that place of the sequence
    s = np.concatenate([lead, play(48), play(50, cents=92), play(52), play(53)])
    voices, matched, skipped, extras = run(s, [48, 50, 52, 53])
    check("a note 92 cents sharp is still its note", len(matched) == 4 and not skipped and not extras,
          f"matched {sorted(matched)}, skipped {skipped}, extras {extras}")

    # grading, as the app shows it (beginner preset): colours, marks and the line it ends with
    def graded(signal, expected):
        frames = proto.track(signal)
        voices = follow.find_voices(frames)
        path = follow.align(voices, expected, free_end=True)
        return follow.grade_alignment(voices, expected, path, proto.Thresholds.beginner())

    gs = graded(np.concatenate([lead] + [play(m) for m in SCALE]), SCALE)
    check("grading: steady in-tune notes are green, the closing line counts them",
          all(g.kind == "graded" and g.colour == 0 for g in gs) and follow.summary(gs) == "Done! 5 of 5 notes clean, 5 in tune.",
          f"{[g.colour for g in gs]} {follow.summary(gs)}")
    gs = graded(np.concatenate([lead, play(48), play(52, cents=57), play(53)]), [48, 52, 53])
    check("grading: a note 57 cents sharp is red with two arrows up, not skipped",
          gs[1].kind == "graded" and gs[1].colour == 2 and gs[1].pitch_level == 2 and gs[1].pitch_dir == 1
          and "sharp" in follow.describe(gs[1]), f"{gs[1].kind} colour {gs[1].colour} {follow.describe(gs[1])}")
    gs = graded(np.concatenate([lead, play(48), play(51), play(52)]), [48, 50, 52])
    check("grading: a note a semitone off (51 for 50) is wrong, with the pitch that was played",
          gs[1].kind == "wrong" and gs[1].wrong and abs(gs[1].played - 51) < 0.2 and gs[1].colour == 2
          and follow.describe(gs[1]).startswith("played D#3, wanted D3"), f"{gs[1].kind} {follow.describe(gs[1])}")
    gs = graded(np.concatenate([lead, play(48), play(50), play(53), play(55)]), SCALE)
    check("grading: a note the player moved past is skipped (grey)", gs[2].kind == "skipped" and gs[2].colour == -1,
          f"{[g.kind for g in gs]}")
    gs = graded(np.concatenate([lead, play(48), play(50)]), SCALE)
    check("grading: notes not reached yet are left alone", [g.kind for g in gs][2:] == ["unplayed"] * 3, f"{[g.kind for g in gs]}")

    check_scale_pack()
    return ok


def check_scale_pack() -> None:
    """The public good-scales pack (samples/violin-scales, fetched with fetch_samples.sh scales): every third file,
    or all with $SCALES_ALL. Mislabelled and truncated files are handled as in proto.py."""
    import glob
    import re
    import score_recordings
    d = os.environ.get("VIOLIN_SCALES_DIR") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "samples", "violin-scales")
    files = [f for f in sorted(glob.glob(os.path.join(d, "*.wav"))) if re.search(r"/\d+__mtg__violin-[adg]-(major|natural-minor)\.wav$", f)]
    if not files:
        print(f"SKIP  scale pack (no files in {d})")
        return
    if not os.environ.get("SCALES_ALL"):
        files = files[::3]
    rows = []
    for f in files:
        m = re.search(r"/(\d+)__mtg__violin-([adg])-(major|natural-minor)\.wav$", f)
        tag = m.group(1)
        tonic, mode = proto.SCALE_ACTUAL.get(tag, (m.group(2), m.group(3)))
        up = [proto.SCALE_START[tonic] + i for i in proto.SCALE_STEPS[mode]]
        exp = (up + up[-2::-1])[:proto.SCALE_TRUNCATED.get(tag, 15)]
        rows.append(score_recordings.score(f, " ".join(proto.midi_name(x) for x in exp), partial=tag in proto.SCALE_TRUNCATED))
    n, matched = sum(r["expected"] for r in rows), sum(r["matched"] for r in rows)
    clean = sum(1 for r in rows if r["skipped"] == 0 and r["extra"] == 0)
    check(f"scale pack: >= 98% of expected notes matched ({len(rows)} recordings)", matched / n >= 0.98, f"{matched / n:.1%}")
    check("scale pack: >= 90% of the recordings come out clean (every note, nothing extra)", clean / len(rows) >= 0.90,
          f"{clean} of {len(rows)}")
    check("scale pack: no extra sounds", sum(r["extra"] for r in rows) == 0, f"{sum(r['extra'] for r in rows)}")


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
