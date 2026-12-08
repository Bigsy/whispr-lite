# Gating the cleanup LLM (desk research)

Desk research, 2026-12-08, no measurements yet: can most dictations skip the cleanup LLM?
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

**Next step:** measure option 1 with the synthetic cleanup fixtures, because it needs no new
model and cannot skip wrongly.
