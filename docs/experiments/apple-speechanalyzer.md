# Apple SpeechAnalyzer (macOS 26)

`SpeechTranscriber` (preset `.transcription`) and `DictationTranscriber` (preset
`.shortDictation`), on-device, locale en_GB for dictation clips and en_US for LibriSpeech.

**Decision:** rejected.

| | SpeechTranscriber | DictationTranscriber | Unified |
|---|---|---|---|
| LibriSpeech test-other WER | 4.57% | not run | 3.33% |
| Synthetic dictation WER | 16% | 22% | 3.9% |
| 2 to 5 s clip, median | 90 ms | 82 ms | 45 ms |

Contextual strings (`AnalysisContext.contextualStrings`) made no measurable difference.
DictationTranscriber reports its result as a single non-final result, so collect volatile
results too. Like Unified, SpeechTranscriber returned nothing for "Yes." followed by long
silence.
