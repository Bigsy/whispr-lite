# Cohere Transcribe 2 and Transcribe 2 Nano

Released 2026-12-07 (Apache 2.0). Transcribe 2 is a 2B-parameter encoder-decoder; Nano is
450M (24-layer FastConformer encoder, 4-layer grouped-query transformer decoder, 16,384-token
SentencePiece vocabulary). 14 languages, verbatim or "clean" transcripts, no streaming, no
custom vocabulary or prompting. Cohere's speed claims are batch throughput on NVIDIA data
centre GPUs, not single-clip latency on a Mac.

**Decision:** not adopted. Accuracy is roughly equal to Parakeet Unified and it is slower,
because the decoder emits one token per Core ML call.

## Accuracy

| | Unified | Ultra | Nano |
|---|---|---|---|
| LibriSpeech test-other WER | **3.33%** | 3.70% | 3.52% |
| Synthetic dictation WER (288 clips) | 3.87% | 3.78% | **3.20%** |
| Real recordings: odd one out of three (400 clips) | 47 | **25** | 29 |

Nano was better on tech terms in the synthetic set (PostgreSQL, Lambda, TODO). Clean mode
only removes fillers ("um", "uh", "you know"); it does not replace the cleanup step.

## Speed (M4 Pro, warm, median per clip)

| Clip length | Unified | Nano, FluidInference export | Nano, FluidVoice export | Nano, rebuilt decoder |
|---|---|---|---|---|
| under 2 s | 34 ms | 86 ms | 37 ms | 34 ms |
| 2 to 5 s | 45 ms | 153 ms | 89 ms | 70 ms |
| 5 to 10 s | 46 ms | 170 ms | 117 ms | 96 ms |

- **FluidInference export** (`FluidInference/cohere-transcribe-2.0-nano-coreml`, FluidAudio
  PR 1234, unmerged at the time): fixed 35 s encoder window (46 ms whatever the clip length)
  and a decoder that re-reads the whole encoder output every step (3.8 ms per step).
- **FluidVoice export** (`FluidVoice-Labs/cohere-transcribe-2.0-nano-coreml-8bit`): encoder in
  four pieces with 5/15/35 s windows (8 ms for 5 s, 24 ms for 15 s, once each window has its
  own model instance) and cross-attention keys/values computed once (2.7 ms per step). Its
  8-bit decoder gives wrong text on the CPU.
- **Rebuilt decoder** ([code/cohere_nano_decoder_export.py](code/cohere_nano_decoder_export.py)):
  exported from Cohere's weights, token-identical to the Hugging Face reference in fp32;
  16-bit is exact on the Neural Engine and GPU, drifts on the CPU (CPU needs 32-bit, which is
  slower). Best: FluidVoice encoder on the Neural Engine, this decoder on the GPU, with the
  6-token prompt processed in one call. A stateful variant (`MLState` self-attention cache,
  cross-attention keys/values written once) reached 2.0 ms per step on the GPU, the floor:
  Core ML's per-call overhead dominates a decoder this small.

## Invented text

Nano says "Yeah" or "Okay" on under 1 s of pure digital silence and on a click; from 1 s up
it stays empty, so padding short clips to 1 s (as ParakeetCore does) avoids it. Unified does
the same on short quiet noise, and returned nothing for "Yes." followed by 10 s of silence
(Ultra and Nano got it).

## What would reopen it

- A Core ML export whose decoder checks a whole run of tokens per call (prompt prefill plus
  speculative decoding from a Parakeet draft would get under the 2 ms per-token floor).
- Clear evidence it is more accurate than Unified on real dictation.
