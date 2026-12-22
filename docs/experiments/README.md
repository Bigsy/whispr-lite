# Speech and cleanup experiments

Measured experiments with speech recognition (ASR) models and the cleanup step, kept so
the same ground is not covered twice. Read this before proposing a new ASR model, a new
runtime or a change to how cleanup works.

## Decisions

| Date | Topic | Decision | Revisit if |
|---|---|---|---|
| 2026-12-07 | [Cohere Transcribe 2 / Nano](cohere-transcribe-2.md) | Not adopted. Accuracy roughly equal to Parakeet Unified; slower (decoder loop). | A faster export appears, or it clearly beats Unified on real speech. |
| 2026-12-07 | [IBM Granite Speech 5.0 TurboCTC](granite-turboctc.md) | Not adopted. Most accurate model tested, but GPU-only on Core ML, so it needs about 1.0 to 1.2 GB against Parakeet's ~0.65 GB. | It compiles for the Neural Engine (memory would then fit). |
| 2026-12-07 | [CTC vocabulary boosting](vocabulary-boosting.md) | Not adopted for now. Safe with dictation thresholds but the gain is small. | Dictionary terms are still misheard after an ASR change. |
| 2026-12-07 | [Apple SpeechAnalyzer](apple-speechanalyzer.md) | Rejected. Clearly less accurate and slower. | A new macOS release changes the model. |
| 2026-12-08 | [Short words in silence](short-word-silence.md) | Rare in real use (no real drops in 286 dictations). Fixed: an empty result with voiced speech is decoded once more, trimmed. | It shows up in real use, or a FluidAudio update fixes it upstream. |
| 2026-12-08 | [Cleanup gate and n-gram drafting](cleanup-gate-research.md) | Shipped llama.cpp n-gram drafting for drafter-less cleanup models: identical output, median 78 to 66 ms, 90th percentile 188 to 138 ms. No separate gate: S1-mini cleanup is already ~80 ms. | The cleanup model changes, or cleanup latency becomes the main delay again. |
| 2026-12-07 | [Cleanup edit analysis](cleanup-edit-analysis.md) | Cleanup stays LLM-only; no rules-first path. Small models are expected to keep improving. | Cleanup latency becomes the main complaint. |
| 2026-12-21 | [Stream-1 Mini](stream-1-mini.md) | Not adopted; OpenWhispr Text Edit was chosen. Keeps list items that S1-mini drops (140 against 129 of 142), with about 63 MB more memory and the same latency. But it answered 1 question, leaves dictated punctuation as words and makes numbered lists. | Real dictation shows those misses do not matter, or a new release lands. |
| 2026-12-21 | [OpenWhispr Text Edit 0.8B](openwhispr-text-edit.md) | Adopted as the optional cleanup model in place of S1-mini, which was removed. Keeps list items (138 against 129 of 142), best on instructions and punctuation, 848 MB against 987 MB. About 23 ms slower at the median. Needs `--cache-ram 0` (2.3 GB without). AGPL-3.0. | Real dictation shows dropped or answered dictations, or a new version lands. |
| 2026-12-21 | [Other small cleanup models](small-cleanup-models.md) | None adopted: OpenWhispr 2B, SpeakoFlow Mini, Spokenly Cleanup 1, Raccoon and ScribeKey Fast. OpenWhispr Text Edit 0.8B stays. Spokenly Cleanup 1 is the closest Apache-2.0 fallback. | The AGPL-3.0 licence becomes a problem, or one of them gets a new release. |

Method, test sets and scoring are in [methodology.md](methodology.md). Reusable export
scripts are in [code/](code/).

## Rules for these notes

- No personal data: no names, accounts, usernames or home paths, no dictionary terms, no
  dictated text, no audio. Results from real dictation are counts only.
- Name the Mac with every timing. All numbers here are from one Apple M4 Pro on macOS 26.
- Record what was measured, the decision and what would reopen it. Keep raw results,
  models and audio out of the repository.
