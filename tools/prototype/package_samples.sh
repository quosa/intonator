#!/usr/bin/env bash
# Build the sample archives for a GitHub release from tools/prototype/samples/.
#
#   tools/prototype/package_samples.sh            # writes tools/prototype/dist/
#
# Two sets, so CI can fetch the small one only:
#   samples-core.tar.gz    single recordings, the good single-note pack, hoochie (~90 MB)
#   samples-badly.tar.gz   the "played badly" pack, defects labelled in file names (~470 MB)
# Each comes with a .sha256 file. Publish them with (tag must start with "samples-"):
#   gh release create samples-v1 tools/prototype/dist/* --title "Test samples v1" --notes "..."
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
src="$here/samples"
dist="$here/dist"
mkdir -p "$dist"
rm -f "$dist"/samples-*.tar.gz "$dist"/samples-*.tar.gz.sha256

pack() {  # name, paths...
  local name="$1"; shift
  for p in "$@"; do [ -e "$src/$p" ] || { echo "missing $src/$p" >&2; exit 1; }; done
  # COPYFILE_DISABLE: no macOS ._* files in the archive
  COPYFILE_DISABLE=1 tar -C "$src" -czf "$dist/samples-$name.tar.gz" "$@"
  (cd "$dist" && { shasum -a 256 "samples-$name.tar.gz" 2>/dev/null || sha256sum "samples-$name.tar.gz"; } > "samples-$name.tar.gz.sha256")
  echo "$dist/samples-$name.tar.gz  $(du -h "$dist/samples-$name.tar.gz" | cut -f1)"
}

pack core ATTRIBUTION.md hoochie_violin.wav violin-d5.wav violin-g4-bad-pitch.wav violin-single-notes
pack badly ATTRIBUTION.md violin-single-notes-played-badly
