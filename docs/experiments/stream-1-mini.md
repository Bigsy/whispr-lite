# Stream-1 Mini as the cleanup model

Measured 2026-12-21 on one Apple M4 Pro (24 GB, macOS 26), llama.cpp b13098 (the installed
runtime), production server flags, each model alone on its own test port.

Candidate: [whisperstream/stream-1-mini](https://huggingface.co/whisperstream/stream-1-mini),
revision `86aa3f2`, `stream-1-mini-vocabulary-q4_k_m.gguf` (484,215,648 bytes, SHA-256
`32bef61b...89ae7`, matching the repository's SHA256SUMS), a Qwen3-0.6B-Base fine-tune. Licence:
Apache-2.0 plus an identification condition: it must be credited as "Stream-1 Mini" by
"Whisperstream". It ran through the new `stream-1-mini` prompt format, which uses:

- its Chat-mode system prompt, verbatim;
- the transcript between `<TRANSCRIPT>` tags;
- its vocabulary contract (a JSON array of at most 32 terms in at most 512 bytes);
- plain ChatML with no thinking block, greedy decoding, and n-gram drafting as for S1-mini.

Why: S1-mini (the FreeFlow fine-tune, Q4_0) drops list words in real use. Desk research found
Stream-1 Mini the best small model in its makers' own 1,914-case suite (88.2% of cases passed,
against 84.3% for S1-mini), with lists the largest gap. That suite is the vendor's, so it was
re-measured here.

## Results

S1-mini and Gemma ran on the same day, with the same harness and the same flags.

| | S1-mini (FreeFlow, Q4_0) | Stream-1 Mini (Q4_K_M) | Gemma 4 E2B (reference) |
|---|---|---|---|
| List items kept: 44 synthetic list dictations, 142 items | 129 (drops in 8 cases) | 140 (1 case) | 142 |
| 57-case English set, realistic word errors (72 observations) | 48 | 141 | 72 |
| Instructions, exact (72) | 57 | 60 | 63 |
| Corrections, exact (6) | 6 | 3 | 6 |
| Dictionary, exact (3) | 3 | 0 | 0 |
| Request p50 / p95, 57-case set | 43 / 164 ms | 45 / 196 ms | 76 / 211 ms |
| Server resident memory after the runs | 1,008 MB | 1,071 MB | 2,838 MB |

Every model gave identical output in all 3 rounds.

**What S1-mini dropped:**

- the first item of short lists: "Monday, Tuesday, Wednesday." became "Tuesday, Wednesday.", and
  "Red, green, blue." became "Green, blue.";
- a name from a list;
- intentional repeats ("red, red and blue");
- words discussed as words ("so, well and actually", "um, uh and er").

Once it replaced a corrected list with invented text: "Invite Sam, Alex and Jo, no, Jordan."
became "Invite Jordan to talk about the weather in London." It also dropped a meaningful
"actually" in a realistic case.

**Stream-1 Mini** kept every list item except "um, uh" discussed as words. Its other misses:

- It answered one question: "is this safe to merge yes or no" became "Is this safe to merge? No".
- It changed a dictionary alias's spoken phrase ("whisper light" became "Whisperer light"), so the
  literal replacement did not fire.
- It left dictated punctuation as words in 2 of 3 cases ("question mark", "period, new line").
  Its own prompt tells it not to convert spoken punctuation.
- It turned spoken enumerations into Markdown numbered lists in 4 of 6 such cases ("first...
  second... third", "step one... step two").
- It kept lead-ins such as "So,", "Okay so basically", "Yeah, so" and "Sorry,": 13 outputs start
  with one, as with Gemma, against 3 for S1-mini. These and the numbered lists make up most of
  its realistic word errors.
- It missed one "scratch that" (it kept "Bring notes.").

## Decision

Not adopted (2026-12-21). It fixes the dropped list items at about 63 MB more memory and the same
latency, but it answered a yes/no question, leaves dictated punctuation as words and adds numbered
lists. [OpenWhispr Text Edit](openwhispr-text-edit.md) does better on all three and was chosen. The
`stream-1-mini` prompt format stays for evaluation only.

## Rerun

`WHISPR_EVALUATE=1 WHISPR_EVALUATE_LISTS=1 WHISPR_EVALUATION_ENGLISH_ONLY=1
WHISPR_CLEANUP_FORMAT=stream-1-mini` with `WHISPR_CLEANUP_ENDPOINT`, `WHISPR_CLEANUP_MODEL` and
`WHISPR_REPORT_SUFFIX` set for the test server (see `Resources/EVALUATION.md`). The list cases
are `Tests/Fixtures/list-cases.json`.

## Revisit if

- Real dictation shows the punctuation or numbered-list behaviour does not matter in practice.
- A new Stream-1 Mini release lands.
- Another small model keeps list items as well without these misses.
