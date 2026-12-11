"""Plot what the detector sees in a recording: the pitch track, the notes it found, and optionally
the notes that were expected and a spectrogram. Needs matplotlib (not needed by proto.py itself).

    python3 tools/prototype/plot_track.py take.wav out.png
    python3 tools/prototype/plot_track.py take.wav out.png --expect "C3 D3 E3 F3 G3 A3 B3 C4" --zoom 5 8.5
    python3 tools/prototype/plot_track.py take.wav out.png --spectrogram          # for double stops

Red dots are confident pitch frames, grey ones are not. Black bars are the notes the segmenter found
(its median pitch). Blue boxes are the expected notes, placed where the matching detected note is;
a dashed red box is an expected note with no detected match (placed between its neighbours).
Pitch is in semitones from A=--ref (default 440). Keep recordings of the children out of the repo.
"""

from __future__ import annotations

import argparse
import math
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import proto  # noqa: E402


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("wav")
    ap.add_argument("out")
    ap.add_argument("--expect", help='expected notes, e.g. "C3 D3 E3"')
    ap.add_argument("--scale", nargs="+", metavar=("TONIC", "MODE"), help="expect a one-octave scale up and down, e.g. --scale C3 [minor]")
    ap.add_argument("--zoom", nargs=2, type=float, metavar=("FROM", "TO"), help="add a zoomed panel (seconds)")
    ap.add_argument("--spectrogram", action="store_true", help="add a spectrogram panel (to see two strings sounding)")
    ap.add_argument("--ref", type=float, default=440.0, help="reference A in Hz")
    ap.add_argument("--voices", action="store_true",
                    help="shade the sounds follow.py found, in the colour the app would give the note (green / amber / red, grey = "
                         "extra or skipped), with its marks: ! wrong, up / down arrows too high / low, a hook for a slide in; needs --expect")
    ap.add_argument("--standard", action="store_true", help="grade with the standard thresholds instead of the beginner preset")
    args = ap.parse_args()
    if args.scale:
        import follow
        args.expect = follow.scale_names(args.scale[0], args.scale[1] if len(args.scale) > 1 else "major")

    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.patches import Rectangle

    data, sr = proto.load_wav(args.wav)
    frames = proto.load_frames(args.wav)
    det = proto.collapse_repeats([n for n in proto.transcribe(frames) if n["dur"] >= 0.12])
    tmax = len(data) / sr

    def semis(f0: float) -> float:
        return 69 + 12 * math.log2(f0 / args.ref)

    # expected notes -> boxes, placed where the matching detected note is
    boxes: list[tuple[int, float, float, bool, str]] = []        # midi, from, to, matched, note
    if args.expect:
        exp = [proto.parse_note(x) for x in args.expect.split()]
        pairs = proto.align([n["midi"] for n in det], exp)
        placed: dict[int, tuple[float, float]] = {}
        for a, b in pairs:
            if a is not None and b is not None and det[a]["midi"] == exp[b]:
                placed[b] = (det[a]["t"], det[a]["t"] + det[a]["dur"])
        typical = float(np.median([e - s for s, e in placed.values()])) if placed else 0.5
        for b, m in enumerate(exp):
            if b in placed:
                boxes.append((m, *placed[b], True, ""))
                continue
            prev_end = max((placed[k][1] for k in placed if k < b), default=0.0)
            next_start = min((placed[k][0] for k in placed if k > b), default=tmax)
            # a detected note in the gap that is the expected pitch an octave (or two) off is that note, misread
            octave = [n for n in det if prev_end - 0.05 <= n["t"] < next_start and n["midi"] != m
                      and (n["midi"] - m) % 12 == 0]
            if octave:
                n = max(octave, key=lambda n: n["dur"])
                heard = proto.midi_name(n["midi"])
                boxes.append((m, n["t"], n["t"] + n["dur"], False, f"heard {heard}: an octave {'up' if n['midi'] > m else 'down'}"))
                continue
            end = next_start - 0.02
            boxes.append((m, max(prev_end + 0.02, end - typical), end, False, "not found"))

    voice_bands: list[tuple[float, float, str, str]] = []          # from, to, label, colour
    if args.voices and args.expect:
        import follow
        voices = follow.find_voices(frames)
        expected_midi = [proto.parse_note(x) for x in args.expect.split()]
        path = follow.align(voices, expected_midi, free_end=True)
        th = proto.Thresholds() if args.standard else proto.Thresholds.beginner()
        graded = {g.voice_index: g for g in follow.grade_alignment(voices, expected_midi, path, th) if g.voice is not None}
        # blue / amber / red / grey: green against red is a trap for red-green colour blindness, so the band label also says
        # the word, and the marks (arrows, hook, !) are there too
        palette = {0: "#1f6fbf", 1: "#e0a030", 2: "#d03a20", -1: "#999999"}
        words = {0: "good", 1: "bit off", 2: "way off"}
        for i, v in enumerate(voices):
            g = graded.get(i)
            if g is None:
                voice_bands.append((v.t0, v.t1, "extra", palette[-1]))
                continue
            marks = ("!" if g.wrong else "") + (("\u25b2" if g.pitch_dir > 0 else "\u25bc") * g.pitch_level) \
                + {-1: "\u2197", 1: "\u2198", 0: ""}[g.scoop_from]
            voice_bands.append((v.t0, v.t1, f"{g.index + 1}: {proto.midi_name(g.target)} {marks}\n{words.get(g.colour, '')}",
                                palette[g.colour]))

    pts = [(f.t, semis(f.f0), f.conf) for f in frames if f.f0 > 0]
    conf_pitches = [p for _, p, c in pts if c >= 0.8]
    if boxes:       # a little below, and up to an octave above, so an octave-up misreading is visible
        lo_m = min(b[0] for b in boxes) - 3
        hi_m = max(b[0] for b in boxes) + 13
    elif conf_pitches:
        lo_m, hi_m = np.percentile(conf_pitches, 1) - 2, np.percentile(conf_pitches, 99) + 2
    else:
        lo_m, hi_m = 40, 80

    panels = ["full"] + (["zoom"] if args.zoom else []) + (["spec"] if args.spectrogram else [])
    fig, axes = plt.subplots(len(panels), 1, figsize=(17, 4.6 * len(panels) + 0.6), squeeze=False)
    for ax, kind in zip(axes[:, 0], panels):
        if kind == "spec":
            ax.specgram(data, NFFT=8192, Fs=sr, noverlap=6144, cmap="magma", vmin=-110, vmax=-40)
            ax.set_ylim(60, 1500)
            ax.set_yscale("log")
            ax.set_ylabel("frequency (Hz, log)")
            ax.set_title("Spectrogram: one string shows one set of evenly spaced harmonics, two strings two interleaved sets")
            ax.set_xlim(0, tmax)
            continue
        lo, hi = (args.zoom if kind == "zoom" else (0.0, tmax))
        for m in range(int(lo_m), int(hi_m) + 1):
            if m % 12 in (0, 2, 4, 5, 7, 9, 11):
                ax.axhline(m, color="#ddd", lw=0.6, zorder=0)
                ax.text(lo + (hi - lo) * 0.003, m + 0.05, proto.midi_name(m), fontsize=7, color="#888", clip_on=True)
        for m, t1, t2, ok, note in boxes:
            if t2 >= lo and t1 <= hi:
                ax.add_patch(Rectangle((t1, m - 0.4), t2 - t1 - 0.01, 0.8, fc="#cde" if ok else "none",
                                       ec="#58a" if ok else "#c40", lw=0.9 if ok else 1.6, ls="-" if ok else "--", zorder=1))
                if not ok:
                    ax.text(t1 + 0.02, m + 0.5, f"expected {proto.midi_name(m)}: {note}", color="#c40", fontsize=9, clip_on=True)
        for t1, t2, label, colour in voice_bands:
            if t2 >= lo and t1 <= hi:
                ax.axvspan(t1, t2, color=colour, alpha=0.18, zorder=0)
                ax.text((t1 + t2) / 2, hi_m - 0.5, label, ha="center", va="top", fontsize=8 if kind == "full" else 10,
                        color="#333", clip_on=True)
        shown = [(t, m, c) for t, m, c in pts if lo - 0.1 <= t <= hi + 0.1]
        weak = [(t, m) for t, m, c in shown if c < 0.8]
        good = [(t, m) for t, m, c in shown if c >= 0.8]
        if weak:
            ax.scatter(*zip(*weak), s=3, c="#bbb", zorder=2)
        if good:
            ax.scatter(*zip(*good), s=4, c="#d33", zorder=3)
        for n in det:
            if lo <= n["t"] <= hi:
                y = n["midi"] + n["cents"] / 100
                ax.plot([n["t"], n["t"] + n["dur"]], [y, y], c="k", lw=2.2, zorder=4)
                if kind == "zoom" or len(det) < 40:
                    ax.text(n["t"] + 0.02, y - 0.42, f'{proto.midi_name(n["midi"])} {n["cents"]:+.0f}c', fontsize=8, clip_on=True)
        ax.set_xlim(lo, hi)
        ax.set_ylim(lo_m, hi_m)
        ax.set_ylabel(f"pitch (semitones, A={args.ref:.0f})")
    axes[0, 0].set_title(f"{os.path.basename(args.wav)}: pitch track (red = confident, grey = not), detected notes (black), "
                         "expected notes (blue boxes)")
    axes[-1, 0].set_xlabel("seconds")
    fig.subplots_adjust(left=0.06, right=0.985, top=0.95, bottom=0.07, hspace=0.25)
    fig.savefig(args.out, dpi=80)
    print(f"{len(det)} notes found; wrote {args.out}")


if __name__ == "__main__":
    main()
