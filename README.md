# intonator

Find intonation on viola and violin.

An iPad practice app for young string players. It shows the piece being practised, listens while they play, and marks every note:

- in tune, a bit off, or a lot off (sharp or flat)
- whether the note was hit cleanly or slid into pitch
- how steady it was

Later: timing feedback, scale practice, an ear-training game, playback, and importing sheet music from a photo. See [docs/SPEC.md](docs/SPEC.md).

## Repository layout

| Path | What |
|---|---|
| `IntonationCore/` | Swift package: pitch tracking, note grading, music theory. No UI; builds on macOS and Linux. |
| `App/` | SwiftUI iPad app. `project.yml` is an [XcodeGen](https://github.com/yonaskolb/XcodeGen) spec; the Xcode project is generated. |
| `tools/prototype/proto.py` | NumPy version of the same analysis, for tuning thresholds and analysing recordings. |
| `docs/SPEC.md` | Design decisions and milestones. |

## Prerequisites

| For | You need |
|---|---|
| Core tests | Swift 5.9 or later. On a Mac it comes with Xcode; on Linux, install a toolchain from [swift.org](https://www.swift.org/install/). |
| Prototype | Python 3.10 or later with NumPy: `python3 -m pip install numpy` |
| App | A Mac with Xcode 16 or later, and XcodeGen: `brew install xcodegen` |
| App on a real iPad | An Apple developer account (your team selected in Xcode) and the iPad in developer mode |

## Build and test locally

### Core package

```sh
cd IntonationCore
swift test
```

The tests feed synthetic violin-like signals (steady notes, glides, wobble, bow scratch, pizzicato) through the analysis, so they need no audio hardware.

### Prototype

```sh
python3 -I tools/prototype/proto.py                 # synthetic checks, prints PASS/FAIL per case
python3 -I tools/prototype/proto.py take.wav 69     # analyse a recording of one note (MIDI 69 = A4)
```

Recordings should be 16-bit WAV files. Keep them out of the repository.

### App

```sh
App/open-xcode.sh
```

This generates `App/Intonator.xcodeproj` and opens it in Xcode. Quit Xcode before running it: the script starts Xcode with `App/Global.xcconfig`, which builds every target, including the Verovio package, for iOS 17. Verovio's C++ needs iOS 16.3 or later but its package declares 16.0, so a plain Xcode build fails in Verovio with "to_chars is unavailable". If you see that error, Xcode wasn't started by the script.

Then in Xcode:

1. Pick the `Intonator` scheme and an iPad simulator, or your iPad.
2. For a real iPad: under the target's **Signing & Capabilities**, choose your team. The bundle ID is `io.github.quosa.intonator`.
3. Run. The simulator uses the Mac's microphone, so you can try listening on the Mac.

To see the score markings without playing, add launch arguments under **Product → Scheme → Edit Scheme → Run → Arguments**:

- `-demo`: sample marks on the first notes
- `-viola`: start with the viola part
- `-names`: show Finnish note names

Command-line build for a simulator (what CI does):

```sh
cd App
xcodegen generate
xcrun simctl list devices available | grep iPad      # pick a simulator name
xcodebuild build -project Intonator.xcodeproj -scheme Intonator \
  -destination 'platform=iOS Simulator,name=<iPad simulator name>' \
  IPHONEOS_DEPLOYMENT_TARGET=17.0 CODE_SIGNING_ALLOWED=NO
```

## CI

| Workflow | Runs | What |
|---|---|---|
| `core.yml` | every push and PR | Swift tests on Linux and macOS, prototype checks |
| `app.yml` | every push and PR | Simulator build, plus screenshots of the `-demo` launch (artifact `screenshots`) |
| `release.yml` | manually | Signed build uploaded to TestFlight, or an Ad Hoc `.ipa` |

`release.yml` needs the repository variable `APPLE_TEAM_ID` and the secrets `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_PRIVATE_KEY` (an App Store Connect API key with the Admin role, so Xcode can manage signing in CI).
