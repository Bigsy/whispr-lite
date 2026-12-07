# CTC vocabulary boosting (FluidAudio)

FluidAudio's `VocabularyBoostingSession` runs a separate 110M Parakeet CTC model over the
audio and rescores the transcript against a word list. In current FluidAudio it works with
Parakeet TDT models and with Unified batch. It adds about 15 ms per clip (M4 Pro).

**Decision:** not adopted for now. With dictation thresholds it is safe but the gain is
small; with default thresholds it makes Unified worse.

| | Unified, default | Unified, dictation preset | Ultra, default | Ultra, dictation preset |
|---|---|---|---|---|
| Synthetic WER, before to after | 3.85 to **5.01%** | 3.85 to 3.58% | 3.78 to 3.35% | 3.78 to 3.29% |
| Clips improved / made worse | 12 / 52 | 6 / 0 | 13 / 3 | 9 / 0 |
| Term recall (120 term uses) | 94 to 106 | 94 to 100 | 93 to 107 | 93 to 102 |
| Real recordings changed (400) | 27 | 2 | 17 | 2 |

The dictation preset is `Thresholds(cbw: 0, minSimilarity: 0.7)`, as FluidAudio recommends
for dictation (issue 967). The synthetic set used a 35-term list of generic tech terms and
names; real recordings used the user's own dictionary (contents not recorded here).

## What would reopen it

- Dictionary terms still misheard often after an ASR model change.
- Moving the dictionary out of the cleanup prompt (the S1-mini repetition loop needed the
  dictionary block to trigger).
