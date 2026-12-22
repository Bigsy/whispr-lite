# Other small cleanup models

Measured 2026-12-21 on one Apple M4 Pro (24 GB, macOS 26), llama.cpp b13098, each model alone with
the app's flags for models without a drafter (`ngram-cache`, 32 draft tokens, `--cache-ram 0`).
Same 57-case English set and 44 list dictations as
[openwhispr-text-edit.md](openwhispr-text-edit.md), 3 rounds.

A local adapter turned the app's `openwhispr-text-edit` requests into each model's own published
prompt, so no prompt code was added to the app. OpenWhispr 0.8B went through the same adapter as a
control: its outputs were identical to the direct run.

| | OpenWhispr 0.8B (control) | OpenWhispr 2B | SpeakoFlow Mini 0.8B | Spokenly Cleanup 1 | Raccoon 0.6B | ScribeKey Fast 350M |
|---|---|---|---|---|---|---|
| Revision | `10d3c10` | `c4bd05d` | `8354317` | `79936c9` | `ac1e46a` | `735362e` |
| File | Q4_K_M, 529 MB | Q4_K_M, 1,274 MB | Q4_K_M, 542 MB | Q8_0, 639 MB | Q4_K_M, 397 MB | Q8_0, 379 MB |
| Licence | AGPL-3.0 | AGPL-3.0 | Apache-2.0 | Apache-2.0 | CC BY-NC 4.0 | LFM Open License plus terms |
| List items kept (142) | 138 | 137 | 139 | 134 | 133 | 129 |
| Instructions, exact (72) | 69 | 69 | 3 | 66 | 51 | 60 |
| Realistic, exact / word errors (72) | 33 / 63 | 30 / 69 | 0 / 132 | 27 / 60 | 30 / 33 | 27 / 138 |
| Punctuation, exact (6) | 6 | 6 | 3 | 3 | 3 | 3 |
| Dictionary, exact (3) | 3 | 3 | 0 | 0 | 0 | 0 |
| Request p50 / p95, adapter included | 65 / 175 ms | 114 / 329 ms | 51 / 133 ms | 37 / 110 ms | 42 / 100 ms | 25 / 75 ms |
| Resident memory after the runs | 797 MB | 1,500 MB | 784 MB | 1,225 MB | 994 MB | 545 MB |

Every model gave identical list output in all 3 rounds. Only the OpenWhispr models take a
dictionary; for the others only the literal alias replacements apply.

## Findings

- **OpenWhispr 2B:** no better than 0.8B here, for almost twice the memory and time.
- **SpeakoFlow Mini:** low exact scores are by design. It expects a rules layer to handle fillers,
  capitals and punctuation first, and alone it leaves them. It also turned a spoken enumeration into
  a numbered list and lost "if we have time" from it, and dropped a word of a dictionary alias.
- **Spokenly Cleanup 1:** the best of the Apache-2.0 models without extra rules. It left some
  fillers in, left dictated punctuation as words and dropped words discussed as words. It uses more
  memory than OpenWhispr 0.8B.
- **Raccoon:** fewest realistic word errors, but it obeyed one dictation (it replied with JSON),
  often left dictated punctuation as words, and sometimes skipped capitals.
- **ScribeKey Fast:** fastest and smallest, but it loses content: "yeah that's fine by me. ship it"
  became "Ship it.", and a list of three invitees became one. It also rewrote "Postgres" as
  "PostgreSQL" (3 of its 13 list misses).

Not tested: the LFM2.5-350M cleanup model, which does not publish its prompt, and Muesli 0.8B v15,
which has no GGUF build.

## Decision

None adopted. OpenWhispr Text Edit 0.8B stays the optional cleanup model. If its AGPL-3.0 licence
rules it out for a release, Spokenly Cleanup 1 is the closest permissive replacement, at about
430 MB more memory and without dictionary support.

## Revisit if

- The AGPL-3.0 licence turns out to be a problem.
- A rules layer is added before cleanup; SpeakoFlow Mini is built for that.
- One of these models gets a new release.
