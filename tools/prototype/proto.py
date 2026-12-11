"""Reference prototype of the IntonationCore analysis, in Python.

Used to tune the algorithms and thresholds before (and alongside) the Swift
implementation. Keep the logic in step with Sources/IntonationCore.

    python3 -I tools/prototype/proto.py            # run the synthetic checks
    python3 -I tools/prototype/proto.py take.wav 69 # analyse a recording as one note (MIDI 69 = A4)
    python3 -I tools/prototype/proto.py --notes take.wav [--expect "E4 F4 A4 ..."]
                                                    # transcribe a recording into notes; optionally
                                                    # align against an expected sequence
"""

from __future__ import annotations

import math
import sys
from dataclasses import dataclass, field

import numpy as np

SR = 48_000
HOP = 256
FRAME = 2048
F_MIN = 120.0
F_MAX = 1800.0   # up to A6; G6 (1568 Hz) is in real beginner repertoire
YIN_THRESHOLD = 0.15


# --------------------------------------------------------------------------- theory

def midi_to_hz(midi: float, ref_a: float = 440.0) -> float:
    return ref_a * 2.0 ** ((midi - 69) / 12.0)


def cents(f: float, f_ref: float) -> float:
    return 1200.0 * math.log2(f / f_ref)


# --------------------------------------------------------------------------- synthesis

def synth_bowed(cents_track, target_hz, sr=SR, harmonics=12, scratch_ms=0.0,
                noise_db=-50.0, amp=0.3, seed=0):
    """Sawtooth-like tone following a per-sample cents offset from target_hz.

    cents_track: array of cents offsets, one per sample.
    scratch_ms: length of a noisy bow attack at the start (tone fades in under it).
    """
    rng = np.random.default_rng(seed)
    n = len(cents_track)
    f = target_hz * 2.0 ** (np.asarray(cents_track) / 1200.0)
    phase = 2 * np.pi * np.cumsum(f) / sr
    tone = np.zeros(n)
    for k in range(1, harmonics + 1):
        if k * f.max() >= sr / 2:
            break
        tone += np.sin(k * phase) / k
    tone *= amp / np.max(np.abs(tone))
    out = tone
    if scratch_ms > 0:
        m = int(sr * scratch_ms / 1000)
        env = np.ones(n)
        env[:m] = np.linspace(0.0, 1.0, m)
        burst = np.zeros(n)
        burst[:m] = rng.normal(0, amp * 0.8, m) * np.linspace(1.0, 0.0, m)
        out = tone * env + burst
    out = out + rng.normal(0, amp * 10 ** (noise_db / 20), n)
    return out


def synth_pluck(target_hz, dur_s, sr=SR, harmonics=12, amp=0.4, seed=0):
    rng = np.random.default_rng(seed)
    n = int(sr * dur_s)
    t = np.arange(n) / sr
    out = np.zeros(n)
    for k in range(1, harmonics + 1):
        if k * target_hz >= sr / 2:
            break
        out += np.sin(2 * np.pi * k * target_hz * t) / k * np.exp(-t * (3.0 + 2.0 * k))
    out *= amp / np.max(np.abs(out))
    return out + rng.normal(0, amp * 1e-3, n)


def track_const(c, ms, sr=SR):
    return np.full(int(sr * ms / 1000), float(c))


def track_glide(c0, c1, ms, sr=SR):
    return np.linspace(c0, c1, int(sr * ms / 1000))


def silence(ms, sr=SR, seed=1):
    rng = np.random.default_rng(seed)
    return rng.normal(0, 1e-4, int(sr * ms / 1000))


# --------------------------------------------------------------------------- pitch tracking (YIN)

@dataclass
class Frame:
    t: float          # seconds, centre of frame
    f0: float         # Hz, 0 if none
    conf: float       # 0..1 (1 - aperiodicity)
    rms: float


def yin_frame(x: np.ndarray, sr: int = SR, threshold: float = YIN_THRESHOLD):
    """Returns (f0, confidence). x has length FRAME."""
    tau_min = int(sr / F_MAX)
    tau_max = min(int(sr / F_MIN) + 1, len(x) // 2)
    w = len(x) - tau_max
    d = np.zeros(tau_max + 1)
    x0 = x[:w]
    for tau in range(1, tau_max + 1):
        diff = x0 - x[tau:tau + w]
        d[tau] = np.dot(diff, diff)
    cmnd = np.ones(tau_max + 1)
    running = np.cumsum(d[1:])
    cmnd[1:] = d[1:] * np.arange(1, tau_max + 1) / np.maximum(running, 1e-12)

    tau_est = -1
    tau = tau_min
    while tau <= tau_max:
        if cmnd[tau] < threshold:
            while tau + 1 <= tau_max and cmnd[tau + 1] < cmnd[tau]:
                tau += 1
            tau_est = tau
            break
        tau += 1
    if tau_est < 0:
        tau_est = tau_min + int(np.argmin(cmnd[tau_min:tau_max + 1]))
    # parabolic interpolation
    if 1 <= tau_est < tau_max:
        a, b, c = cmnd[tau_est - 1], cmnd[tau_est], cmnd[tau_est + 1]
        denom = a - 2 * b + c
        shift = 0.5 * (a - c) / denom if abs(denom) > 1e-12 else 0.0
    else:
        shift = 0.0
    conf = float(max(0.0, 1.0 - cmnd[tau_est]))
    return sr / (tau_est + shift), conf


def track(signal: np.ndarray, sr: int = SR) -> list[Frame]:
    frames = []
    for start in range(0, len(signal) - FRAME + 1, HOP):
        x = signal[start:start + FRAME]
        rms = float(np.sqrt(np.mean(x * x)))
        if rms < 1e-3:
            frames.append(Frame((start + FRAME / 2) / sr, 0.0, 0.0, rms))
            continue
        f0, conf = yin_frame(x, sr)
        frames.append(Frame((start + FRAME / 2) / sr, f0, conf, rms))
    return frames


# --------------------------------------------------------------------------- note analysis

@dataclass
class Thresholds:
    confidence: float = 0.80        # frames below this are bow scratch / noise
    settle_tol: float = 15.0        # cents: "settled" band half-width
    min_plateau_ms: float = 80.0    # a 'wrong' plateau before a late correction
    clean_ms: float = 80.0
    audible_ms: float = 150.0
    tail_ms: float = 80.0           # drift must last at least this long
    pizz_window_ms: float = 150.0
    pitch_good: float = 10.0
    pitch_bad: float = 25.0
    steady_good: float = 6.0
    steady_bad: float = 12.0
    # Frames this far from the note's pitch are tracker glitches (the YIN estimate jumping to a
    # subharmonic near a bow release, 17 ms or so), not playing, and are ignored for steadiness.
    # Without this, one such frame turned a perfect note into "SD 100+ cents" (10% of scale notes).
    steady_outlier: float = 200.0
    # A late settle only counts as a scoop (a slide into the note) when the note started more than this many cents
    # from the pitch it held; a note that started on pitch and then wandered is a wobbly start, not an approach
    # problem. 0 = every late settle is a scoop.
    scoop_start: float = 0.0

    @classmethod
    def beginner(cls) -> "Thresholds":
        """Slower to call an approach bad (250/500 ms to settle instead of 80/150) and only a note that really
        started off pitch is a scoop. On three beginner violin scales: red notes 23% -> 8%."""
        return cls(clean_ms=250.0, audible_ms=500.0, scoop_start=15.0)


@dataclass
class NoteResult:
    held_cents: float | None
    start_cents: float | None = None
    settle_ms: float = 0.0
    approach: str = "clean"          # clean | scoop | lateCorrection | unsteady | pizz
    wrong_plateau_cents: float | None = None
    drift_cents: float | None = None
    steadiness: float = 0.0          # SD in cents over the settled part
    grades: dict = field(default_factory=dict)


def _median_filter(v: np.ndarray, k: int = 5) -> np.ndarray:
    if len(v) < k:
        return v.copy()
    pad = k // 2
    p = np.pad(v, pad, mode="edge")
    return np.array([np.median(p[i:i + k]) for i in range(len(v))])


def _longest_band_run(c: np.ndarray, band: float) -> tuple[int, int]:
    """Longest [i, j) with max - min <= band."""
    best = (0, 0)
    n = len(c)
    j = 0
    for i in range(n):
        j = max(j, i)
        lo = hi = c[i]
        k = i
        while k < n:
            lo = min(lo, c[k]); hi = max(hi, c[k])
            if hi - lo > band:
                break
            k += 1
        if k - i > best[1] - best[0]:
            best = (i, k)
    return best


def _fit_slope(t: np.ndarray, c: np.ndarray) -> float:
    """Least-squares slope of c over t (cents per second)."""
    tm, cm = t.mean(), c.mean()
    den = float(np.sum((t - tm) ** 2))
    return float(np.sum((t - tm) * (c - cm)) / den) if den > 0 else 0.0


def _steadiness(c: np.ndarray, th: "Thresholds") -> float:
    """SD (cents) of a settled pitch track, ignoring tracker glitches far from the note's pitch.
    Measured over the settled plateau only: a pitch droop at the bow release is reported as drift,
    not counted as wobble (128 of 1020 good scale notes were graded unsteady because of it)."""
    keep = c[np.abs(c - np.median(c)) <= th.steady_outlier]
    return float(np.std(keep if len(keep) >= 3 else c))


def _grade(value: float, good: float, bad: float) -> int:
    v = abs(value)
    return 0 if v <= good else (1 if v <= bad else 2)


def analyze_note(frames: list[Frame], target_hz: float, th: Thresholds = Thresholds(),
                 pizz: bool = False) -> NoteResult:
    conf = [f for f in frames if f.conf >= th.confidence and f.f0 > 0]
    if len(conf) < 3:
        return NoteResult(held_cents=None, approach="none")
    # leading/trailing scratch removal: keep from first to last confident frame
    t = np.array([f.t for f in conf])
    c = _median_filter(np.array([cents(f.f0, target_hz) for f in conf]))
    hop_ms = float(np.min(np.diff(t))) * 1000   # smallest gap; unvoiced frames may sit between

    if pizz:
        sel = c[(t - t[0]) * 1000 <= th.pizz_window_ms]
        held = float(np.median(sel))
        r = NoteResult(held_cents=held, start_cents=float(c[0]), approach="pizz")
        r.grades = {"pitch": _grade(held, th.pitch_good, th.pitch_bad)}
        return r

    i0, i1 = _longest_band_run(c, 2 * th.settle_tol)
    plateau_ms = (i1 - i0) * hop_ms
    total_ms = len(c) * hop_ms
    start_cents = float(np.median(c[:3]))

    if plateau_ms < max(100.0, 0.4 * total_ms):
        held = float(np.median(c))
        r = NoteResult(held_cents=held, start_cents=start_cents, approach="unsteady",
                       steadiness=_steadiness(c, th))
    else:
        held = float(np.median(c[i0:i1]))
        # refine plateau ends to the +-tol band around the held pitch
        while i0 < i1 and abs(c[i0] - held) > th.settle_tol:
            i0 += 1
        while i1 > i0 and abs(c[i1 - 1] - held) > th.settle_tol:
            i1 -= 1
        settle_ms = (t[i0] - t[0]) * 1000
        approach = "clean"
        wrong = None
        if settle_ms > th.clean_ms:
            # narrower band than the held plateau, so a steady glide is not
            # mistaken for a wrong plateau
            a0, a1 = _longest_band_run(c[:i0], th.settle_tol)
            if (a1 - a0) * hop_ms >= th.min_plateau_ms and \
                    abs(_fit_slope(t[a0:a1], c[a0:a1])) * (t[a1 - 1] - t[a0]) <= th.settle_tol / 2:
                wrong_med = float(np.median(c[a0:a1]))
                if abs(wrong_med - held) > 2 * th.settle_tol:
                    approach, wrong = "lateCorrection", wrong_med
            if approach == "clean" and abs(start_cents - held) > th.scoop_start:
                approach = "scoop"
        drift = None
        tail = c[i1:]
        if len(tail) * hop_ms >= th.tail_ms and abs(np.median(tail) - held) > th.settle_tol:
            drift = float(np.median(tail) - held)
        r = NoteResult(held_cents=held, start_cents=start_cents, settle_ms=float(settle_ms),
                       approach=approach, wrong_plateau_cents=wrong, drift_cents=drift,
                       steadiness=_steadiness(c[i0:i1], th))
    r.grades = {
        "pitch": _grade(r.held_cents, th.pitch_good, th.pitch_bad),
        "approach": 0 if r.approach in ("clean", "unsteady") else _grade(r.settle_ms, th.clean_ms, th.audible_ms),
        "steadiness": _grade(r.steadiness, th.steady_good, th.steady_bad),
    }
    if r.drift_cents is not None:
        r.grades["steadiness"] = max(r.grades["steadiness"], 1)
    return r


# --------------------------------------------------------------------------- segmentation

@dataclass
class SegParams:
    confidence: float = 0.80
    gap_ms: float = 20.0           # low-confidence / silent run that separates notes
    change_cents: float = 70.0     # stable pitch this far from the current note starts a new one
    change_ms: float = 40.0
    min_note_ms: float = 60.0
    # Two steady plateaus (plateau_ms long, within plateau_cents) more than step_cents apart, joined by
    # a transition of at most transition_ms, are two notes, even when the pitch moved less than
    # change_cents (a flat F after E is only ~55-75 cents away) or the move was a quick portamento
    # (G4 to F#4 in ~140 ms). A scoop has no steady first plateau, so it stays one note. 0 disables it.
    step_cents: float = 55.0
    plateau_ms: float = 70.0
    plateau_cents: float = 12.0
    transition_ms: float = 230.0


def segment(frames: list[Frame], p: SegParams = SegParams()) -> list[tuple[int, int]]:
    """Split a frame stream into note segments [start, end) of frame indices.

    Boundaries: a run of non-confident frames (bow change, silence, rest), or a
    sustained jump in pitch (slur to a new note), or two steady plateaus step_cents or more apart (see SegParams).
    Small or slow glides inside a note (scoops, late corrections) stay in one segment.
    """
    if not frames:
        return []
    hop_ms = (frames[1].t - frames[0].t) * 1000 if len(frames) > 1 else HOP / SR * 1000
    gap_n = max(1, round(p.gap_ms / hop_ms))
    chg_n = max(1, round(p.change_ms / hop_ms))
    min_n = max(1, round(p.min_note_ms / hop_ms))
    plat_n = max(2, round(p.plateau_ms / hop_ms))
    trans_n = max(1, round(p.transition_ms / hop_ms))
    good = [f.conf >= p.confidence and f.f0 > 0 for f in frames]
    segs = []
    i, n = 0, len(frames)
    while i < n:
        while i < n and not good[i]:
            i += 1
        if i >= n:
            break
        start = i
        bad_run = 0
        ref = None             # reference pitch (midi float) of current note, once established
        hist = []
        last_plat, last_plat_end, in_plat = None, 0, False   # previous steady plateau (median, end index)
        j = i
        while j < n:
            if not good[j]:
                bad_run += 1
                j += 1
                if bad_run >= gap_n:
                    break
                continue
            bad_run = 0
            m = 69 + 12 * math.log2(frames[j].f0 / 440.0)
            hist.append(m)
            if ref is None and len(hist) >= min_n:
                ref = float(np.median(hist[-min_n:]))
            if ref is not None and len(hist) > chg_n:
                recent = hist[-chg_n:]
                if all(abs(x - ref) * 100 > p.change_cents for x in recent) and \
                        (max(recent) - min(recent)) * 100 < p.change_cents:
                    j = j - chg_n + 1
                    break
                if p.step_cents > 0 and len(hist) >= plat_n:
                    win = hist[-plat_n:]
                    if (max(win) - min(win)) * 100 < p.plateau_cents:      # steady for plateau_ms
                        med = float(np.median(win))
                        if not in_plat and last_plat is not None and \
                                len(hist) - last_plat_end <= trans_n + plat_n and \
                                abs(med - last_plat) * 100 > p.step_cents:
                            j = j - plat_n + 1
                            break
                        in_plat, last_plat, last_plat_end = True, med, len(hist)
                    else:
                        in_plat = False
                if len(hist) % min_n == 0:
                    ref = float(np.median(hist[-min_n:]))
            j += 1
        end = j - bad_run if bad_run else j
        if end - start >= min_n:
            segs.append((start, end))
        i = j
    return segs


# --------------------------------------------------------------------------- checks

def _note(sig, target_hz):
    return analyze_note(track(sig), target_hz)


SINGLE_NOTE_PACK_REF_A = 442.0     # the good-sounds recordings state "tuning reference 442"
SINGLE_NOTE_PITCH_TOL = 35.0       # cents, loose: players are not perfect


def single_note_pack_dir() -> str:
    import os
    return os.environ.get("VIOLIN_SINGLE_NOTES_DIR") or os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "samples", "violin-single-notes")


def check_single_note_pack(check) -> None:
    """Data-driven check over Freesound pack 20224 (MTG, good-sounds), CC BY 3.0.

    The pack is too big to commit (about 80 MB), so this only runs when the directory
    exists (default samples/violin-single-notes, or $VIOLIN_SINGLE_NOTES_DIR).
    The target note comes from the file name: <id>__mtg__violin-<note>[sharp]<octave>.wav,
    e.g. violin-fsharp5.wav. The 'overall-quality-of-single-note-violin-*' files are
    skipped: their names drop the 'sharp', so the name does not say which note was played.
    """
    import glob
    import os
    import re
    d = single_note_pack_dir()
    files = sorted(glob.glob(os.path.join(d, "*__mtg__violin-*.wav")))
    pattern = re.compile(r"__mtg__violin-([a-g])(sharp)?(\d)\.wav$")
    files = [f for f in files if pattern.search(f)]
    if not files:
        print(f"SKIP  single-note pack (no files in {d})")
        return
    failures, helds, skipped = [], [], []
    unclean = 0
    for f in files:
        m = pattern.search(f)
        target = parse_note(m.group(1).upper() + ("#" if m.group(2) else "") + m.group(3))
        target_hz = midi_to_hz(target, SINGLE_NOTE_PACK_REF_A)
        name = os.path.basename(f)
        if target_hz > F_MAX:        # above the tracker's range: expected to fail, not tested
            skipped.append(name)
            continue
        data, sr = load_wav(f)
        frames = track(data, sr)
        segs = segment(frames)
        if not segs:
            failures.append(f"{name}: no note found")
            continue
        s, e = max(segs, key=lambda x: x[1] - x[0])     # the main tone; bow noise may add tiny extras
        heard = [69 + 12 * math.log2(fr.f0 / SINGLE_NOTE_PACK_REF_A) for fr in frames[s:e]
                 if fr.conf >= 0.80 and fr.f0 > 0]
        if round(float(np.median(heard))) != target:
            failures.append(f"{name}: heard {midi_name(round(float(np.median(heard))))}, expected {midi_name(target)}")
            continue
        r = analyze_note(frames[s:e], target_hz)
        helds.append(r.held_cents)
        unclean += r.approach != "clean"
        if r.held_cents is None or abs(r.held_cents) > SINGLE_NOTE_PITCH_TOL:
            failures.append(f"{name}: held {r.held_cents} cents from A={SINGLE_NOTE_PACK_REF_A:.0f} {midi_name(target)}")
    check(f"single-note pack: {len(files) - len(skipped)} files, name matches and within "
          f"{SINGLE_NOTE_PITCH_TOL:.0f}c", not failures,
          f"{len(failures)} failures; skipped {len(skipped)} above {F_MAX:.0f} Hz" +
          "".join(f"\n        {x}" for x in failures))
    if helds:
        med = float(np.median(np.abs(helds)))
        check("single-note pack: median |held| < 10c", med < 10, f"median={med:.1f}c")
        # Baseline for the played-badly checks: well-played notes are rarely flagged on approach.
        check("single-note pack: <= 5% flagged as non-clean approach", unclean / len(helds) <= 0.05,
              f"{unclean} of {len(helds)}")


def check_played_badly_pack(check) -> None:
    """Freesound pack 20223 (MTG, good-sounds, CC BY 3.0): notes played with a named defect,
    <id>__mtg__violin-<note>-bad-<defect>.wav. Only defects that are about intonation are
    asserted, as rates over the pack because single real recordings are noisy:

    * bad-pitch: the player either slides into pitch (approach flagged) or plays a wrong
      note (the detector hears another note). Measured 36 of 36; asserted >= 90%.
    * bad-dynamics-tremolo: pitch wobbles with the amplitude, so steadiness should be
      flagged. Measured 66% (the good pack: ~13%); asserted >= 50%.

    attack, dynamics, richness and timbre defects are not intonation problems and are not
    asserted. Runs only if the directory exists (default samples/violin-single-notes-played-badly,
    or $VIOLIN_SINGLE_NOTES_BADLY_DIR).
    """
    import glob
    import os
    import re
    d = os.environ.get("VIOLIN_SINGLE_NOTES_BADLY_DIR") or os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "samples", "violin-single-notes-played-badly")
    pattern = re.compile(r"__mtg__violin-([a-g])(sharp)?(\d)-bad-(pitch|dynamics-tremolo)\.wav$")
    files = [f for f in sorted(glob.glob(os.path.join(d, "*.wav"))) if pattern.search(f)]
    if not files:
        print(f"SKIP  played-badly pack (no files in {d})")
        return
    pitch_total = pitch_flagged = trem_total = trem_flagged = 0
    for f in files:
        m = pattern.search(f)
        target = parse_note(m.group(1).upper() + ("#" if m.group(2) else "") + m.group(3))
        hz = midi_to_hz(target, SINGLE_NOTE_PACK_REF_A)
        if hz > F_MAX:
            continue
        data, sr = load_wav(f)
        frames = track(data, sr)
        segs = segment(frames)
        if not segs:
            continue
        s, e = max(segs, key=lambda x: x[1] - x[0])
        heard = round(float(np.median([69 + 12 * math.log2(fr.f0 / SINGLE_NOTE_PACK_REF_A)
                                       for fr in frames[s:e] if fr.conf >= 0.80 and fr.f0 > 0])))
        r = analyze_note(frames[s:e], hz)
        if m.group(4) == "pitch":
            pitch_total += 1
            pitch_flagged += heard != target or r.approach != "clean" or r.grades["pitch"] == 2
        elif heard == target:
            trem_total += 1
            trem_flagged += r.grades["steadiness"] > 0
    if pitch_total:
        check("played-badly: bad-pitch caught (wrong note or flagged approach) in >= 90%",
              pitch_flagged / pitch_total >= 0.90, f"{pitch_flagged} of {pitch_total}")
    if trem_total:
        check("played-badly: tremolo flagged as unsteady in >= 50%",
              trem_flagged / trem_total >= 0.50, f"{trem_flagged} of {trem_total}")


# "The Streets of Cairo" impression (Freesound 42954, samples/hoochie_violin.wav), notes from a
# songscription.ai transcription (2/4, D minor, 94 bpm). The player does the tune three times:
# 0-16 s as written, 16-31 s an octave up (bars 12-23), 31-46 s as written again, then a
# closing cadence that is not in the score. Each case is one figure with its expected notes
# (repeated pitches merged, because the segmenter merges them too; the 32nd-note ornament in
# "E. F E" is too short to be detected and is not expected). Windows are onset times in seconds.
# known_issue = the detector currently gets this wrong; if it starts passing, the check fails
# so the flag gets removed (see the README for what each issue is). The E-to-F slurs used to be
# known issues: the player's F is 25-40 cents flat, so the step is only ~55-75 cents (see
# SegParams.step_cents).
HOOCHIE_CASES = [
    # name, from s, to s, expected notes, known issue
    ("pass 1: opening D E F E D E (bars 0-2)", 0.0, 3.5, "D4 E4 F4 E4 D4 E4", None),
    ("pass 1: F A E F (bar 3)", 3.5, 4.8, "F4 A4 E4 F4", None),
    ("pass 1: D F G A, A repeated as 16ths (bars 4-5)", 4.8, 7.75, "D4 F4 G4 A4", None),
    ("pass 1: G E F, slurred E to F (bar 6)", 7.75, 8.7, "G4 E4 F4", None),
    ("pass 1: G F D E (bars 7-8)", 8.7, 11.3, "G4 F4 D4 E4", None),
    ("pass 1: F E D E (bars 9-10)", 11.3, 13.9, "F4 E4 D4 E4", None),
    ("pass 1: F A E F (bar 11)", 13.9, 15.2, "F4 A4 E4 F4", None),
    ("pass 2: jump up, D4 D5 E5 F5 E5 (bars 12-13)", 15.2, 17.9, "D4 D5 E5 F5 E5", "octave error after a jump up"),
    ("pass 2: D5 E5 F5 A5 E5 F5 (bars 14-15)", 17.9, 20.4, "D5 E5 F5 A5 E5 F5", None),
    ("pass 2: D5 F5 G5 A5 (bars 16-17)", 20.4, 23.3, "D5 F5 G5 A5", None),
    ("pass 2: G5 E5 F5 G5 (bars 18-19)", 23.3, 25.8, "G5 E5 F5 G5", None),
    ("pass 3: opening D E F E D E", 31.2, 34.5, "D4 E4 F4 E4 D4 E4", None),
    ("pass 3: F A E F D (bars 3-4)", 34.5, 36.4, "F4 A4 E4 F4 D4", None),
    ("pass 3: F G A (bars 4-5)", 36.4, 38.4, "F4 G4 A4", None),
    ("pass 3: G E F, E to F split correctly (bar 6)", 38.6, 39.7, "G4 E4 F4", None),
    ("pass 3: G F D E (bars 8)", 40.9, 42.2, "G4 F4 D4 E4", None),
    ("pass 3: F E D E (bars 9-10)", 42.2, 44.7, "F4 E4 D4 E4", None),
]


def check_hoochie(check) -> None:
    """Per-figure transcription checks on the 'Streets of Cairo' recording (see HOOCHIE_CASES)."""
    import os
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "samples", "hoochie_violin.wav")
    if not os.path.exists(path):
        print("SKIP  hoochie transcription (samples/hoochie_violin.wav not found)")
        return
    data, sr = load_wav(path)
    notes = collapse_repeats([n for n in transcribe(track(data, sr)) if n["dur"] >= 0.12])
    for name, lo, hi, expect, known in HOOCHIE_CASES:
        got = " ".join(midi_name(n["midi"]) for n in notes if lo <= n["t"] < hi)
        want = " ".join(midi_name(parse_note(x)) for x in expect.split())
        if known is None:
            check(f"hoochie {name}", got == want, f"{got}" if got == want else f"got {got}, expected {want}")
        elif got == want:
            check(f"hoochie {name}: known issue ({known}) now fixed, remove the flag", False, got)
        else:
            print(f"XFAIL hoochie {name}: {known}; got {got}, expected {want}")


# Freesound packs 20226 (violin scales) and 20225 (played badly), MTG good-sounds, CC BY 3.0:
# <id>__mtg__violin-<a|d|g>-<major|natural-minor>[-bad-pitch-staccato].wav, one octave up and back
# down (15 notes), starting on A4, D4 or G3.
SCALE_START = {"a": 69, "d": 62, "g": 55}
SCALE_STEPS = {"major": [0, 2, 4, 5, 7, 9, 11, 12], "natural-minor": [0, 2, 3, 5, 7, 8, 10, 12]}
# Eight files are mislabelled in the pack (found by reading the notes the detector heard and
# checking them by ear): id -> the scale actually played.
SCALE_ACTUAL = {"356195": ("d", "major"), "356236": ("d", "major"), "356346": ("a", "major"),
                "356434": ("a", "major"), "356430": ("g", "major"), "356348": ("g", "natural-minor"),
                "356437": ("g", "natural-minor"), "356338": ("d", "natural-minor")}
SCALE_TRUNCATED = {"356388": 11}    # the recording ends after 11 of the 15 notes
SCALE_PASS_RATE = 0.90              # measured 70 of 74


def _scale_dir(env: str, name: str) -> str:
    import os
    return os.environ.get(env) or os.path.join(os.path.dirname(os.path.abspath(__file__)), "samples", name)


def _scale_files(d: str, pattern: str) -> list[str]:
    """Matching files, every third one unless $SCALES_ALL is set (a full run takes minutes)."""
    import glob
    import os
    import re
    files = [f for f in sorted(glob.glob(os.path.join(d, "*.wav"))) if re.search(pattern, f)]
    return files if os.environ.get("SCALES_ALL") else files[::3]


def _scale_notes(frames: list[Frame]) -> list[tuple[int, int, int]]:
    """(start, end, midi) of each played note of at least 120 ms; adjacent same-pitch notes merged
    (a repeated or bow-split note)."""
    out: list[list[int]] = []
    for s, e in segment(frames):
        ms = [69 + 12 * math.log2(f.f0 / 440.0) for f in frames[s:e] if f.conf >= 0.80 and f.f0 > 0]
        if frames[e - 1].t - frames[s].t < 0.12 or not ms:
            continue
        m = round(float(np.median(ms)))
        if out and out[-1][2] == m:
            out[-1][1] = e
        else:
            out.append([s, e, m])
    return [tuple(x) for x in out]


def check_scales_pack(check) -> None:
    """Good scales: the expected 15 notes come out in order, and the notes are rarely graded bad.
    Played badly (bad-pitch): most notes are out of tune. Graded at A=440. Trailing extra notes after
    the last expected one are ignored: the follower is done by then, and they are release noise."""
    import os
    import re
    d = _scale_dir("VIOLIN_SCALES_DIR", "violin-scales")
    files = _scale_files(d, r"__mtg__violin-[adg]-(major|natural-minor)\.wav$")
    if not files:
        print(f"SKIP  scales (no files in {d})")
    else:
        passed, notes_n, bad = 0, 0, {"pitch": 0, "approach": 0, "steadiness": 0}
        failed = []
        for f in files:
            m = re.search(r"/(\d+)__mtg__violin-([adg])-(major|natural-minor)\.wav$", f)
            tag = m.group(1)
            tonic, mode = SCALE_ACTUAL.get(tag, (m.group(2), m.group(3)))
            up = [SCALE_START[tonic] + i for i in SCALE_STEPS[mode]]
            expect = (up + up[-2::-1])[:SCALE_TRUNCATED.get(tag, 15)]
            data, sr = load_wav(f)
            frames = track(data, sr)
            notes = _scale_notes(frames)
            heard = [n[2] for n in notes]
            if heard[:len(expect)] != expect:
                failed.append(f"{tag}: {' '.join(midi_name(x) for x in heard)}")
                continue
            passed += 1
            for (s, e, midi), want in zip(notes, expect):
                r = analyze_note(frames[s:e], midi_to_hz(want))
                notes_n += 1
                for k in bad:
                    bad[k] += r.grades.get(k, 0) == 2
        check(f"scales: expected notes in order in >= {SCALE_PASS_RATE:.0%} of {len(files)} files",
              passed / len(files) >= SCALE_PASS_RATE,
              f"{passed} of {len(files)}" + "".join(f"\n        {x}" for x in failed[:6]))
        if notes_n:
            for k, limit in (("pitch", 0.05), ("approach", 0.03), ("steadiness", 0.02)):
                check(f"scales: notes graded bad on {k} <= {limit:.0%}", bad[k] / notes_n <= limit,
                      f"{bad[k]} of {notes_n} ({bad[k] / notes_n:.1%})")
    d = _scale_dir("VIOLIN_SCALES_BADLY_DIR", "violin-scales-played-badly")
    files = _scale_files(d, r"-bad-pitch-staccato\.wav$")
    if not files:
        print(f"SKIP  scales played badly (no files in {d})")
        return
    flagged = 0
    for f in files:
        data, sr = load_wav(f)
        frames = track(data, sr)
        cents_off = []
        for s, e, _ in _scale_notes(frames):
            ms = [69 + 12 * math.log2(fr.f0 / 440.0) for fr in frames[s:e] if fr.conf >= 0.80 and fr.f0 > 0]
            m = float(np.median(ms))
            cents_off.append(abs(m - round(m)) * 100)
        flagged += bool(cents_off) and np.mean([c > 25 for c in cents_off]) > 0.20
    check("scales played badly: bad-pitch has > 20% of notes over 25c off in >= 90% of files",
          flagged / len(files) >= 0.90, f"{flagged} of {len(files)}")


def run_checks():
    a4 = midi_to_hz(69)
    c3 = midi_to_hz(48)
    ok = True

    def check(name, cond, info=""):
        nonlocal ok
        ok &= bool(cond)
        print(f"{'PASS' if cond else 'FAIL'}  {name}  {info}")

    for off in (0, 7, -12, 30):
        r = _note(synth_bowed(track_const(off, 500), a4), a4)
        check(f"steady {off:+}c held", abs(r.held_cents - off) < 2, f"held={r.held_cents:.2f} {r.approach}")

    # tracker glitches (a few frames at a subharmonic, as seen near bow releases) must not make a steady note unsteady
    glitchy = track(synth_bowed(track_const(0, 600), a4))
    for i in (len(glitchy) - 40, len(glitchy) - 39, len(glitchy) - 20, len(glitchy) - 19, len(glitchy) - 18):
        glitchy[i] = Frame(glitchy[i].t, glitchy[i].f0 / 3.0, glitchy[i].conf, glitchy[i].rms)
    r = analyze_note(glitchy, a4)
    check("steady note with subharmonic glitch frames stays steady", r.steadiness < 3 and r.grades["steadiness"] == 0,
          f"sd={r.steadiness:.1f} {r.grades}")
    # a note that starts on pitch, wanders +-25c for half a second and then settles: a scoop by the standard
    # thresholds, a wobbly start (not an approach problem) for a beginner; a real slide stays a scoop either way
    wobbly_start = np.concatenate([track_const(0, 100),
                                   np.array([25 * math.sin(2 * math.pi * 5 * i / SR) for i in range(int(0.4 * SR))]),
                                   track_const(0, 600)])
    sig = synth_bowed(wobbly_start, a4)
    r = analyze_note(track(sig), a4)
    check("standard: a wobbly start that settles late is a scoop", r.approach == "scoop" and r.grades["approach"] == 2,
          f"{r.approach} settle={r.settle_ms:.0f}ms start={r.start_cents:.0f}c")
    r = analyze_note(track(sig), a4, Thresholds.beginner())
    check("beginner: a wobbly start on pitch is not an approach problem", r.approach == "clean" and r.grades["approach"] == 0,
          f"{r.approach} settle={r.settle_ms:.0f}ms")
    slide = synth_bowed(np.concatenate([track_glide(-45, 0, 400), track_const(0, 600)]), a4)
    r = analyze_note(track(slide), a4, Thresholds.beginner())
    check("beginner: a real 400 ms slide into the note is still a scoop, a bit off",
          r.approach == "scoop" and r.grades["approach"] == 1, f"{r.approach} settle={r.settle_ms:.0f}ms grades={r.grades}")
    slow = synth_bowed(np.concatenate([track_glide(-45, 0, 800), track_const(0, 600)]), a4)
    r = analyze_note(track(slow), a4, Thresholds.beginner())
    check("beginner: an 800 ms slide is a lot off", r.approach == "scoop" and r.grades["approach"] == 2, f"settle={r.settle_ms:.0f}ms")
    check("real wobble is still unsteady", analyze_note(track(synth_bowed(
        np.array([20 * math.sin(2 * math.pi * 6 * i / SR) for i in range(int(0.6 * SR))]), a4)), a4).grades["steadiness"] == 2)

    r = _note(synth_bowed(track_const(5, 500), c3), c3)
    check("viola C3 steady +5c", abs(r.held_cents - 5) < 2, f"held={r.held_cents:.2f}")

    r = _note(synth_bowed(track_const(0, 500), a4, scratch_ms=40), a4)
    check("scratch then steady -> clean", r.approach == "clean" and abs(r.held_cents) < 2,
          f"{r.approach} settle={r.settle_ms:.0f} held={r.held_cents:.2f}")

    r = _note(synth_bowed(np.concatenate([track_glide(-60, 0, 150), track_const(0, 450)]), a4, scratch_ms=20), a4)
    check("glide -60->0 /150ms -> scoop", r.approach == "scoop" and 80 < r.settle_ms < 160,
          f"{r.approach} settle={r.settle_ms:.0f} start={r.start_cents:.0f} held={r.held_cents:.2f}")

    r = _note(synth_bowed(np.concatenate([track_glide(-60, 0, 40), track_const(0, 450)]), a4), a4)
    check("fast fix 40ms -> clean", r.approach == "clean", f"{r.approach} settle={r.settle_ms:.0f}")

    r = _note(synth_bowed(np.concatenate([track_const(-40, 200), track_glide(-40, 0, 20), track_const(0, 400)]), a4), a4)
    check("plateau -40 then 0 -> lateCorrection", r.approach == "lateCorrection",
          f"{r.approach} wrong={r.wrong_plateau_cents} settle={r.settle_ms:.0f}")

    r = _note(synth_bowed(np.concatenate([track_const(0, 350), track_glide(0, -35, 100), track_const(-35, 200)]), a4), a4)
    check("drift 0 -> -35", r.drift_cents is not None and r.drift_cents < -20,
          f"{r.approach} drift={r.drift_cents} held={r.held_cents:.1f}")

    tt = np.arange(int(SR * 0.6)) / SR
    r = _note(synth_bowed(20 * np.sin(2 * np.pi * 6 * tt), a4), a4)
    check("6Hz +-20c wobble -> unsteady", r.grades["steadiness"] == 2,
          f"{r.approach} sd={r.steadiness:.1f} held={r.held_cents:.1f}")

    fr = track(synth_bowed(track_const(0, 400), midi_to_hz(55), harmonics=30))
    f0s = np.array([f.f0 for f in fr if f.conf > 0.8])
    check("rich G3 no octave errors", np.all(np.abs(1200 * np.log2(f0s / midi_to_hz(55))) < 50),
          f"min={f0s.min():.1f} max={f0s.max():.1f}")

    r = analyze_note(track(synth_pluck(midi_to_hz(62), 0.5)), midi_to_hz(62), pizz=True)
    check("pizz D4 pitch found", r.held_cents is not None and abs(r.held_cents) < 3, f"held={r.held_cents}")

    r = _note(synth_bowed(np.concatenate([track_glide(50, 0, 200), track_const(0, 400)]), a4, scratch_ms=20), a4)
    check("scoop from above -> scoop", r.approach == "scoop" and r.start_cents > 15,
          f"{r.approach} start={r.start_cents:.0f} settle={r.settle_ms:.0f}")

    r = _note(synth_bowed(np.concatenate([track_glide(-60, 0, 300), track_const(0, 400)]), a4), a4)
    check("slow glide 300ms -> scoop (not lateCorrection)", r.approach == "scoop",
          f"{r.approach} settle={r.settle_ms:.0f}")

    r = _note(synth_bowed(track_const(-8, 500), a4, noise_db=-25, scratch_ms=30), a4)
    check("noisy (-25 dB) steady -8c", abs(r.held_cents + 8) < 3 and r.approach == "clean",
          f"held={r.held_cents:.1f} {r.approach} sd={r.steadiness:.1f}")

    r = _note(synth_bowed(track_const(10, 500), c3, scratch_ms=40), c3)
    check("viola C3 with scratch", abs(r.held_cents - 10) < 2 and r.approach == "clean",
          f"held={r.held_cents:.1f} {r.approach} settle={r.settle_ms:.0f}")

    # segmentation
    d5, e5 = midi_to_hz(74), midi_to_hz(76)
    sig = np.concatenate([
        synth_bowed(track_const(0, 300), a4, scratch_ms=20),
        silence(40),
        synth_bowed(track_const(0, 300), a4, scratch_ms=20, seed=2),   # repeated note after bow change
        synth_bowed(track_const(0, 300), d5, seed=3),                  # slur-ish: abrupt change, no gap
    ])
    segs = segment(track(sig))
    check("segment: 3 notes (gap, repeat, change)", len(segs) == 3, f"{len(segs)} {segs}")

    sig = synth_bowed(np.concatenate([track_glide(-60, 0, 150), track_const(0, 400)]), a4)
    segs = segment(track(sig))
    check("segment: scoop stays one note", len(segs) == 1, f"{segs}")

    sig = np.concatenate([synth_bowed(track_const(0, 300), d5), synth_bowed(track_const(0, 300), e5, seed=4)])
    segs = segment(track(sig))
    check("segment: whole-tone slur splits", len(segs) == 2, f"{segs}")

    cs5 = midi_to_hz(73)
    sig = np.concatenate([synth_bowed(track_const(0, 300), cs5), synth_bowed(track_const(0, 300), d5, seed=5)])
    segs = segment(track(sig))
    check("segment: semitone slur splits", len(segs) == 2, f"{segs}")

    sig = synth_bowed(np.concatenate([track_const(-40, 200), track_glide(-40, 0, 20), track_const(0, 400)]), a4)
    segs = segment(track(sig))
    check("segment: late correction (40c) stays one note", len(segs) == 1, f"{segs}")

    # a step to a flat note (E to a flat F: ~58 cents) splits when it happens between two steady plateaus,
    # quickly (30 ms) or as a portamento (G4 to F#4: 82 cents in 140 ms); a smaller step or a slow scoop does not
    for step, ms, want, label in [(58, 30, 2, "quick 58c step splits"), (-82, 140, 2, "140 ms 82c portamento between plateaus splits"),
                                  (45, 30, 1, "quick 45c step stays one"),
                                  (58, 300, 1, "slow 58c glide stays one"), (-58, 250, 1, "slow 58c scoop stays one")]:
        sig = synth_bowed(np.concatenate([track_const(0, 300), track_glide(0, step, ms), track_const(step, 300)]), a4)
        segs = segment(track(sig))
        check(f"segment: {label}", len(segs) == want, f"{segs}")

    # Real recording: one sustained D5 (Freesound 356181, see samples/ATTRIBUTION.md).
    # It is tuned ~10c sharp of A=440, so the grade is asserted at A=442 and only a
    # loose range at A=440, to stay independent of where the good/bad threshold sits.
    import os
    sample = os.path.join(os.path.dirname(os.path.abspath(__file__)), "samples", "violin-d5.wav")
    if os.path.exists(sample):
        data, sr = load_wav(sample)
        frames = track(data, sr)
        notes = transcribe(frames)
        check("real D5: one note, named D5", len(notes) == 1 and notes[0]["midi"] == 74,
              f"{[midi_name(n['midi']) for n in notes]}")
        r440 = analyze_note(frames, midi_to_hz(74))
        check("real D5: within 15c of A=440", abs(r440.held_cents) < 15, f"held={r440.held_cents:.1f}")
        r = analyze_note(frames, midi_to_hz(74, 442.0))
        check("real D5 at A=442: graded good on pitch, approach and steadiness",
              r.approach == "clean" and all(g == 0 for g in r.grades.values()),
              f"held={r.held_cents:.1f} {r.approach} sd={r.steadiness:.1f} {r.grades}")
        check("real D5: steady (SD < 6c)", r.steadiness < 6, f"sd={r.steadiness:.1f}")

    # Real recording: G4 that starts ~60c flat and slides into pitch (Freesound 356183).
    # The settled pitch is fine; the approach is what should be flagged. A short blip
    # after the note (bow release) may come out as a second tiny segment, so only the
    # first, longest note is asserted.
    sample = os.path.join(os.path.dirname(os.path.abspath(__file__)), "samples", "violin-g4-bad-pitch.wav")
    if os.path.exists(sample):
        data, sr = load_wav(sample)
        frames = track(data, sr)
        notes = transcribe(frames)
        check("real G4 bad pitch: first note is G4, > 2 s",
              len(notes) >= 1 and notes[0]["midi"] == 67 and notes[0]["dur"] > 2.0,
              f"{[(midi_name(n['midi']), round(n['dur'], 2)) for n in notes]}")
        r = analyze_note(frames, midi_to_hz(67, 442.0))
        check("real G4 bad pitch: starts far flat", r.start_cents is not None and r.start_cents < -40,
              f"start={r.start_cents:.1f}")
        check("real G4 bad pitch: flagged as scoop, approach graded bad",
              r.approach == "scoop" and r.grades["approach"] == 2,
              f"{r.approach} settle={r.settle_ms:.0f}ms {r.grades}")
        check("real G4 bad pitch: settled pitch is good", r.grades["pitch"] == 0, f"held={r.held_cents:.1f}")

    check_single_note_pack(check)
    check_played_badly_pack(check)
    check_hoochie(check)
    check_scales_pack(check)
    return ok


# --------------------------------------------------------------------------- transcription

NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]


def load_wav(path: str) -> tuple[np.ndarray, int]:
    import wave
    with wave.open(path) as w:
        sr = w.getframerate()
        width, channels = w.getsampwidth(), w.getnchannels()
        raw = w.readframes(w.getnframes())
    if width == 1:
        data = (np.frombuffer(raw, dtype=np.uint8).astype(float) - 128) / 128
    elif width == 3:   # 24-bit little-endian: sign-extend via the top byte
        b = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 3).astype(np.int32)
        data = ((b[:, 0] | (b[:, 1] << 8) | (b[:, 2] << 16)) << 8 >> 8).astype(float) / 8388608
    elif width in (2, 4):
        data = np.frombuffer(raw, dtype=f"<i{width}").astype(float) / 2 ** (8 * width - 1)
    else:
        raise ValueError(f"unsupported sample width: {width} bytes")
    if channels > 1:
        data = data.reshape(-1, channels).mean(axis=1)
    return data, sr


def load_frames(path: str) -> list[Frame]:
    """Pitch frames of a recording, cached in dist/.frames (gitignored): tracking a minute of audio in
    Python takes a while, and the tools (--notes, follow.py, plot_track.py) all start from the same frames."""
    import os
    import pickle
    folder = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dist", ".frames")
    cache = os.path.join(folder, f"{os.path.basename(path)}.{os.path.getsize(path)}.pkl")
    if os.path.exists(cache) and os.path.getmtime(cache) > os.path.getmtime(path):
        return [Frame(*t) for t in pickle.load(open(cache, "rb"))]
    data, sr = load_wav(path)
    frames = track(data, sr)
    os.makedirs(folder, exist_ok=True)
    pickle.dump([(f.t, f.f0, f.conf, f.rms) for f in frames], open(cache, "wb"))
    return frames


def midi_name(m: int) -> str:
    return f"{NOTE_NAMES[m % 12]}{m // 12 - 1}"


def parse_note(name: str) -> int:
    """'E4' -> 64, 'Bb4' -> 70, 'F#5' -> 78."""
    letter, rest = name[0].upper(), name[1:]
    semis = {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11}[letter]
    while rest and rest[0] in "#b":
        semis += 1 if rest[0] == "#" else -1
        rest = rest[1:]
    return semis + 12 * (int(rest) + 1)


def transcribe(frames: list[Frame], p: SegParams = SegParams(), confidence: float = 0.80) -> list[dict]:
    """Segment and report each note: onset, duration, median MIDI (float), rounded MIDI, cents."""
    out = []
    for s, e in segment(frames, p):
        ms = [69 + 12 * math.log2(f.f0 / 440.0) for f in frames[s:e] if f.conf >= confidence and f.f0 > 0]
        if not ms:
            continue
        m = float(np.median(ms))
        r = round(m)
        out.append({"t": frames[s].t, "dur": frames[e - 1].t - frames[s].t, "midi": r, "cents": (m - r) * 100})
    return out


def collapse_repeats(notes: list[dict]) -> list[dict]:
    """Merge consecutive notes of the same pitch: repeated tones without a gap in the
    bow come out of the segmenter as one note, and a score has them as several."""
    out: list[dict] = []
    for n in notes:
        if out and out[-1]["midi"] == n["midi"]:
            out[-1] = {**out[-1], "dur": n["t"] + n["dur"] - out[-1]["t"]}
        else:
            out.append(n)
    return out


def align(detected: list[int], expected: list[int]) -> list[tuple[int | None, int | None]]:
    """Edit-distance alignment; pairs (detected, expected) with None for insert/delete."""
    n, m = len(detected), len(expected)
    cost = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(1, n + 1):
        cost[i][0] = i
    for j in range(1, m + 1):
        cost[0][j] = j
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            cost[i][j] = min(cost[i - 1][j] + 1, cost[i][j - 1] + 1,
                             cost[i - 1][j - 1] + (detected[i - 1] != expected[j - 1]))
    pairs, i, j = [], n, m
    while i > 0 or j > 0:
        if i > 0 and j > 0 and cost[i][j] == cost[i - 1][j - 1] + (detected[i - 1] != expected[j - 1]):
            pairs.append((i - 1, j - 1)); i -= 1; j -= 1
        elif i > 0 and cost[i][j] == cost[i - 1][j] + 1:
            pairs.append((i - 1, None)); i -= 1
        else:
            pairs.append((None, j - 1)); j -= 1
    return pairs[::-1]


def report_notes(path: str, expect: str | None) -> None:
    notes = transcribe(load_frames(path))
    unit = float(np.median([n["dur"] for n in notes])) if notes else 0.0
    print(f"{len(notes)} notes, median length {unit:.2f}s")
    for n in notes:
        print(f"{n['t']:7.2f}s  {n['dur']:5.2f}s  {midi_name(n['midi']):<4} {n['cents']:+4.0f}c")
    if not expect:
        return
    exp = [parse_note(x) for x in expect.split()]
    exp = [m for i, m in enumerate(exp) if i == 0 or m != exp[i - 1]]
    notes = collapse_repeats(notes)
    det = [n["midi"] for n in notes]
    print(f"\nafter merging repeated pitches: {len(notes)} detected, {len(exp)} expected")
    # Compare the expected sequence against the best-matching window of the transcription
    # (the recording usually holds more than one phrase), at the best transposition.
    best = None
    for shift in range(-24, 25):
        target = [x + shift for x in exp]
        for start in range(0, max(1, len(det) - len(exp) + 1)):
            window = det[start:start + len(exp) + 2]
            d = sum(1 for a, b in align(window, target) if a is None or b is None or window[a] != target[b])
            if best is None or d < best[0]:
                best = (d, shift, start)
    d, shift, start = best
    window = det[start:start + len(exp) + 2]
    target = [x + shift for x in exp]
    print(f"\nbest match: transposed {shift:+d} semitones, starting at note #{start} ({notes[start]['t']:.2f}s), "
          f"{d} differences over {len(exp)} expected notes")
    for a, b in align(window, target):
        da = midi_name(window[a]) if a is not None else "-"
        eb = midi_name(target[b]) if b is not None else "-"
        print(f"  detected {da:<4} expected {eb:<4} {'' if da == eb else '<-- differs'}")


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "--notes":
        expect = sys.argv[sys.argv.index("--expect") + 1] if "--expect" in sys.argv else None
        report_notes(sys.argv[2], expect)
    elif len(sys.argv) == 3:
        data, sr = load_wav(sys.argv[1])
        frames = track(data, sr)
        print(analyze_note(frames, midi_to_hz(float(sys.argv[2]))))
    else:
        sys.exit(0 if run_checks() else 1)
