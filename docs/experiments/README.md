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

Method, test sets and scoring are in [methodology.md](methodology.md). Reusable export
scripts are in [code/](code/).

## Rules for these notes

- No personal data: no names, accounts, usernames or home paths, no dictionary terms, no
  dictated text, no audio. Results from real dictation are counts only.
- Name the Mac with every timing. All numbers here are from one Apple M4 Pro on macOS 26.
- Record what was measured, the decision and what would reopen it. Keep raw results,
  models and audio out of the repository.
