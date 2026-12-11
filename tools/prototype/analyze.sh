#!/usr/bin/env bash
# Analyse one recording end to end: convert it, find the voices, align them to the expected notes and grade them the
# way the app does (follow.py: the bars as the app draws them, the closing line, each note's numbers), the raw detected
# notes (proto.py --notes) for looking things up, and a plot with the voices shaded in the colour the app gives them.
#
#   tools/prototype/analyze.sh take.m4a --scale C3                    # a one-octave scale up and down
#   tools/prototype/analyze.sh take.m4a --scale D3 minor
#   tools/prototype/analyze.sh take.m4a --expect "D4 D4 E4 D4 G4 F#4" [--partial]
#   tools/prototype/analyze.sh take.wav --scale C3 --zoom 4.5 6.5 --spectrogram
#
# Options: --zoom FROM TO (an extra zoomed panel), --spectrogram (to see two strings sounding),
#          --partial (the take stops before the end), --standard (grade with the standard thresholds, not the
#          beginner preset the app uses), --no-plot.
# Output goes to tools/prototype/dist/analysis/<name>/ (gitignored): take.wav, report.txt, notes.txt, plot.png.
# The pitch tracking is cached, so the three tools together track the recording once.
# Recordings of the children stay out of the repo: delete dist/analysis/ when you are done.
# Needs python3 and, for the plot, matplotlib (installed into dist/venv on first use). Converting m4a needs
# afconvert (macOS) or ffmpeg.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
[ $# -ge 2 ] || { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
input="$1"; shift
[ -f "$input" ] || { echo "no such file: $input" >&2; exit 2; }

expect="" scale=() zoom=() spectro=() partial=() standard=() plot=1
while [ $# -gt 0 ]; do
  case "$1" in
    --expect) expect="$2"; shift 2 ;;
    --scale) scale=("$2"); shift 2
             if [ $# -gt 0 ] && [[ "$1" != --* ]]; then scale+=("$1"); shift; fi ;;
    --zoom) zoom=(--zoom "$2" "$3"); shift 3 ;;
    --spectrogram) spectro=(--spectrogram); shift ;;
    --partial) partial=(--partial); shift ;;
    --standard) standard=(--standard); shift ;;
    --no-plot) plot=0; shift ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done
if [ ${#scale[@]} -gt 0 ]; then
  expect="$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import follow
print(follow.scale_names(sys.argv[2], sys.argv[3]))' "$here" "${scale[0]}" "${scale[1]:-major}")"
fi
[ -n "$expect" ] || { echo "say what was expected: --scale C3 or --expect \"C3 D3 ...\"" >&2; exit 2; }

name="$(basename "$input")"; name="${name%.*}"; name="${name// /_}"
out="$here/dist/analysis/$name"
mkdir -p "$out"

# 1. convert
case "$input" in
  *.wav|*.WAV) wav="$input" ;;
  *) wav="$out/take.wav"
     if command -v afconvert >/dev/null; then afconvert -f WAVE -d LEI16 "$input" "$wav"
     elif command -v ffmpeg >/dev/null; then ffmpeg -loglevel error -y -i "$input" -acodec pcm_s16le "$wav"
     else echo "need afconvert (macOS) or ffmpeg to convert $input" >&2; exit 1; fi ;;
esac

echo "== expected: $expect"
# 2. voices and alignment (tracks the recording once and caches the frames)
echo "== graded like the app  ($out/report.txt)"
python3 -I "$here/follow.py" "$wav" "$expect" ${partial[@]+"${partial[@]}"} ${standard[@]+"${standard[@]}"} | tee "$out/report.txt"

# 3. the raw notes the detector found, without any alignment (for looking things up: when, how long, which pitch)
python3 -I "$here/proto.py" --notes "$wav" > "$out/notes.txt"
echo "== raw detected notes, no matching to the score: $(head -1 "$out/notes.txt")  ($out/notes.txt)"

# 4. plot
if [ "$plot" = 1 ]; then
  venv="$here/dist/venv"
  if [ ! -x "$venv/bin/python" ]; then
    echo "== setting up matplotlib in $venv (once)"
    python3 -m venv "$venv" && "$venv/bin/pip" install -q matplotlib
  fi
  "$venv/bin/python" -I "$here/plot_track.py" "$wav" "$out/plot.png" --expect "$expect" --voices \
    ${zoom[@]+"${zoom[@]}"} ${spectro[@]+"${spectro[@]}"} ${standard[@]+"${standard[@]}"} | sed "s|^|== plot: |"
fi
echo "== all in $out  (derived from the recording: keep it out of git, delete when done)"
