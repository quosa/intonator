"""Writes the fixtures that check the Swift port of follow.py against this Python prototype.

    python3 -I tools/prototype/make_parity_fixtures.py

For a few recordings of the public scale pack (samples/violin-scales, fetch_samples.sh scales) it stores the pitch
frames (numbers only, no audio) and what follow.py makes of them: the voices and the alignment. The Swift test
(ParityTests) feeds the same frames to VoiceFinder and VoiceAligner and expects the same answer. The Python works
on the frames as rounded for the file, so a difference can only come from the port.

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
FILES = {
    "356431": "a-major",           # clean
    "356192": "g-major",           # the G4 -> F#4 slide that used to be lost
    "356437": "g-natural-minor",   # octave flips, mislabelled in the pack (it says a-major)
}


def main() -> None:
    os.makedirs(OUT, exist_ok=True)
    for tag, label in FILES.items():
        wav = glob.glob(os.path.join(HERE, "samples", "violin-scales", f"{tag}__*.wav"))[0]
        tonic, mode = proto.SCALE_ACTUAL.get(tag, (label[0], label.split("-", 1)[1]))
        up = [proto.SCALE_START[tonic] + i for i in proto.SCALE_STEPS[mode]]
        expected = (up + up[-2::-1])[:proto.SCALE_TRUNCATED.get(tag, 15)]
        frames = [proto.Frame(round(f.t, 4), round(f.f0, 3), round(f.conf, 3), round(f.rms, 5)) for f in proto.load_frames(wav)]
        voices = follow.find_voices(frames)
        path = follow.align(voices, expected, free_end=True)
        data = {
            "source": f"Freesound {tag} by MTG, pack 20226 Violin scales, CC BY 3.0",
            "expected": expected,
            "frames": [[f.t, f.f0, f.conf, f.rms] for f in frames],
            "voices": [{"t0": v.t0, "t1": v.t1, "midi": None if v.midi is None else round(v.midi, 4),
                        "candidates": [[round(m, 4), round(s, 4)] for m, s in v.cands],
                        "weak": v.weak, "octaveFlips": round(v.octave_flips, 4)} for v in voices],
            "pairs": [[i, j] for i, j in path],
        }
        with open(os.path.join(OUT, f"parity-{tag}.json"), "w") as f:
            json.dump(data, f, separators=(",", ":"))
        print(f"{tag}: {len(frames)} frames, {len(voices)} voices, {sum(1 for i, j in path if i is not None and j is not None)} matched")


if __name__ == "__main__":
    main()
