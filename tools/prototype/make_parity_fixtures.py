"""Writes the fixtures that check the Swift port of follow.py against this Python prototype.

    python3 -I tools/prototype/make_parity_fixtures.py

For a few recordings of the public scale pack (samples/violin-scales, fetch_samples.sh scales) it stores the pitch
frames (numbers only, no audio) and what follow.py makes of them: the voices and the alignment. The Swift test
(ParityTests) feeds the same frames to VoiceFinder and VoiceAligner and expects the same answer. The Python works
on the frames as rounded for the file, so a difference can only come from the port. The fixtures also hold the
grade of each note (beginner thresholds), so that the app and the prototype are known to grade alike.

The frames come from recordings by MTG, Freesound pack 20226 "Violin scales", CC BY 3.0
(https://creativecommons.org/licenses/by/3.0/); see tools/prototype/samples/ATTRIBUTION.md.
"""

import glob
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import follow  # noqa: E402
import proto  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "..", "IntonationCore", "Tests", "IntonationCoreTests", "Fixtures")
# id, expected notes (some files in the pack are mislabelled, see proto.SCALE_ACTUAL)
# parity-wobbly: the clean scale 356431 with a +-25 cent wobble (5 Hz) added to the start of every note, as in a
# beginner's playing (the pack's players do not wobble, so the beginner grading rule would never be exercised)
WOBBLY_FROM = "356431"
FILES = {
    "356431": "a-major",           # clean
    "356192": "g-major",           # the G4 -> F#4 slide that used to be lost
    "356437": "g-natural-minor",   # octave flips, mislabelled in the pack (it says a-major)
}


def main() -> None:
    os.makedirs(OUT, exist_ok=True)
    for tag, label in list(FILES.items()) + [("wobbly", FILES[WOBBLY_FROM])]:
        wobbly = tag == "wobbly"
        source = WOBBLY_FROM if wobbly else tag
        wav = glob.glob(os.path.join(HERE, "samples", "violin-scales", f"{source}__*.wav"))[0]
        tonic, mode = proto.SCALE_ACTUAL.get(source, (label[0], label.split("-", 1)[1]))
        up = [proto.SCALE_START[tonic] + i for i in proto.SCALE_STEPS[mode]]
        expected = (up + up[-2::-1])[:proto.SCALE_TRUNCATED.get(tag, 15)]
        frames = [proto.Frame(round(f.t, 4), round(f.f0, 3), round(f.conf, 3), round(f.rms, 5)) for f in proto.load_frames(wav)]
        if wobbly:
            import math
            for v in follow.find_voices(frames):
                for k, f in enumerate(frames):
                    if v.t0 + 0.1 <= f.t <= v.t0 + 0.5 and f.f0 > 0:
                        frames[k] = proto.Frame(f.t, round(f.f0 * 2 ** (25 * math.sin(2 * math.pi * 5 * (f.t - v.t0 - 0.1)) / 1200), 3), f.conf, f.rms)
        voices = follow.find_voices(frames)
        path = follow.align(voices, expected, free_end=True)
        grades = follow.grade_alignment(voices, expected, path, proto.Thresholds.beginner())
        data = {
            "source": f"Freesound {source} by MTG, pack 20226 Violin scales, CC BY 3.0" + (", with a wobble added to the start of each note" if wobbly else ""),
            "expected": expected,
            "frames": [[f.t, f.f0, f.conf, f.rms] for f in frames],
            "voices": [{"t0": v.t0, "t1": v.t1, "midi": None if v.midi is None else round(v.midi, 4),
                        "candidates": [[round(m, 4), round(s, 4)] for m, s in v.cands],
                        "weak": v.weak, "octaveFlips": round(v.octave_flips, 4)} for v in voices],
            "pairs": [[i, j] for i, j in path],
            # what the app should show for each expected note (beginner grading): the Swift test streams the frames
            # through AlignmentFollower and expects the same kind, colour and grades
            "grades": [{"note": g.index, "kind": g.kind, "colour": g.colour,
                        "heldCents": None if g.result is None or g.result.held_cents is None else round(g.result.held_cents, 1),
                        "pitch": None if g.result is None else g.result.grades["pitch"],
                        "approach": None if g.result is None else g.result.grades["approach"],
                        "steadiness": None if g.result is None else g.result.grades["steadiness"],
                        "approachKind": None if g.result is None else g.result.approach}
                       for g in grades],
        }
        with open(os.path.join(OUT, f"parity-{tag}.json"), "w") as f:
            json.dump(data, f, separators=(",", ":"))
        print(f"{tag}: {len(frames)} frames, {len(voices)} voices, {sum(1 for i, j in path if i is not None and j is not None)} matched")


if __name__ == "__main__":
    main()
