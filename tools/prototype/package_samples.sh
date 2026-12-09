#!/usr/bin/env bash
# Build the sample archives for a GitHub release from tools/prototype/samples/.
#
#   tools/prototype/package_samples.sh            # writes tools/prototype/dist/
#
# Four sets, so CI can fetch the small one only. Only files that a check in proto.py uses are
# packed (see samples/README.md); the full Freesound packs are not needed and are not in the release.
#   samples-core.tar.gz          hoochie, D5, G4 bad pitch, the good single notes        (~45 MB)
#   samples-badly.tar.gz         single notes played badly: bad-pitch and tremolo        (~36 MB)
#   samples-scales.tar.gz        the good scales                                         (~169 MB)
#   samples-scales-badly.tar.gz  scales played badly: bad-pitch                          (~133 MB)
# Each comes with a .sha256 file. Publish them all in one release (tag must start with "samples-"):
#   gh release create samples-v2 tools/prototype/dist/* --title "Test samples v2" --notes "..."
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
src="$here/samples"
dist="$here/dist"
mkdir -p "$dist"
rm -f "$dist"/samples-*.tar.gz "$dist"/samples-*.tar.gz.sha256

# pack NAME  — reads the list of files (relative to samples/) from stdin
pack() {
  local name="$1" list
  list="$(mktemp)"
  sort > "$list"
  [ -s "$list" ] || { echo "no files for set $name" >&2; exit 1; }
  while IFS= read -r f; do [ -f "$src/$f" ] || { echo "missing $src/$f" >&2; exit 1; }; done < "$list"
  # COPYFILE_DISABLE: no macOS ._* files in the archive
  COPYFILE_DISABLE=1 tar -C "$src" -czf "$dist/samples-$name.tar.gz" -T "$list"
  (cd "$dist" && { shasum -a 256 "samples-$name.tar.gz" 2>/dev/null || sha256sum "samples-$name.tar.gz"; } > "samples-$name.tar.gz.sha256")
  echo "$dist/samples-$name.tar.gz  $(wc -l < "$list" | tr -d ' ') files  $(du -h "$dist/samples-$name.tar.gz" | cut -f1)"
  rm -f "$list"
}
files() { (cd "$src" && find "$@" -type f); }   # list files, relative to samples/

{ echo ATTRIBUTION.md; echo hoochie_violin.wav; echo violin-d5.wav; echo violin-g4-bad-pitch.wav
  files violin-single-notes ! -name '*overall-quality*'; } | pack core
files violin-single-notes-played-badly \( -name '_readme*' -o -name '*-bad-pitch.wav' -o -name '*-bad-dynamics-tremolo.wav' \) | { echo ATTRIBUTION.md; cat; } | pack badly
{ echo ATTRIBUTION.md; files violin-scales; } | pack scales
files violin-scales-played-badly \( -name '_readme*' -o -name '*-bad-pitch-staccato.wav' \) | { echo ATTRIBUTION.md; cat; } | pack scales-badly
