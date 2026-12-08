#!/bin/sh
# Generates the Xcode project and opens it.
# Verovio's C++ (std::format with floating point) needs iOS 16.3+, but its package declares
# iOS 16.0 and Xcode builds packages for their own declared minimum, so the IDE build fails
# (CI avoids this by passing IPHONEOS_DEPLOYMENT_TARGET=17.0 on the xcodebuild command line).
# Locally we therefore use a checkout of the pinned Verovio commit with its platform raised to iOS 17.
set -e
cd "$(dirname "$0")"
command -v xcodegen >/dev/null || { echo "Install XcodeGen first: brew install xcodegen"; exit 1; }

REV=$(sed -n 's/^ *revision: *//p' project.yml)
DIR="build/verovio-$REV"
if [ ! -d "$DIR" ]; then
  mkdir -p build
  git clone --quiet https://github.com/rism-digital/verovio "$DIR"
  git -C "$DIR" checkout --quiet "$REV"
  # Also drop the test target: it has no sources and trips up Xcode's local-package validation.
  python3 -I - "$DIR/Package.swift" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read().replace(".iOS(.v16)", ".iOS(.v17)")
s = re.sub(r",\s*\.testTarget\(.*?\)\s*(\n    \])", r"\1", s, flags=re.S)
open(p, "w").write(s)
PY
fi

# Same spec, with the Verovio package pointing at the local checkout.
awk -v dir="$DIR" '
  /^  VerovioToolkit:/ { print; print "    path: " dir; skip = 1; next }
  skip && /^    / { next }
  { skip = 0; print }
' project.yml > project-local.yml
xcodegen generate --spec project-local.yml
rm project-local.yml
open Intonator.xcodeproj
