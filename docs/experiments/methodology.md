# Methodology

## Test sets

- **LibriSpeech test-other**: 2,939 utterances, 5.3 hours of real read speech (public,
  OpenSLR). The most trustworthy accuracy comparison here.
- **Synthetic dictation**: 36 dictation-style texts (tech terms, names, numbers, short
  replies, a self-correction, spoken punctuation, fillers, two 20 s paragraphs) spoken by
  macOS `say` with two of ten English voices each (72 clips), plus three degraded copies
  of each: pink noise at two levels and a second voice talking underneath (288 clips).
  Text-to-speech is easier than real speech, so treat these as a relative check.
- **Non-speech clips**: digital silence from 0.1 s to 10 s, pink and brown noise at several
  levels, a click, mains hum, and speech followed or preceded by long silence. Used to catch
  invented text.
- **Real dictation recordings**: the most recent 400 debug recordings from one user (about
  39 minutes, clips up to 31 s), processed counts-only: transcripts never left the machine
  and were never read. With no reference text, the only metrics are agreement between models
  ("odd one out" when the other two agree), empty outputs and timing.

## Scoring

Word error rate after a simple normaliser applied to both reference and output: lowercase,
`%` to "percent", times like 7:15 and 7.15 to words, ordinals and digits to words, hyphens
and slashes to spaces, other punctuation removed, fillers (um, uh, er, hmm) removed, a few
UK/US spellings unified. It is deliberately simple, so absolute numbers are not comparable
with the Open ASR leaderboard; comparisons between models under the same normaliser are.
Known artefacts: archaic LibriSpeech spellings ("any one", "to day") penalise models that
write modern forms.

## Harness

Each model ran in its own small SwiftPM executable that loads the model once, warms it up,
reads a TSV list of WAV/FLAC files, transcribes each (optionally several times, keeping the
median) and writes JSONL with the text and timings. Parakeet models ran through ParakeetCore
itself, so timings match the app's path. Timings are warm, single-clip, wall-clock around
the transcribe call.

Gotchas found on the way:

- Wrap each Core ML prediction loop in `autoreleasepool`; without it IOSurface allocation
  fails after about 70 clips of autoregressive decoding.
- One `MLModel` instance with enumerated input shapes pays about 45 ms each time the shape
  changes. One instance per shape avoids that, but on the GPU each instance holds its own
  copy of the weights.
- A multifunction model shares weights on disk only; each function loaded as its own
  `MLModel` loads the weights again.
- Parakeet's Ultra `AsrManager` throws `invalidAudioData` on clips under about 0.3 s.
- Process memory alone undercounts Neural Engine models: Parakeet's process peaks around
  65 MB while about 600 MB is wired by the Neural Engine. GPU models hold their weights
  in the process.
