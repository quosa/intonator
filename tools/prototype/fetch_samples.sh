#!/usr/bin/env bash
# Download the test recordings from a GitHub release into tools/prototype/samples/.
#
#   tools/prototype/fetch_samples.sh                  # latest samples release, set "core"
#   tools/prototype/fetch_samples.sh all              # latest release, every set
#   tools/prototype/fetch_samples.sh core scales      # chosen sets: core, badly, scales, scales-badly
#   tools/prototype/fetch_samples.sh -t samples-v2    # a specific release (or SAMPLES_TAG=...)
#
# "Latest" means the newest published, non-prerelease release whose tag starts with
# "samples-", so unrelated releases (app builds, say) never get picked up.
# Needs curl and python3. Repo: $SAMPLES_REPO, else $GITHUB_REPOSITORY, else the origin remote.
# $GITHUB_TOKEN / $GH_TOKEN is used if set (higher API rate limit), and dropped if rejected.
# Exit codes: 0 ok, 2 bad usage, 3 no matching release, 4 download or checksum failure.
set -euo pipefail

tag="${SAMPLES_TAG:-}"
sets=()
while [ $# -gt 0 ]; do
  case "$1" in
    -t|--tag) [ $# -ge 2 ] || { echo "$1 needs a value" >&2; exit 2; }; tag="$2"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) sets+=("$1"); shift ;;
  esac
done
[ ${#sets[@]} -gt 0 ] || sets=(core)
ALL_SETS=(core badly scales scales-badly)
[ "${sets[0]}" = all ] && sets=("${ALL_SETS[@]}")

here="$(cd "$(dirname "$0")" && pwd)"
dest="$here/samples"

repo="${SAMPLES_REPO:-${GITHUB_REPOSITORY:-}}"
if [ -z "$repo" ]; then
  url="$(git -C "$here" remote get-url origin 2>/dev/null || true)"
  repo="$(printf '%s' "$url" | sed -E 's#^.*[:/]([^/:]+/[^/]+)$#\1#; s#\.git$##')"
fi
case "$repo" in */*) ;; *) echo "cannot work out the GitHub repo; set SAMPLES_REPO=owner/name" >&2; exit 2 ;; esac

token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
api() {  # url -> stdout; retries without the token if GitHub rejects it
  local u="$1" out
  if [ -n "$token" ]; then
    out="$(curl -fsSL -H "Authorization: Bearer $token" -H "Accept: application/vnd.github+json" "$u" 2>/dev/null)" && { printf '%s' "$out"; return 0; }
  fi
  curl -fsSL -H "Accept: application/vnd.github+json" "$u"
}

if [ -n "$tag" ]; then
  release="$(api "https://api.github.com/repos/$repo/releases/tags/$tag")" \
    || { echo "no release tagged '$tag' in $repo" >&2; exit 3; }
else
  release="$(api "https://api.github.com/repos/$repo/releases?per_page=100")" \
    || { echo "could not list releases of $repo" >&2; exit 3; }
  release="$(printf '%s' "$release" | python3 -I -c '
import json, sys
for r in json.load(sys.stdin):          # newest first
    if r["tag_name"].startswith("samples-") and not r["draft"] and not r["prerelease"]:
        print(json.dumps(r)); break
')"
  [ -n "$release" ] || { echo "no published release with a 'samples-' tag in $repo" >&2; exit 3; }
fi
tag="$(printf '%s' "$release" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')"
echo "samples release: $tag ($repo)"

asset_url() {  # asset name -> download url, empty if absent
  printf '%s' "$release" | python3 -I -c '
import json, sys
name = sys.argv[1]
for a in json.load(sys.stdin)["assets"]:
    if a["name"] == name:
        print(a["browser_download_url"]); break
' "$1"
}

mkdir -p "$dest"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
for s in "${sets[@]}"; do
  stamp="$dest/.fetched-$s"
  if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$tag" ]; then
    echo "  $s: already at $tag"; continue
  fi
  name="samples-$s.tar.gz"
  url="$(asset_url "$name")"
  [ -n "$url" ] || { echo "  $s: release $tag has no $name" >&2; exit 4; }
  echo "  $s: downloading $name"
  curl -fSL $([ -t 2 ] || echo -s) --retry 3 -o "$tmp/$name" "$url" || { echo "  $s: download failed" >&2; exit 4; }
  sum_url="$(asset_url "$name.sha256")"
  if [ -n "$sum_url" ]; then
    curl -fsSL -o "$tmp/$name.sha256" "$sum_url" || { echo "  $s: checksum download failed" >&2; exit 4; }
    want="$(cut -d' ' -f1 < "$tmp/$name.sha256")"
    got="$( { shasum -a 256 "$tmp/$name" 2>/dev/null || sha256sum "$tmp/$name"; } | cut -d' ' -f1)"
    [ "$want" = "$got" ] || { echo "  $s: checksum mismatch" >&2; exit 4; }
  else
    echo "  $s: no .sha256 asset, skipping verification" >&2
  fi
  tar -xzf "$tmp/$name" -C "$dest"
  printf '%s' "$tag" > "$stamp"
  rm -f "$tmp/$name" "$tmp/$name.sha256"
done
echo "samples in $dest"
