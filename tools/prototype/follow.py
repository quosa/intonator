"""Prototype of the plow-through follower as "find the voices, then align them to the score".

A beginner's recording is messy: notes of any length, out of tune, repeated pitches in one bow, octave
flips from the tracker, a stray ghost or scratch now and then. Matching each sound greedily to the next
expected note lets one stray sound derail the rest, so instead:

  1. find_voices: separate sounds, from the energy (a re-bow of the same pitch shows as a level dip)
     and from steady pitch changes; octave flips of one note are merged; a sound whose pitch is unclear
     is still a voice.
  2. align: sequence alignment of the voices against the expected notes (pitch compared modulo an
     octave, since the tracker often hears the octave), with skip / extra costs. Timing is not used.

    python3 tools/prototype/follow.py take.wav "C3 D3 E3 ..." [--partial]     # --partial: the take stops before the end
    python3 tools/prototype/follow.py take.wav --scale C3 [minor]            # a one-octave scale up and down

Keep recordings of the children out of the repo.
"""

from __future__ import annotations

import math
import sys
from dataclasses import dataclass, field

import os
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import proto  # noqa: E402


@dataclass
class VoiceParams:
    min_ms: float = 120.0            # shorter sounds are noise (scratch, ghost)
    active_floor: float = 0.05       # a frame is "sound" when rms > this fraction of the recording's loud level
    gap_ms: float = 40.0             # a quieter stretch shorter than this does not end a sound
    valley_ratio: float = 0.5        # a level dip below this fraction of the louder neighbour splits a repeated note
    valley_window_ms: float = 150.0
    split_cents: float = 70.0        # a steady pitch change at least this big splits (unless it is an octave flip)
    weak_conf: float = 0.5           # pitch confidence enough to guess a pitch when little is confident
    min_level: float = 0.002         # an absolute rms below which nothing is sound (full scale = 1)
    min_confident_share: float = 0.35  # below this share of confident frames the weaker estimates are used


@dataclass
class Voice:
    t0: float
    t1: float
    midi: float | None               # the dominant pitch (median, folded into one octave); None = unclear
    cands: list = field(default_factory=list)   # [(midi, share)] every pitch with a real share, dominant first
    weak: bool = False               # the pitch is a guess from low-confidence frames
    octave_flips: float = 0.0        # fraction of frames the tracker put in another octave
    level: float = 0.0
    sd_cents: float = 0.0
    frames: list = field(default_factory=list, repr=False)

    @property
    def dur(self) -> float:
        return self.t1 - self.t0


def _equivalent(a: float, b: float, tol_cents: float = 80.0) -> bool:
    """Same note an octave (or a twelfth / two octaves) apart: the tracker's usual confusion."""
    d = abs(a - b)
    # An octave, a twelfth or two octaves. NOT "the same pitch": that would swallow a step of 70-80 cents
    # (a D5 +9c to C#5 +30c is a different note, 79 cents apart).
    return any(abs(d - g) * 100 <= tol_cents for g in (12.0, 19.02, 24.0))


def find_voices(frames: list[proto.Frame], p: VoiceParams = VoiceParams()) -> list[Voice]:
    n = len(frames)
    if n < 10:
        return []
    hop = frames[1].t - frames[0].t
    rms = np.array([f.rms for f in frames])
    loud = float(np.percentile(rms, 95))
    # The noise floor is a low percentile, but a take that starts playing at once has little silence, so it is
    # capped relative to the loud level, and nothing below an absolute minimum counts as sound.
    floor = min(float(np.percentile(rms, 10)), 0.02 * loud)
    thr = max(floor * 4, p.active_floor * loud, p.min_level)
    k = max(1, round(p.gap_ms / 1000 / hop))
    active = rms > thr
    # close short quiet gaps
    i = 0
    while i < n:
        if not active[i]:
            j = i
            while j < n and not active[j]:
                j += 1
            if 0 < i and j < n and j - i <= k:
                active[i:j] = True
            i = j
        else:
            i += 1
    smooth = np.convolve(rms, np.ones(7) / 7, mode="same")
    segs = proto.segment(frames)                       # steady-pitch stretches (confident frames only)
    seg_mid = [(s, e, float(np.median([69 + 12 * math.log2(frames[x].f0 / 440) for x in range(s, e)
                                       if frames[x].conf >= 0.8 and frames[x].f0 > 0] or [0]))) for s, e in segs]
    voices: list[Voice] = []
    i = 0
    vw = round(p.valley_window_ms / 1000 / hop)
    while i < n:
        if not active[i]:
            i += 1
            continue
        j = i
        while j < n and active[j]:
            j += 1
        run = (i, j)
        i = j
        if (run[1] - run[0]) * hop * 1000 < p.min_ms:
            continue
        cuts = []
        # 1. level dips = a new bow stroke (a repeated pitch has no pitch change to show it)
        for x in range(run[0] + vw // 3, run[1] - vw // 3):
            lo, hi = max(run[0], x - vw), min(run[1], x + vw)
            if smooth[x] > smooth[max(run[0], x - 10):min(run[1], x + 11)].min() + 1e-12:
                continue
            left, right = smooth[lo:x].max(), smooth[x:hi].max()
            if smooth[x] <= p.valley_ratio * min(left, right) and (not cuts or x - cuts[-1] > vw // 2):
                cuts.append(x)
        # 2. a steady pitch change that is not an octave flip: cut where the level is lowest between the two
        inside = [(s, e, m) for s, e, m in seg_mid if s < run[1] and e > run[0] and (e - s) * hop * 1000 >= 60 and m != 0]
        for (s1, e1, m1), (s2, e2, m2) in zip(inside, inside[1:]):
            if abs(m1 - m2) * 100 >= p.split_cents and not _equivalent(m1, m2):
                cuts.append(e1 + int(np.argmin(smooth[e1:max(e1 + 1, s2)])) if s2 > e1 else s2)
        cuts = sorted(set(cuts))
        edges = [run[0]] + cuts + [run[1]]
        for a, b in zip(edges, edges[1:]):
            if (b - a) * hop * 1000 < p.min_ms:
                continue
            voices.append(_voice(frames, a, b, rms, p))
    return voices


def _pitch_clusters(values: list[float], radius: float = 0.7, min_share: float = 0.2) -> list[tuple[float, float]]:
    """Pitches present in a voice: repeatedly take the densest stretch (+-radius semitones), as long as it holds
    at least min_share of the frames. A rough note or a drone can hold two (the note and a ringing string)."""
    left = sorted(values)
    out: list[tuple[float, float]] = []
    total = len(values)
    while left:
        best = max(left, key=lambda c: sum(1 for v in left if abs(v - c) <= radius))
        members = [v for v in left if abs(v - best) <= radius]
        share = len(members) / total
        if out and share < min_share:
            break
        out.append((float(np.median(members)), share))
        left = [v for v in left if abs(v - best) > radius]
    return out


def _voice(frames, a: int, b: int, rms, p: VoiceParams) -> Voice:
    fr = frames[a:b]
    good = [(69 + 12 * math.log2(f.f0 / 440)) for f in fr if f.conf >= 0.8 and f.f0 > 0]
    weak = False
    if len(good) < p.min_confident_share * len(fr):
        # Only a sliver of the sound has a confident pitch (often a misreading, such as a subharmonic
        # of a rough G string), so the many weaker estimates are the better evidence.
        more = [(69 + 12 * math.log2(f.f0 / 440)) for f in fr if f.conf >= p.weak_conf and f.f0 > 0]
        if len(more) > len(good):
            good, weak = more, True
    flips, midi, sd, cands = 0.0, None, 0.0, []
    if good:
        med = float(np.median(good))
        folded = [m - 12 * round((m - med) / 12) if abs(m - med) > 6 else m for m in good]
        octaves = [round((m - med) / 12) for m in good if abs(m - med) > 6]
        flips = len(octaves) / len(good)
        cands = _pitch_clusters(folded)
        midi = cands[0][0]
        sd = float(np.std([m for m in folded if abs(m - midi) < 0.7]) * 100) if folded else 0.0
    return Voice(frames[a].t, frames[b - 1].t, midi, cands, weak, flips, float(np.max(rms[a:b])), sd, fr)


# --------------------------------------------------------------------------- alignment

@dataclass
class AlignParams:
    skip_cost: float = 2.4           # an expected note nobody played
    extra_cost: float = 1.8          # a sound that is no expected note
    extra_repeat_cost: float = 0.5   # ... but cheap when it only repeats the neighbouring voice's pitch (a bow change)
    extra_short_cost: float = 0.8    # ... or is very short
    unclear_cost: float = 1.3        # a voice of unclear pitch matched to a note
    octave_cost: float = 0.3         # matched an octave away
    far_cost: float = 1.0            # more than a semitone off the target (folded)
    short_match_cost: float = 0.6    # extra cost of matching a very short voice
    secondary_cost: float = 0.5      # matched the voice's second pitch (a rough note with a ringing string)


def fold_cents(played: float, target: int) -> tuple[float, int]:
    """Cents of `played` from `target`, folded into +-600, and the octave offset removed."""
    d = played - target
    octv = round(d / 12)
    return (d - 12 * octv) * 100, octv


def match_cost(v: Voice, target: int, a: AlignParams) -> float:
    if v.midi is None:
        return a.unclear_cost
    best = 1e9
    for k, (m, share) in enumerate(v.cands or [(v.midi, 1.0)]):
        cents, octv = fold_cents(m, target)
        c = min(abs(cents), 300) / 100
        if abs(cents) > 100:
            c += a.far_cost
        if octv != 0:
            c += a.octave_cost
        if k > 0:                    # a secondary pitch is a worse explanation than the dominant one
            c += a.secondary_cost
        best = min(best, c)
    if v.weak:
        best += 0.3
    if v.dur < 0.45:                 # short sounds make poor notes: prefer the long voice of two close ones
        best += (0.45 - v.dur) / 0.45 * a.short_match_cost
    return best


def best_pitch(v: Voice, target: int) -> tuple[float, bool]:
    """The pitch of the voice that fits `target` best, and whether it is a secondary one."""
    options = v.cands or [(v.midi, 1.0)]
    k = min(range(len(options)), key=lambda i: abs(fold_cents(options[i][0], target)[0]) + (40 if i else 0))
    return options[k][0], k > 0


def align(voices: list[Voice], expected: list[int], a: AlignParams = AlignParams(), free_end: bool = False):
    """Returns [(voice index | None, expected index | None)] in order. free_end: the player may not have
    reached the end yet (live use), so trailing expected notes are free."""
    nv, ne = len(voices), len(expected)
    INF = 1e9

    def extra(vi: int) -> float:
        v = voices[vi]
        if v.dur < 0.25:
            return a.extra_short_cost
        for nb in (vi - 1, vi + 1):
            # the shorter of two voices of the same pitch is the extra one (a bow change or a slide's sliver)
            if (0 <= nb < nv and voices[nb].midi is not None and v.midi is not None
                    and abs(voices[nb].midi - v.midi) * 100 < 60 and v.dur <= voices[nb].dur):
                return a.extra_repeat_cost
        return a.extra_cost

    cost = np.full((nv + 1, ne + 1), INF)
    back = {}
    cost[0, 0] = 0
    for i in range(nv + 1):
        for j in range(ne + 1):
            c0 = cost[i, j]
            if c0 >= INF:
                continue
            if i < nv and j < ne:
                c = c0 + match_cost(voices[i], expected[j], a)
                if c < cost[i + 1, j + 1]:
                    cost[i + 1, j + 1], back[(i + 1, j + 1)] = c, (i, j, "match")
            if i < nv:
                c = c0 + extra(i)
                if c < cost[i + 1, j]:
                    cost[i + 1, j], back[(i + 1, j)] = c, (i, j, "extra")
            if j < ne:
                c = c0 + a.skip_cost
                if c < cost[i, j + 1]:
                    cost[i, j + 1], back[(i, j + 1)] = c, (i, j, "skip")
    # end state: all voices consumed; trailing expected notes are free when still playing
    if free_end:
        j_end = int(np.argmin([cost[nv, j] for j in range(ne + 1)]))
    else:
        j_end = ne
    path, state = [], (nv, j_end)
    while state in back:
        i, j, kind = back[state]
        if kind == "match":
            path.append((i, j))
        elif kind == "extra":
            path.append((i, None))
        else:
            path.append((None, j))
        state = (i, j)
    return path[::-1]


# --------------------------------------------------------------------------- report

def report(wav: str, expected_names: str, partial: bool = False) -> None:
    frames = proto.load_frames(wav)
    voices = find_voices(frames)
    exp = [proto.parse_note(x) for x in expected_names.split()]
    path = align(voices, exp, free_end=partial)
    print(f"{len(voices)} voices for {len(exp)} expected notes")
    rows = {j: i for i, j in path if j is not None and i is not None}
    skipped = [j for i, j in path if i is None]
    extras = [i for i, j in path if j is None]
    for j, m in enumerate(exp):
        if j in rows:
            v = voices[rows[j]]
            if v.midi is None:
                print(f"  {j:2d} {proto.midi_name(m):4} {v.t0:5.2f}s {v.dur:4.2f}s  unclear pitch")
            else:
                pitch, second = best_pitch(v, m)
                c, o = fold_cents(pitch, m)
                flags = ("weak " if v.weak else "") + ("2nd pitch " if second else "") + (f"octave {o:+d} " if o else "") \
                    + (f"flips {v.octave_flips:.0%}" if v.octave_flips > 0.1 else "")
                print(f"  {j:2d} {proto.midi_name(m):4} {v.t0:5.2f}s {v.dur:4.2f}s  {c:+4.0f}c  {flags}")
        else:
            print(f"  {j:2d} {proto.midi_name(m):4} -- skipped")
    for i in extras:
        v = voices[i]
        names = "/".join(proto.midi_name(round(m)) for m, _ in v.cands) or "?"
        print(f"  extra voice {v.t0:5.2f}s {v.dur:4.2f}s {names}")
    print(f"matched {len(rows)}, skipped {len(skipped)}, extra voices {len(extras)}")


def scale_names(tonic: str, mode: str = "major") -> str:
    """One octave up and back down, e.g. scale_names("C3") -> "C3 D3 E3 F3 G3 A3 B3 C4 B3 ... C3"."""
    steps = {"major": [0, 2, 4, 5, 7, 9, 11, 12], "minor": [0, 2, 3, 5, 7, 8, 10, 12]}[mode]
    start = proto.parse_note(tonic)
    up = [start + i for i in steps]
    return " ".join(proto.midi_name(m) for m in up + up[-2::-1])


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if "--scale" in sys.argv:                          # follow.py take.wav --scale C3 [minor]
        wav = args[0]
        expected = scale_names(args[1], args[2] if len(args) > 2 else "major")
    else:
        wav, expected = args[0], args[1]
    report(wav, expected, partial="--partial" in sys.argv)
