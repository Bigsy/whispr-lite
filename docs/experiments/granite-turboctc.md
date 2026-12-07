# IBM Granite Speech 5.0 470M TurboCTC

Apache 2.0, released 2026-08 (multilingual update later): a 16-block Conformer encoder with
a CTC head, no decoder loop, native punctuation and capitals, English plus six languages.

**Decision:** not adopted. It was the most accurate model tested, but on Core ML it only
runs on the GPU, so it needs about 1.0 to 1.2 GB against roughly 0.65 GB for Parakeet
Unified. The rule was: not worth it if memory exceeds Parakeet's.

## Accuracy

| | Granite | Unified | Nano | Ultra | Apple |
|---|---|---|---|---|---|
| LibriSpeech test-other WER (2,939) | **2.74%** | 3.33% | 3.52% | 3.70% | 4.57% |
| Synthetic dictation WER (288) | 3.44% | 3.87% | 3.20% | 3.78% | 16% |

Granite was best on clean and noisy synthetic clips and worst with a second voice talking
underneath (7.7% against 6.9% for Unified): it partly transcribes the background speaker.
It outputs "." or "Il." on 3 to 10 s of pure digital silence.

## Core ML export

[code/granite_coreml_export.py](code/granite_coreml_export.py) converts the encoder plus CTC
head. Hugging Face's implementation does not trace as-is; the script patches:

- block attention (128-frame blocks) to avoid shape-derived integers (`aten::Int` breaks the
  converter);
- the subsampling block's `unfold` pooling to a reshape and mean;
- boolean masks to float multiplications (`bitwise_not` on a float mask fails to convert).

The patched graph matches the original within 1e-4. Inputs are 320-value stacked frames at
50 per second; outputs are logits at 12.5 frames per second (80 ms).

| Variant (one model, input lengths 10/20/31/41 s) | Size | GPU time (10 s / 20 s window) | Synthetic WER |
|---|---|---|---|
| 16-bit | 963 MB | 35 / 63 ms | 3.38% |
| 8-bit linear (per channel) | 484 MB | 79 / 171 ms | 3.51% |
| 4-bit linear (blocks of 32) | 271 MB | about 25 ms in an earlier fixed-window test | 4.29% |

8-bit kept LibriSpeech accuracy (2.72%) but runs slower on the GPU. 4-bit lost accuracy on
noise (heavy noise 3.67% against 2.68%).

The Neural Engine compiler rejected every export: fixed windows of 10 s or less, the
enumerated-length model, 16-bit and 8-bit alike. Fixed 15 s and longer windows did compile
(35 ms for 15 s) but on their own they don't help short dictations.

## Memory (M4 Pro)

| | App process peak | Neural Engine (wired) | Total, roughly |
|---|---|---|---|
| Parakeet Unified | 65 MB | about 600 MB (noisy: 380 to 950 MB) | 0.65 GB |
| Granite 16-bit, GPU | 1.2 GB | none | 1.2 GB |
| Granite 8-bit, GPU | 1.0 GB | none | 1.0 GB |
| Granite, one model per window (multifunction) | 4.5 GB | none | 4.5 GB |

## Swift integration (built, then shelved)

A ParakeetCore model choice was written and worked end to end, matching PyTorch accuracy:

- Front end: 80-band HTK mel power spectrum (512-point FFT, 400-sample periodic Hann window
  centred in the frame, 160-sample hop, reflect padding as `torch.stft(center=True)`),
  `log10(max(x, 1e-10))`, floored at 8 below the utterance maximum, then `x / 4 + 1`;
  deltas over 3 frames with edge replication (`(x[t+1] - x[t-1]) / 2`); each frame is
  [mel, delta] (160 values) and pairs of frames are stacked into 320. vDSP's packed real FFT
  is scaled by 2, so halve before squaring. This matched Python to within 4e-5.
- Decoding: per-frame argmax over the valid `frames / 4` outputs, collapse repeats, drop
  blank (id 0) and control tokens, join SentencePiece pieces (`▁` to space, `<0xNN>` byte
  fallback, strip one leading space). Token emission frame x 80 ms gives word timings.
- Long audio: features are computed once over the whole clip (the floor depends on the
  utterance maximum), then encoded in overlapping windows, keeping each output frame once.

## What would reopen it

- Getting the encoder onto the Neural Engine (find which op the compiler rejects and reshape
  it). 8-bit on the Neural Engine should then sit at or below Parakeet's memory.
