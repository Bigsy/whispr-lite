# Cleanup edit analysis

What the LLM cleanup step actually changes, measured on 2,290 real dictations recorded as
cleaned (counts only; no text was read or kept). Each raw/cleaned pair was put in the first
category whose rules make the two match.

| What cleanup changed | Share |
|---|---|
| Nothing | 55% |
| Punctuation or capitals only | 23% |
| 1 to 2 words (half are small words such as "the" or "a") | 11% |
| Dictionary term spellings | 4% |
| Stutters or repeated words | 3% |
| Self-corrections ("no wait", "I mean") | 1.4% |
| Larger rewrites | about 3% |
| Fillers, UK spelling, numbers | under 1% each |

Fillers barely appear because Parakeet already drops most of them.

About 85% of dictations could be handled by ASR plus deterministic rules (spoken punctuation,
stutters, spelling lists, FluidAudio's `TextNormalizer` for numbers and dates), calling the
LLM only on correction cues or custom instructions. No library does all of this; projects
build it from parts.

**Decision:** cleanup stays LLM-only. Small cleanup models are expected to keep improving,
and one path is simpler than maintaining rule sets.

## What would reopen it

- Cleanup latency becomes the main complaint: skipping the LLM for the 78% of dictations
  where it changes nothing or only punctuation is the largest latency saving available.
