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

**Conclusion:** rare in practice, but a whole dictation is lost when it happens. A targeted
fallback fits: only when the transcript is empty and the audio has speech energy, trim to the
speech span and decode once more. It runs on about 2% of dictations and cannot change any
non-empty result.
