# JustSpeak — Full Audit: Error Root Cause, Dictation & Text Models, and Processing Modes

## 1. Why the Error Happened (`"The model is not ... at URL: file:///.../FluidAudio/Models/..."`)

### What Happened on Your Mac
- Your active settings had `"selectedLocalModelID": "cohere-transcribe-2"` (Cohere Transcribe 2 FP16).
- On disk, `~/Library/Application Support/FluidAudio/Models/cohere-transcribe-2.0/f16/cohere_encoder_v3.mlmodelc` only contained `analytics/` and `weights/` — missing `coremldata.bin`, `model.mil`, `metadata.json`, and `vocab.json` (an interrupted download).
- **Two bugs turned that partial folder into a crash:**
  1. `LocalModelManager.isDownloaded(_:)` in [LocalModelCatalog.swift](file:///Users/samadrito/software/justspeak/Core/Sources/JustSpeakCore/Speech/LocalModelCatalog.swift) only checked whether any non-hidden file/subfolder existed inside `cohere-transcribe-2.0/f16`, so it falsely reported **"Downloaded"** for an incomplete bundle.
  2. `CohereSpeechEngine.ensureLoaded()` in [ExtraLocalEngines.swift](file:///Users/samadrito/software/justspeak/Core/Sources/JustSpeakCore/Speech/ExtraLocalEngines.swift) only checked `FileManager.default.fileExists(atPath: dir.path)`, skipped downloading, and handed the incomplete `.mlmodelc` straight to Core ML — which threw `"The model is not valid at URL: ..."`.
  3. `"cohere-transcribe-2"` also showed `"1.3 GB"` in UI, whereas FluidAudio's FP16 Cohere Transcribe 2 encoder is **3.7 GB** (`CohereAsrConfig.swift`).

### Fixes Applied
- `LocalModelManager.isDownloaded(_:)` now validates every required `.mlmodelc` bundle (`coremldata.bin` present) and required tokenizer/vocab file via `ModelNames.getRequiredModelNames`.
- Partial/interrupted caches are detected (`LocalModelManager.hasPartialFiles(_:)`) and surfaced in UI with **Incomplete download**, **Re-download**, and one-click **Delete** (plus automatic cleanup before starting a fresh download).
- `CohereSpeechEngine.ensureLoaded()` now uses FluidAudio's `ModelHub.loadWithRecovery(...)` so corrupt/incomplete folders automatically self-heal instead of crashing.
- Updated `cohere-transcribe-2` size label to `3.7 GB`.

---

## 2. Default Local Dictation Models (When Using On-Device Only)

| Role | Model ID | Name | Size | Behavior |
|---|---|---|---|---|
| **Default English / General** | `parakeet-v3` (`LocalModelCatalog.defaultModelID`) | **Parakeet TDT 0.6B v3** | 496 MB | Used by `Auto` for English, or whenever no explicit model is overridden. Auto-downloads on first use if online. |
| **Recommended Fast Multilingual** | `cohere-transcribe-2-nano` | **Cohere Transcribe 2 Nano** | 457 MB | Marked `Recommended` in the Local Models list (14 languages, INT8 quantized). Must be downloaded explicitly (unless selected). |
| **Default Offline Hinglish / Benglish** | `whisper-large-v3-turbo` (`LocalModelCatalog.defaultMultilingualIndicID`) | **Whisper Large v3 Turbo** | 1.5 GB | Used automatically when `Language` is Hinglish/Benglish and Local-only mode is active (or no cloud STT key is set). |
| **Zero-Download Built-in Fallback** | `apple-speech-analyzer` | **Apple Speech Analyzer** | Built-in (macOS 26+) | Uses Apple's system `SpeechTranscriber` on-device without Hugging Face downloads. |

---

## 3. Audit of All Dictation & Text Models (Live vs. Hardcoded vs. Actually Useful)

### A. Local Dictation Models ([LocalModelCatalog.swift](file:///Users/samadrito/software/justspeak/Core/Sources/JustSpeakCore/Speech/LocalModelCatalog.swift))
The **list of 31 models** in `LocalModelCatalog.all` is hardcoded/curated in Swift, while every download fetches real weights from Hugging Face (FluidAudio / WhisperKit) or uses macOS 26's built-in `SpeechAnalyzer`:
- **Actually most useful (keep these top of mind):**
  - `cohere-transcribe-2-nano` (457 MB) — best speed + accuracy balance across 14 languages.
  - `parakeet-v3` (496 MB) / `parakeet-v2` (496 MB, English-only) — very fast ANE execution, supports custom dictionary vocabulary boosting.
  - `whisper-large-v3-turbo` (1.5 GB) / `whisper-large-v3-turbo-q` (632 MB) / `whisper-small` (465 MB) — **only local models supporting Hindi & Bengali** (Hinglish/Benglish).
  - `apple-speech-analyzer` — built-in zero-download fallback on macOS 26+.
- **Specialized / Niche (real weights, mostly redundant unless wanted):**
  - `cohere-transcribe-2` (3.7 GB FP16) — very large download for marginal accuracy gain over Nano.
  - `parakeet-ultra` (632 MB), `parakeet-redux` (220 MB), `bark-3` (436 MB), `bark-3-clean` (410 MB), `phonon-2` (358 MB), `phonon-2.5` (360 MB), `parakeet-unified-0.6b` (1.2 GB), `nemotron-unified-0.6b` (665 MB), `nemotron-3.5-transcribe-lite` (1.3 GB), `canary-1b-v2` (900 MB), `sensevoice-small` (230 MB), `parakeet-eou-120m` (85 MB), `parakeet-tdt-ctc-110m` (110 MB), `parakeet-ja` (490 MB, Japanese-only).
  - Extra WhisperKit sizes (`distil-whisper-large-v3*`, `whisper-large-v3`, `whisper-large-v3-q`, `whisper-large-v2`, `whisper-small-en`, `whisper-base`, `whisper-tiny`, `whisper-tiny-en`).

### B. Cloud Dictation (Speech-to-Text) Models ([APIKeyDetector.swift](file:///Users/samadrito/software/justspeak/Core/Sources/JustSpeakCore/Store/APIKeyDetector.swift), [EngineRouter.swift](file:///Users/samadrito/software/justspeak/Core/Sources/JustSpeakCore/Speech/EngineRouter.swift))

Hardcoded fallback model lists (`defaultModels`, `defaultSpeechModels`, `SonioxEngine.defaultModel`, `SarvamEngine.defaultModel`) and hardcoded `"gpt-4o-mini"` defaults have been removed:

| Provider | Live API Model Fetch? | Behavior Offline / When Provider Has No Listing API | Live Engine Status |
|---|---|---|---|
| **OpenAI** | **Yes** (`GET /v1/models`, filters `whisper`/`transcribe`) | Returns empty list + prompts to tap Refresh or enter any model ID manually | Live (`OpenAICompatibleSTTEngine`, `POST /audio/transcriptions`) |
| **Groq** | **Yes** (`GET /openai/v1/models`, filters `whisper`/`transcribe`) | Returns empty list + prompts to tap Refresh or enter any model ID manually | Live (`OpenAICompatibleSTTEngine`, `POST /audio/transcriptions`) |
| **Soniox** | **Yes** (`GET /v1/models`, filters `*rt*` real-time models) | Returns empty list + manual model ID entry (no hardcoded `stt-rt-v6` fallback) | Live WebSocket (`wss://stt-rt.soniox.com/transcribe-websocket`) |
| **Sarvam AI** | **No** (no `/models` endpoint; auth probed via `POST /speech-to-text`) | Empty list + inline manual model ID input (`DetectedKeyCard`) | Live WebSocket (`wss://api.sarvam.ai/speech-to-text-realtime/ws`) |

### C. AI Text Cleanup / Processing Models ([AIChat.swift](file:///Users/samadrito/software/justspeak/Core/Sources/JustSpeakCore/Text/AIChat.swift), [APIKeyDetector.swift](file:///Users/samadrito/software/justspeak/Core/Sources/JustSpeakCore/Store/APIKeyDetector.swift))

- **Apple Foundation Models**: Live OS availability check (`SystemLanguageModel.default.availability`).
- **OpenAI, Google Gemini, Groq, OpenRouter, Mistral, Together AI, Custom**: **100% live** `GET /models` discovery (no OpenAI `gpt-` prefix lock and no hardcoded `defaultModels` fallback lists). Every connected card also supports typing any custom model ID manually, and `CloudChatClient.configured` never silently substitutes `"gpt-4o-mini"`.
- **Live WhisperKit Local Catalog**: Uses `WhisperKit.fetchAvailableModels()` + on-disk folder scan + custom WhisperKit variant download box in **AI Models → Local Models**.

---

## 4. Processing Modes Explained & Simplified

### Why It Was Confusing Before
Previously the UI exposed **duplicate, overlapping controls**:
1. **In AI Models → AI Processing**: There was both a `Processing Mode` (`Rules only / On-device AI / Cloud AI`) picker **and** a second `Default Text Model` (`Default (Follow Mode above) / Off / On-device / Cloud`) picker right underneath it.
2. **In General → Speech**: There was both a `Dictation Model` picker **and** a redundant `Engine Fallback` (`Auto / Parakeet / WhisperKit / ...`) picker.

### What Processing Modes Actually Are (Now Unified Into One Setting)
- **Off — Basic rules only** (`rulesOnly`): Zero AI call. Only removes spoken fillers (*um, uh*), expands spoken `"new line"` / `"new paragraph"`, applies your **Word Replacements**, and tidies spacing. Fastest & works offline.
- **Auto — On-Device, else Cloud** (`onDevice` backend + `default` model): Runs **Apple On-Device AI** when Apple Intelligence is enabled; otherwise falls back to your connected Cloud AI model if **Local-only mode** is off.
- **Apple On-Device AI** (`onDevice` explicit): Strictly uses Apple Foundation Models on-device.
- **Specific Cloud Model** (e.g. `Google Gemini · gemini-2.5-flash`, `OpenAI · gpt-4o-mini`): Always uses that exact connected cloud model (requires **Local-only mode** off).
- **Per-Mode Override (Modes tab)**: Any custom **Mode** can override this global choice for its own workflow (e.g., *Banglish Transcription* can force `Gemini 2.5 Flash` + custom prompt while your *Default Mode* stays on `Off`).
