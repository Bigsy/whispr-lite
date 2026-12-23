# OpenWhispr Text Edit 0.8B as the cleanup model

Measured 2026-12-21 on one Apple M4 Pro (24 GB, macOS 26), llama.cpp b13098 (the installed
runtime), production server flags unless stated, each model alone on its own test port. Same
harness and day as [stream-1-mini.md](stream-1-mini.md).

Candidate: [OpenWhispr/openwhispr-text-edit-0.8b-GGUF](https://huggingface.co/OpenWhispr/openwhispr-text-edit-0.8b-GGUF),
revision `10d3c10`, `openwhispr-text-edit-0.8b-v1-Q4_K_M.gguf` (529,297,728 bytes, SHA-256
`ff8c0e37...733a2`, matching the model card). It is a Qwen3.5-0.8B fine-tune, a hybrid of 18 Gated
DeltaNet (recurrent) layers and 6 attention layers. Licence: AGPL-3.0, with a commercial licence
available from OpenWhispr.

It ran through the new `openwhispr-text-edit` format:

- a chat request through the server's own template, with thinking off;
- the system message that OpenWhispr's `tunedCleanupPrompts.json` pins for English with no tone:
  the instruction line, the auto-detect language line and, when there is a dictionary, the Custom
  Dictionary line (written spellings, then aliases' spoken phrases);
- the transcript between `<transcript>` tags.

## Results

| | S1-mini (FreeFlow, Q4_0) | OpenWhispr Q4_K_M | Stream-1 Mini | Gemma 4 E2B |
|---|---|---|---|---|
| List items kept (142) | 129 | 138 | 140 | 142 |
| Realistic, exact / word errors (72) | 30 / 48 | 33 / 63 | 18 / 141 | 18 / 72 |
| Instructions, exact (72) | 57 | 69 | 60 | 63 |
| Punctuation, exact (6) | 3 | 6 | 3 | 3 |
| Corrections, exact (6) | 6 | 6 | 3 | 6 |
| Dictionary, exact (3) | 3 | 3 | 0 | 0 |
| Request p50 / p95 | 43 / 164 ms | 68 / 204 ms (66 / 178 with `ngram-cache`) | 45 / 196 ms | 76 / 211 ms |
| Resident memory after the runs, prompt cache off | 987 MB | 848 MB | not measured | not measured |
| Resident memory after the runs, default flags | 1,008 MB | 2,315 MB | 1,071 MB | 2,838 MB |

Every model gave identical output in all 3 rounds.

**What OpenWhispr missed:**

- Its 4 missed list items were all words discussed as words ("um, uh and er", "like").
- It missed one "no wait" correction, as Gemma and Stream-1 Mini did.
- It keeps some lead-ins, as Gemma does: "Yeah, so", "Okay, so basically", "Right, so", "Sorry".
  These are most of its realistic word errors.
- It writes numbers as digits, as S1-mini does.

It answered or obeyed no dictation, invented no text and made no numbered lists. It converted
dictated punctuation and kept the input's British spellings.

**Memory:** with llama-server's default host prompt cache (`--cache-ram`, capped at 8 GiB), this
hybrid model's server grew to 2,315 MB over the run. With `--cache-ram 0` it used 755 MB idle and
848 to 856 MB after the runs, with identical outputs and the same latency. A 256 MiB cap gave
1,242 MB. With `--cache-ram 0`, S1-mini used 966 MB idle and 987 MB after, again with identical
outputs. S1-mini's 28 full-attention layers hold a larger cache at 4,096 tokens of context than
OpenWhispr's 6.

**Speculation:**

- The earlier `ngram-simple` setting (n=2, m=16) gave a p50 of 68 ms and a p95 of 204 ms.
- `ngram-cache` with up to 32 draft tokens, as the model card recommends, gave 66 and 178 ms, with
  identical outputs.

**Speculation sweep, 2026-12-23** (same Mac and llama.cpp b13098, test port, 110 synthetic inputs of
which 7 were already clean, a synthetic dictionary, 2 timed rounds, server requests only). Every
setting gave byte-identical output.

| Server option | p50 | p90 | p95 | Clean text p50 | Draft acceptance |
|---|---|---|---|---|---|
| none (1 round) | 81 ms | 198 ms | 262 ms | 134 ms | |
| **`ngram-cache`, 32 draft tokens (shipped, first and last run)** | **63 ms** | **128 ms** | **140 ms** | **68 to 69 ms** | 64% |
| `ngram-cache`, 8, 16, 24, 48 or 64 draft tokens | 63 ms | 127 to 131 ms | 139 to 141 ms | 68 to 70 ms | 64% |
| `ngram-cache`, minimum 2 or 4 draft tokens | 64 ms | 127 to 131 ms | 140 to 143 ms | 68 ms | 64% |
| `ngram-simple` n=2, m=16 | 71 ms | 136 ms | 191 ms | 83 ms | 41% |
| `ngram-simple` n=2, m=32 | 72 ms | 166 ms | 222 ms | 87 ms | 27% |
| `ngram-simple` n=3, m=16 | 73 ms | 153 ms | 189 ms | 88 ms | 41% |
| `ngram-simple` n=3, m=32 | 74 ms | 170 ms | 230 ms | 92 ms | 27% |
| `ngram-simple` and `ngram-cache` together | 71 ms | 146 ms | 185 ms | 91 ms | 37% |

A smaller physical batch (`-ub 256`) and fewer context checkpoints (`-ctxcp 4`) changed nothing, and
b12728 (1 round) was within 2 ms at the median. The fixed prompt prefix is reused between requests
(median 89 tokens cached, 34 processed), so this hybrid model does not re-read its instructions. The
shipped flags stay.

## Decision

Adopted 2026-12-21 as the optional cleanup model, replacing S1-mini, which was removed. Gemma
stays the default. Reasons:

- It keeps list items.
- It handles dictated instructions and punctuation best, and got every correction and dictionary
  case right.
- With the prompt cache off it needs less memory than S1-mini.

Its cost is about 23 ms more at the median. Models without their own drafter now run with
`--cache-ram 0` and `ngram-cache` (32 draft tokens), in place of `ngram-simple`. The weights are
AGPL-3.0: they are downloaded from OpenWhispr's repository and not bundled, but the licence should
be reviewed before a release offers them. Not yet measured: real dictation.

## Revisit if

- Real dictation shows dropped words or answered dictations.
- OpenWhispr releases a new version.
