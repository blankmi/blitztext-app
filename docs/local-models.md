# Local Models

All speech recognition in Blitztext runs on your Mac. The app does not bundle a model; it downloads the one you choose from Hugging Face into `~/Library/Application Support/Blitztext/models/`.

## Recommended Model

**Parakeet Ultra** via [FluidAudio](https://github.com/FluidInference/FluidAudio), on Apple silicon: very fast, 25 European languages, detects the language. Moondream's post-training of NVIDIA Parakeet TDT 0.6B v3 with fewer errors (German FLEURS: 4.9 instead of 5.8 % WER in our run of FluidAudio's benchmark). Weights under CC BY 4.0 ([model page](https://huggingface.co/moondream/parakeet-ultra)). Macs with Parakeet v3 from an earlier version switch to Ultra in the background.

## Cohere Transcribe 2 Nano

[Cohere Transcribe 2.0 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) by Cohere Labs via FluidAudio's Cohere pipeline (beta in FluidAudio), Apple silicon only, about 585 MB ([Core ML build by FluidInference](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml), `q8/`: INT8 encoder, FP16 decoder, plus the word timestamp files FluidAudio downloads with them, pinned to one revision of the repository). 14 languages: English, French, German, Spanish, Italian, Portuguese, Dutch, Polish, Greek, Arabic, Japanese, Chinese, Vietnamese and Korean. With "Automatisch erkennen", or when the chosen language is not one of the 14, the model detects the language itself; the settings then say so. Weights under the Apache License 2.0.

- Dictations and audio files use text only. If the decoder hits its token limit on audio longer than 35 seconds, Blitztext retries once in shorter chunks. A recording of up to 35 seconds that hits the limit is not retried and ends with an error, as does a retry that is still incomplete.
- Meetings and live notes default to Parakeet. Choosing Cohere under **Meeting** (beta) enables word timestamps for speaker assignment. These timings have not been validated for German. If timing data is incomplete, the meeting recording is kept so you can switch to Parakeet and try again.
- The app downloads into `~/Library/Application Support/Blitztext/models/cohere/download/` first and moves the folder into place (`cohere/cohere-transcribe-2.0-nano/q8/`) once every file is complete and comes from the pinned revision. After a pin change in a later version, the old copy no longer counts as installed: reinstall Cohere to use it again. An interrupted download continues on the next try.
- In our run of FluidAudio's German FLEURS benchmark (the same 350 samples, Apple M5 Max) Nano and Parakeet Ultra have a similar mean word error rate: 4.81 against 4.88 % WER, a difference within the noise. Nano makes more character errors (1.86 against 1.34 % CER), mostly in names and in words written together or apart. Ultra is about 2.7 times faster (226x against 84x real time, a rough figure: the two benchmarks time slightly different steps). The time to text for short dictations has not been measured yet.

## Whisper Models

WhisperKit Core ML models (about 100 languages, language detection), installed from the app or manually into `~/Library/Application Support/Blitztext/models/whisperkit/`:

- [openai_whisper-small_216MB](https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/openai_whisper-small_216MB)
- Whisper Large v3 Turbo, in one of two builds with the same weights: the streaming build on M2 and newer, the plain build on M1 and Intel Macs:
  - [openai_whisper-large-v3-v20240930_626MB](https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/openai_whisper-large-v3-v20240930_626MB)
  - [openai_whisper-large-v3-v20240930_turbo_632MB](https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/openai_whisper-large-v3-v20240930_turbo_632MB)

The app detects installed model folders that contain `AudioEncoder.mlmodelc`, `MelSpectrogram.mlmodelc`, and `TextDecoder.mlmodelc`.

## Install From The App

Open **Settings > Modelle > Spracherkennung**, choose a model and load it. The selected model is used by every mode; the writing modes then rewrite the text with Apple Intelligence or your own model provider.

## Optional Manual Install

If you prefer the CLI path, install the Hugging Face CLI so the `hf` command is available:

```bash
python3 -m pip install --upgrade "huggingface_hub[cli]"
```

Create the local model cache:

```bash
mkdir -p "$HOME/Library/Application Support/Blitztext/models/whisperkit"
```

Download the recommended first model:

```bash
hf download argmaxinc/whisperkit-coreml \
  --include 'openai_whisper-small_216MB/*' \
  --local-dir "$HOME/Library/Application Support/Blitztext/models/whisperkit" \
  --max-workers 4
```

Expected folder layout:

```text
~/Library/Application Support/Blitztext/models/whisperkit/
  openai_whisper-small_216MB/
    AudioEncoder.mlmodelc/
    MelSpectrogram.mlmodelc/
    TextDecoder.mlmodelc/
```

If the folder is nested differently, the app will not detect the model.

## Notes

- First use can be slower because the model has to load and prewarm. After a macOS update, macOS prepares the model for the Neural Engine again, which can take a few minutes once.
- Audio never leaves the Mac. The writing modes rewrite locally with Apple Intelligence, or with your own model provider if you add one.
- Models are downloaded on demand so the repository and app package stay small and auditable.
