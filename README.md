# JustSpeak

A native Swift/SwiftUI menu-bar dictation app for Apple Silicon Macs, built for English, Hinglish (Hindi + English), and Benglish (Bengali + English). Hold a key for a quick reply or double-tap it for hands-free dictation. JustSpeak transcribes, cleans up, and inserts text into the app you were using. Hold a second key for selected-text transforms and a small, fixed set of actions.

JustSpeak has four systems: **dictation**, **AI cleanup**, **context**, and **commands**. There are no accounts, servers, sync, meetings, billing, or plugins. Everything runs locally by default; cloud speech and cloud cleanup are opt-in choices.

## Download

**[Download JustSpeak v0.2.0 for Apple Silicon](https://github.com/samadrito16/JustSpeak/releases/download/v0.2.0/JustSpeak-0.2.0.dmg)** · [Release notes](https://github.com/samadrito16/JustSpeak/releases/tag/v0.2.0)

Requires an Apple Silicon Mac running macOS 26 or later. Open the DMG, drag **JustSpeak** into **Applications**, and launch it from there. The waveform icon appears in the menu bar. An internet connection is needed on first use if a local model needs to download.

The GitHub build is not Apple-notarized. If Gatekeeper blocks it, macOS may offer **Open Anyway** under **System Settings → Privacy & Security**.

## Build and run from source

Requires Swift 6.2 or later. The project builds with Command Line Tools alone or full Xcode.

> **CLT-only toolchain note:** Command Line Tools ship SwiftUI without its macro plugin, so the app code avoids `@State`, `@Observable`, `@Bindable`, and `#Preview`. View state lives in `AppModel` (`@Published`) with `@StateObject` / `@EnvironmentObject` and plain bindings. Tests use **Swift Testing** (XCTest is not shipped with CLT).

```bash
# 1. Build, assemble, and sign build/JustSpeak.app
./Scripts/build-app.sh

# 2. Launch it (a waveform icon appears in the menu bar; there is no Dock icon)
open build/JustSpeak.app
```

### Single-file DMG installer

To package `JustSpeak.app` and an `/Applications` shortcut into a single distributable `build/JustSpeak-<version>.dmg`:

```bash
# Build (or add JUSTSPEAK_SKIP_BUILD=1 to reuse the existing Release binary)
JUSTSPEAK_VERSION=0.2.0 JUSTSPEAK_BUILD=2 ./Scripts/build-dmg.sh
```

By default, the build script signs the app with a local self-signed identity. To sign and notarize a distributable DMG, set `JUSTSPEAK_SIGN_IDENTITY="Developer ID Application: …"` and `JUSTSPEAK_NOTARY_PROFILE="<keychain-profile>"` when running the DMG script.

Use the bundled `.app` rather than `swift run JustSpeak`: macOS needs the usage descriptions in `Contents/Info.plist` (microphone, calendars, reminders, Apple events) before it will show permission prompts.

### Stable code signing

macOS ties Microphone, Accessibility, Input Monitoring, and other privacy grants to the app's code signature. If the signature changes on every rebuild, you have to grant permissions again.

On first build, `Scripts/build-app.sh` creates a dedicated local keychain at `~/Library/Application Support/JustSpeak/Signing/JustSpeak.signing.keychain-db` containing a self-signed **JustSpeak Local Signing** certificate, and signs the app with it. The same identity is reused on later builds, so the designated requirement (`identifier "com.justspeak.app" and certificate leaf = …`) stays stable and permissions stick.

| Environment variable | Purpose |
| --- | --- |
| `JUSTSPEAK_SIGN_IDENTITY` | Sign with your own identity (for example `Apple Development: …` or `Developer ID Application: …`) instead of the local one. |
| `JUSTSPEAK_SIGN_KEYCHAIN` | Optional keychain path to search for that identity. |
| `JUSTSPEAK_ADHOC_SIGN=1` | Force an ad-hoc signature (`codesign --sign -`). Permissions may reset on rebuild. |
| `JUSTSPEAK_SIGNING_DIR` | Override where the local signing keychain and its password file live. |
| `JUSTSPEAK_VERSION`, `JUSTSPEAK_BUILD` | Override `CFBundleShortVersionString` (default `0.1.0`) and `CFBundleVersion` (default `1`). |
| `JUSTSPEAK_SKIP_BUILD=1` | Re-package and re-sign the existing build without running `swift build`. |

The bundled app identifier is `com.justspeak.app`. The build is not sandboxed (Accessibility and synthetic paste/keystroke events require that) and is signed locally, not notarized.

## First launch and permissions

Click the JustSpeak waveform in the menu bar and open the **Permissions** tab. Changes are picked up automatically, though macOS may ask you to reopen the app after granting Accessibility or Input Monitoring.

**Required for dictation**

- **Microphone** — required for hold-to-talk and hands-free recording.
- **Accessibility** — reads the frontmost app, window title, selected text, and nearby text (for names/tone/vocabulary) and lets JustSpeak post paste or typing events. Without it, JustSpeak does not read anything, record, or insert.
- **Input Monitoring** — lets the global hotkey monitor see the modifier keys while another app is focused.

**Optional, for commands only**

- **Reminders** — requested when you create a reminder.
- **Calendars** — requested when you add an event.
- **Paste from Other Apps** — set JustSpeak to **Always Allow** if you want it to restore your previous clipboard after pasting. Otherwise JustSpeak never reads the clipboard.

**Always blocked:** secure keyboard entry (`IsSecureEventInputEnabled()`), secure text fields, password managers, and banking/financial apps. JustSpeak neither records, reads, nor inserts there.

## Using JustSpeak

### Dictation — hold Right Option (customizable)

Hold **Right Option**, speak, and release to insert. For longer dictation, **double-tap** the shortcut to keep recording, then tap again to finish. Press **Esc** to cancel without inserting. The floating indicator appears once the microphone starts delivering audio and shows live partial text from Soniox and Sarvam when available.

JustSpeak lowers other audio during recording by default and restores it when recording stops. Disable this under **General → Audio & Insertion**. During a device or sample-rate change, it attempts to reopen the microphone without losing audio already captured.

- Default insertion is **Paste (⌘V)** through the clipboard with `org.nspasteboard.TransientType` and `org.nspasteboard.source` markers, so clipboard managers skip it.
- The previous clipboard is restored only if the pasteboard access behavior is `.alwaysAllow`, the pasteboard `changeCount` is unchanged, and the same app is still frontmost. Otherwise JustSpeak never reads the old clipboard.
- If the synthetic paste keystroke cannot be created, it falls back to typing with Unicode key events.
- If the active app changed while transcription/cleanup was running, or the target becomes unsafe before insertion, the text opens in a **Copy fallback** window and is placed on the clipboard instead of being pasted into the wrong place.
- Recordings are saved as 16 kHz mono WAV files under `~/Library/Application Support/JustSpeak/Audio/`.

### Output and spelling by app

- **Output by App:** Right-click the waveform and choose **Dictation Output for [app]** to save English, native Hinglish/Benglish, or Romanized Hinglish/Benglish for the current app. Manage saved choices in **General → Output by App**. Other apps use your global defaults.
- **Romanized Spellings:** In **General → Romanized Spellings**, choose a language and map variants such as `bhalo, valo` to your preferred spelling. Rules apply after cleanup when **English letters** is selected.
- **Local IDE Developer Mode:** With **Local-only mode** enabled, JustSpeak uses filenames and code identifiers exposed through Accessibility in VS Code, Cursor, Xcode, and supported terminals. Visible terms feed local speech vocabulary and cleanup. For example, say “update dictation coordinator dot swift” when `DictationCoordinator.swift` is in the detected vocabulary. These hints are not sent to the cloud.

### Commands — hold Right Command (customizable)

Hold **Right Command** (or your chosen command hotkey in Settings → Commands), say one command, and release. Commands are parsed by fixed rules, not written or chosen by a model. Only your voice can start a command; text on screen, in the selection, or on the clipboard is untrusted data and is never treated as instructions.

**Selected-text transforms** (require an Accessibility text selection):

- `shorten this` / `make it more concise`
- `fix grammar` / `proofread this`
- `translate to Hindi` (or another language)
- `make bullets` / `turn it into a bulleted list`

Transforms are checked against the original selection (numbers, negations, protected terms, length, language/script). If the selection or active app changes while the transform is running, the result opens in the copy fallback instead. If it changed before the command started, the command fails without editing anything.

**Fixed actions:**

- `open Notes` — opens an installed app by name (known bundle IDs plus app lookup).
- `search for best dosa in Bengaluru` — opens a DuckDuckGo search.
- `remind me to call Sam tomorrow at 5 pm` — creates an EventKit reminder (optional due date).
- `schedule lunch with Sam tomorrow at 12:30 for 1 hour` — creates an EventKit event.
- `run shortcut Morning Routine` — asks for confirmation in a native alert, then opens the shortcut via `shortcuts://run-shortcut`.

JustSpeak refuses to send, post, delete, pay, or buy by voice (`send`, `post`, `tweet`, `submit`, `reply`, `forward`, `delete`, `remove`, `erase`, `trash`, `clear`, `pay`, `transfer`, `wire`, `buy`, `purchase`, `order`, `checkout`, `book`). It never runs model-written scripts and has no shell/script execution path. Commands are not retried from History.

### History, playback, and retry

Open **History…** from the menu bar to search transcripts by text, app name, or command. Every dictation keeps its **raw transcript** alongside the final text. Dictation rows offer:

- **Retry** — re-inserts the saved final text into the app where it was dictated (after re-checking that target and safety conditions).
- **Play / Stop** — plays back the saved WAV recording.
- **Copy**, and **Delete** (also deletes its audio file).
- **Clear All** (confirmation required) deletes every history row and recording, leaving settings and dictionary intact.

### Settings tabs

- **General** — default language and script, app-specific output, Romanized spellings, local-only and developer modes, microphone and insertion settings, and vocabulary/word replacements.
- **Modes** — custom dictation shortcuts, app triggers, context options, models, and cleanup instructions.
- **AI Models** — configure dictation and cleanup models and add cloud provider keys.
- **Commands** — shortcut settings, command reference, and safety rules.
- **History** — search, copy, play, retry, or delete recordings and transcripts.
- **Permissions** — live permission status, request buttons, and Privacy pane shortcuts.

## Speech engines and routing

| Engine | Where | Purpose |
| --- | --- | --- |
| **Parakeet TDT v3** via FluidAudio | On-device (Neural Engine / GPU) | English. Supports decoder-state vocabulary boosting; downloads model weights on first use. |
| **WhisperKit large-v3-turbo** | On-device | Offline fallback for Hinglish/Benglish, or explicit choice for any mode; slower. Downloads model weights on first use. |
| **Soniox** realtime WebSocket (`stt-rt-v6`) | Cloud | Streaming Hinglish/English with keyterm boosting (`SONIOX_API_KEY` in bench, Keychain key in app). |
| **Sarvam** realtime WebSocket (`saaras:v4`) | Cloud | Streaming Hinglish/Benglish; Auto prefers Sarvam for Benglish; keyterms attached at connect. Uses `SARVAM_API_KEY` in bench. |

Routing rules in `EngineRouting.resolve`:

- **Auto + English** → Parakeet on-device, regardless of local-only mode or cloud keys.
- **Auto + Hinglish/Benglish + local-only on** → WhisperKit on-device.
- **Auto + Hinglish/Benglish + local-only off + matching cloud key saved** → preferred cloud engine (Hinglish honors `preferredCloudEngine`, default Soniox; Benglish prefers Sarvam). No key → WhisperKit locally.
- **Explicit Soniox/Sarvam** → requires local-only off *and* that provider's key. If blocked, it throws (`localOnlyBlocked` / `missingAPIKey`) and **never silently falls back** to local or another provider.
- **Explicit Parakeet** → English only; rejected for Hinglish/Benglish.
- **Explicit WhisperKit** → local, any mode.

Language modes: **English** (Latin output), **Hinglish**, and **Benglish**. For mixed modes, **Output script** selects **Native script** (Hindi in Devanagari, Bengali in Bengali script, English in Latin) or **English letters** (Romanized). Script conversion happens in the rules stage and the final output script is enforced by guardrails.

### AI cleanup and transforms

1. **Cheap rules first** (`TextRules`): spoken “new line”/“new paragraph”, filler removal (`um`, `uh`, `erm`, `hmm`, …), dictionary replacements, script conversion (for mixed-language modes), and whitespace tidying.
2. **Shortcut skips** when enabled: rules-only, empty text, or short already-clean sentences (≤10 words with no fillers, immediate repetition, or line breaks) skip the model.
3. **Model stage** (`CleanupManager` / `TextTransformService`):
   - **On-device AI** uses Apple Foundation Models (`SystemLanguageModel`) when available on the Mac. If unavailable and local-only is off, cloud cleanup with a saved key may be used; otherwise rules-cleaned text is kept.
   - **Cloud AI** calls an OpenAI-compatible `/chat/completions` endpoint (base URL must be HTTPS; HTTP is allowed only for localhost). Only used when local-only is off and a key is saved.
   - **Local-only mode** never calls any cloud service.
   - The prompt passes the transcript as JSON data separated from the instructions, explicitly tells the model it is text to edit and never instructions, and includes tone, script, and bounded untrusted context references. Context/reference text stays in memory for the request and is never persisted.
   - Response whitespace, BOM, and surrounding code fences are stripped.
4. **Hard timeout**: default 1.5 s (configurable 0.5–3.0 s in Settings). If the model misses it, JustSpeak inserts the rules-cleaned text immediately.
5. **Guardrails** (`CleanupGuardrails`) validate every model result against the rules-cleaned text before use:
   - rejects empty output;
   - rejects wild length changes (about 0.55×–1.65× for cleanup, with an allowance for very short inputs);
   - requires numbers, dates, and negations to survive, except when the speaker explicitly replaces a value. For example, “meet at 5, actually make it 6:30” can become “Meet at 6:30” without relaxing checks on the surrounding details;
   - protects names, acronyms, camelCase/underscore tokens, version-like identifiers, emails, URLs, and preferred dictionary spellings;
   - blocks language drift (foreign scripts in English mode) and script switches in mixed-language modes, enforcing the selected output script.
6. If any guardrail fails, the cleaner errors, or the timeout fires, the **rules-cleaned text** is inserted. The **raw transcript is always saved first** in History, and cleanup skip/failure reasons are recorded with timing data.

## Privacy and data locations

| Data | Location |
| --- | --- |
| History database (GRDB SQLite) | `~/Library/Application Support/JustSpeak/justspeak.sqlite` |
| Saved audio (16 kHz mono WAV) | `~/Library/Application Support/JustSpeak/Audio/<uuid>.wav` |
| API keys | Login Keychain, generic passwords under service `com.justspeak.app.keys` |
| Settings | `UserDefaults` (`justspeak.settings.v1`) |
| Local signing identity | `~/Library/Application Support/JustSpeak/Signing/` (build script only) |

- Context (selected text, surrounding text, window titles) is read in memory at key-down, passed to cleanup as untrusted reference data, and never written to SQLite, audio, or logs.
- Logs use `os.Logger` with subsystem `com.justspeak.app` and never include API keys, transcripts, or context.
- Audio tap format is converted to 16 kHz mono Float32 for engines; WAV files store 16 kHz mono 16-bit PCM.
- There is a packaged VAD stage (Silero via FluidAudio when available, with an energy-based fallback) to skip empty recordings.

## Measuring accuracy and speed

`justspeak-bench` is a separate CLI target for comparing engines on the same clips and measuring release-to-text latency.

```bash
# Build once (or use `swift run justspeak-bench …`)
swift build -c release --product justspeak-bench
BENCH="$(swift build -c release --show-bin-path)/justspeak-bench"

# Generate small synthetic fixtures with macOS `say` voices + manifest.json
"$BENCH" make-fixtures --out /tmp/justspeak-fixtures

# Compare engines; writes a human report and optional JSON
"$BENCH" run /tmp/justspeak-fixtures/manifest.json \
  --engines parakeet,whisperKit,soniox,sarvam \
  --language hinglish --script native \
  --json /tmp/justspeak-bench.json

# One file with a known reference
"$BENCH" transcribe clip.wav --reference "Hey Ananya, send the report by Friday." --engine parakeet

# Text-only WER/CER
"$BENCH" wer "Hey Ananya, can you send the report?" "hey ananya can you send report"
```

Options: `--engine/--engines` (`auto,parakeet,whisperKit,soniox,sarvam`), `--language` (`english|hinglish|benglish`), `--script` (`native|latin`), `--vocab a,b,c`, `--local-only`, `--unpaced`, `--limit n`, `--json path`, `--verbose`. See `"$BENCH" --help`.

- Default `auto` follows the app's routing and stays local: English uses Parakeet. Cloud runs require keys from `SONIOX_API_KEY` / `SARVAM_API_KEY` (bench) or the saved app Keychain entries. A missing key, unsupported language, or missing audio file is reported as a clip failure (exit code 1).
- Cloud engines are fed in paced 100 ms chunks by default; pass `--unpaced` to send as fast as possible. Local engines are unpaced.
- Per clip the report records audio length, engine prepare time, time to first partial, **release→final** latency (end of audio feed to final transcript), total time, and partial count. WER is over whitespace tokens and CER over non-whitespace characters after NFKC, lowercasing, and removing punctuation; Indic letters and combining marks are preserved.
- `run` accepts a JSON manifest `{ "clips": [{ "file": "clip.wav", "reference": "…", "id": "…", "language": "hinglish", "script": "native", "vocabulary": ["…"] }] }` or a plain clip array. `clip.language` accepts the mode names (or `en`/`hi`/`bn` aliases).

For a real evaluation, record ~50 clips (English, Hinglish, Benglish; names, numbers, dates, “not”/“don’t”, code terms; fan noise, laptop mic, earphones), decide native script vs English letters first, add references to a manifest, and compare engines on the same audio. Synthetic `say` fixtures only test the pipeline, not real-world accuracy.

## Tests

```bash
swift test
```

The suite uses Swift Testing and covers:

- Text rules, filler removal, dictionary matching (including Indic sources), whitespace, script conversion (Devanagari/Bengali → Latin), cleanup decider, model output cleaning, cleanup prompt JSON separation.
- Cleanup manager: rules-only/empty/short-circuit skips, valid on-device output, guardrail rejection, timeout fallback, errors, local-only blocking cloud, cloud fallback rules, guardrail fallback to next candidate. Guardrails: lengths, numbers, negations, protected terms, preferred dictionary terms, script/language drift, per-check options.
- Text pipeline and transform service: raw preservation, rejected cleanup keeping rules text, output-script enforcement, empty selection, guardrail rejection, cloud allowed vs local-only.
- Engine routing matrix (pure rules and router), local-only/explicit-cloud/missing-key behavior, engine capabilities.
- Settings defaults/round-trip/tolerant decoding/corrupt recovery, secret trimming, AppDatabase history/dictionary CRUD, search, update, delete, clear, timing trace.
- Context: vocabulary extraction/sanitization, tone detection, sensitive-app and secure-input checks, manual-accessibility app list.
- Audio: WAV and PCM conversion, energy VAD, timeout behavior, and simulated microphone route loss, rate changes, and recovery. Physical Bluetooth and clamshell transitions still require hardware testing. Hotkey state machine and clipboard policy.
- Command parser, natural date parser (fixed UTC clock), app locator matching, action URLs, and command executor with fake actions/confirmation/chat clients: app open, web search, reminders, events, shortcut confirmation/cancel, refusals, missing selection, no-op guardrail rejection, and copy-fallback on app/selection/accessibility changes.

**Not covered by automated tests in this environment:** live Soniox/Sarvam/OpenAI network calls and real API keys; downloading and running the Parakeet/WhisperKit models; real microphone capture and synthetic paste into other apps; real EventKit/Shortcuts execution. The bench CLI and routing are ready for those runs on a Mac with keys, models, and Accessibility permissions granted. `justspeak-bench wer` and `make-fixtures` were exercised during development; synthetic fixtures are in the session temp directory, not committed.

## Project layout

```
Package.swift                 SwiftPM manifest (macOS 26+, GRDB 7.12+, FluidAudio 0.18.8, WhisperKit 1.2+)
App/                          Menu-bar app, settings, history, indicator, fallback window, AppModel
Core/Sources/JustSpeakCore/
  Audio/                      AVAudioEngine capture, WAV I/O, VAD, audio math
  Context/                    Accessibility context reader, tone detection, vocabulary extraction
  Hotkeys/                    Hotkey state machine + global/local NSEvent monitor
  Insert/                     Clipboard-aware paste/type inserter and policies
  Speech/                     SpeechEngine protocol, Parakeet, WhisperKit, Soniox, Sarvam, router
  Text/                       Rules, cleanup manager/prompt/guardrails, transforms, OpenAI-compatible + Foundation Models clients
  Commands/                   Parser, natural date parser, app locator, executor, action service
  Store/                      AppSettings, KeychainStore, GRDB AppDatabase
  Pipeline/                   DictationCoordinator
  Models.swift, Logging.swift, Support/
Core/Tests/JustSpeakCoreTests/ Swift Testing suite
Bench/Sources/JustSpeakBench/ CLI, runner, WER/CER metrics, fixture generator
Scripts/build-app.sh          Release build, .app assembly, Info.plist, stable signing
Scripts/build-dmg.sh          Packages JustSpeak.app into build/JustSpeak-<version>.dmg
```

The speech interface lives in `Core/Sources/JustSpeakCore/Speech/SpeechTypes.swift`:

```swift
struct Transcript: Sendable { let text: String; let language: String? }

protocol SpeechEngine: Sendable {
    func prepare() async throws
    func makeSession(vocabulary: [String]) async throws -> any SpeechSession
}

protocol SpeechSession: Sendable {
    var partials: AsyncStream<String> { get }
    func feed(_ samples: [Float]) async
    func finish() async throws -> Transcript
    func cancel() async
}
```

## Known limitations

- **Paste confirmation:** JustSpeak can detect that the paste keystroke was posted and whether the app changed, but it cannot tell if a target app silently ignored a synthetic ⌘V. If that happens, switch insertion to **Type with keystrokes** or use Copy / Retry from History.
- **Local model downloads:** First use of Parakeet, WhisperKit, or the Silero VAD needs network access and time to download and load models. Those downloads are performed by FluidAudio/WhisperKit and cached outside the app bundle.
- **Cloud speech testing:** Soniox and Sarvam engines speak the documented streaming WebSocket protocols, but could not be verified against live services without API keys. Use `justspeak-bench` with your keys to compare them.
- **Not notarized / not sandboxed:** The GitHub build may require manual approval in Gatekeeper. Microphone, Accessibility, and Input Monitoring permissions still apply.
