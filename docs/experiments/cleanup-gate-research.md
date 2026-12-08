# Gating the cleanup LLM

Desk research and one measurement, 2026-12-08: can most dictations skip the cleanup LLM?
Context from [cleanup-edit-analysis.md](cleanup-edit-analysis.md): 55% unchanged, 23%
punctuation-only.

Cost asymmetry: a wrong "needs cleanup" only costs the normal call; a wrong "skip" inserts
uncleaned text. So the gate needs very high recall on "needs cleanup".

## Options

1. **Echo verification in the cleanup LLM itself.** Treat the transcript as a draft and verify
   it in one batched pass (speculative or prompt-lookup decoding, as in Shallow Aggressive
   Decoding for grammar correction, arXiv 2106.04970). Unchanged text costs about one extra
   prefill; changed text also speeds up, because the unchanged parts are accepted in batches.
   No separate model and no wrong skips under greedy decoding (near-lossless in practice:
   llama.cpp logits differ slightly across batch sizes). llama.cpp ships n-gram drafting
   (`--spec-type ngram-simple`); whether it drafts from prompt tokens needs checking.
2. **A distilled tiny encoder** (Ettin 17M/32M, MIT; ModernBERT-base, Apache-2.0) on Core ML.
   Reported 3.5 to 6 ms on the Neural Engine for 128 tokens, p95 about 6 times the median when
   not kept warm. Trained on labels from running the real cleanup prompt over synthetic,
   Parakeet-style text (public disfluency sets with commercial-friendly licences: LARD and
   Disfl-QA, both CC BY 4.0). Risk: punctuation-only edits are hard to catch at high recall;
   labels go stale when the prompt, dictionary or instructions change.
3. **Rules plus a bag-of-words classifier** (Model2Vec, fastText): microseconds, but blind to
   word order and punctuation placement.

Existing task models (disfluency taggers, punctuation restorers, NeMo punctuation) don't
predict whether this prompt would change a transcript; several are non-commercial.

## What other products do

None documents a learned gate. VoiceInk skips 3 words or fewer (off by default); open-source
projects skip short dictations without filler or correction cues (one reported p90 latency
falling from 1.03 to 0.66 s); FreeFlow reportedly skips about 40% with an undisclosed method.

## Evaluation, if built

Skip rate at a false-skip rate of at most about 0.5%, with per-category recall (self-corrections,
dictionary terms, spoken punctuation and command-like dictations need about 100%), checked by
running the gate in shadow mode beside cleanup and recording counts only.

## Measured: n-gram drafting in llama.cpp (option 1)

S1-mini (the default cleanup model, no drafter of its own), llama.cpp b12728, M4 Pro, a separate
test server with the app's flags, the app's exact S1-mini prompt with a synthetic vocabulary, 117
synthetic fixtures (102 the model edits, 15 it returns unchanged), 3 rounds, warm rounds timed.

| Server option | Output vs plain | Median | Unchanged median | 90th percentile | Slowest |
|---|---|---|---|---|---|
| none (two runs) | | 78 ms | 101 to 109 ms | 188 to 191 ms | 613 to 652 ms |
| `ngram-simple` n=12, m=48 (defaults) | identical | 74 ms | 82 ms | 183 ms | |
| `ngram-simple` n=4, m=32 | identical | 69 ms | 54 ms | 169 ms | |
| **`ngram-simple` n=2, m=16** | **identical** | **66 ms** | **56 ms** | **138 ms** | **288 ms** |
| `ngram-simple` n=3, m=16 | identical | 65 ms | 59 ms | 147 ms | 275 ms |
| `ngram-simple` n=2, m=32 | identical | 71 ms | 49 ms | 150 ms | 278 ms |
| `ngram-simple` n=1, m=16 | identical | 72 ms | 58 ms | 156 ms | 428 ms |
| `ngram-map-k` n=3, m=32 | identical | 76 ms | 105 ms | 187 ms | |

`ngram-simple` drafts from n-grams anywhere in the context, including the transcript in the prompt,
so it is prompt-lookup decoding with no extra model. Outputs were byte-identical in every run.

**Decision:** shipped for models without their own drafter (`--spec-type ngram-simple
--spec-ngram-simple-size-n 2 --spec-ngram-simple-size-m 16` in `CleanupStack.serverArguments`).
Gemma keeps its multi-token-prediction drafter.

Gemma (the other cleanup model, which ships its own multi-token-prediction drafter), same fixtures
and chat request as the app:

| Server option | Output vs current | Median | Unchanged median | 90th percentile | Slowest | Draft acceptance |
|---|---|---|---|---|---|---|
| **draft-mtp, current (two runs)** | | **110 to 111 ms** | **114 to 118 ms** | **221 to 224 ms** | 586 to 596 ms | 75% |
| none | identical | 171 ms | 260 ms | 455 ms | 1,393 ms | |
| ngram-simple n=2, m=16 | identical | 165 ms | 119 ms | 325 ms | 903 ms | 41% |
| draft-mtp and ngram-simple together | identical | 123 ms | 120 ms | 278 ms | 748 ms | 49% |

Gemma's own drafter already beats n-gram drafting, and combining the two is slower than the drafter
alone, so Gemma keeps draft-mtp only.

With S1-mini, cleanup already takes about 80 ms at the median (the "hundreds of ms" figures came
from the earlier Gemma setup), so a separate skip gate would now save little. Real dictation is
55% unchanged, against 13% in this fixture set, so the real gain should be larger than the
synthetic median suggests.

**Revisit if:** the cleanup model changes (re-measure n and m, or check for a drafter), or cleanup
latency again becomes the main delay; then a learned gate (option 2) is the next step.
