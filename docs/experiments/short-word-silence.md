# Short dictations with leading or trailing silence

Parakeet Unified sometimes returns nothing for a lone short word ("Yes.", "No.", "Thanks.")
surrounded by long silence. Measured 2026-12-08 on an M4 Pro through ParakeetCore 0.3.0.

## Synthetic reproduction

Six short replies spoken by two macOS voices, padded with 0 to 12 s of silence after and 0
to 5 s before, over three floors: digital zeros, white noise at about -70 dBFS and about
-55 dBFS (396 clips).

| | Unified | Ultra |
|---|---|---|
| Empty results | 15/396 | 1/396 |
| Trailing silence only (up to 12 s) | 2/216, both 12 s of digital zeros | 0 |
| 2 to 5 s of leading silence | 11/108 | 0 |

- Leading silence is the main trigger, not trailing; pure digital zeros make it worse.
- Adding a tiny noise floor to digital zeros barely helped (10 to 8 of 132).
- Trimming leading and trailing silence to 0.3 s (fixed -60 dB threshold) before decoding cut
  empties from 15 to 2 and broke nothing. The two left were in -55 dB noise, above the fixed
  threshold, so an adaptive threshold should catch them.

## Real use (counts only)

- Over about 1.5 days, 6 of 286 dictations came back empty. Ultra also heard nothing in all
  6, so none was a dropped word; they were empty or near-empty presses.
- Earlier, 1 of 400 recent recordings was empty for Unified but not for Ultra and Nano.
- Leading silence before the first word: median 0.8 s, 90% under 1.3 s, 14 of 392 over 2 s.

**Conclusion:** rare in practice, but a whole dictation is lost when it happens.

## Fix (`TranscriptTail`, empty transcripts only)

When the transcript is empty, take the frames above the empty-result speech level (RMS 0.008),
require at least two of them to be voiced, trim to that span with 0.3 s before and at least
a one-second window, and decode once more. Keep the retry only if it is credible (FluidAudio's
0.7 mean-confidence bar) and not just a filler ("Uh", "Um").

- Voicing is the peak normalized autocorrelation of the pre-emphasized 80 ms frame over 60 to
  400 Hz lags. Synthetic short words scored at least 0.29 on their second-best frame; pink,
  brown and white noise bursts at most 0.14; the threshold is 0.25.
- The one-second minimum matters: ParakeetCore pads shorter audio, so word timings can run past
  a shorter span, and longer leading margins (0.8 s) made Unified miss the word again.
- Results through the app's own backend: all 15 dropped words recovered (retry 220 to 430 ms
  including the first decode), no non-empty result changed, 0 words invented on 58 noise
  bursts and clicks (before the voicing and filler guards: 33 of 58 produced "Uh" or "Yeah."),
  and the retry never fired on the 400 most recent real recordings.
- Known limit: background speech with no dictation is voiced, so it can be retried; the
  confidence bar is the only guard there.
