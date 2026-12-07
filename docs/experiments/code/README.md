# Export code

Cleaned-up copies of what worked in the experiments. They read model weights from a local
Hugging Face snapshot and write Core ML packages; nothing is downloaded or published by them.
Run them in a throwaway virtual environment (Python 3.12 with torch, torchaudio,
transformers, coremltools, soundfile), never in this repository's toolchain.

| File | What it does |
|---|---|
| [cohere_nano_decoder_export.py](cohere_nano_decoder_export.py) | Cohere Transcribe 2.0 Nano decoder: cross-attention K/V, one-call prompt prefill, per-token step, optional MLState variant. `--check` proves token parity with transformers first. |
| [granite_coreml_export.py](granite_coreml_export.py) | Granite Speech 5.0 TurboCTC encoder + CTC head, enumerated lengths or fixed windows, optional 8/4-bit weights, plus the front-end and vocabulary assets. |
| [GraniteModel.swift](GraniteModel.swift) | Reference Swift for Granite as a ParakeetCore model: front end (matches Python to 4e-5), greedy CTC decoding with word timings, long-audio windowing. Written against ParakeetCore's internal types; not built here. |

Example:

```sh
python -I granite_coreml_export.py --model-dir /path/to/granite-snapshot --out /tmp/granite-coreml --assets
xcrun coremlcompiler compile /tmp/granite-coreml/Granite.mlpackage /tmp/granite-coreml
```
