# intonator

Find intonation on viola and violin.

An iPad practice app for young string players. It shows the piece being practised, listens while they play, and marks every note:

- in tune, a bit off, or a lot off (sharp or flat)
- whether the note was hit cleanly or slid into pitch
- how steady it was

Later: timing feedback, scale practice, an ear-training game, playback, and importing sheet music from a photo.

Status: the analysis core (`IntonationCore`) is in progress; the app itself comes next. See [docs/SPEC.md](docs/SPEC.md).

## Development

```sh
cd IntonationCore && swift test
python3 -I tools/prototype/proto.py   # NumPy reference of the analysis
```
