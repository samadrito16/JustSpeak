import AppKit
import Foundation

/// What the menu bar icon and (when visible) the floating indicator show.
public enum CoordinatorState: Equatable, Sendable {
    case idle
    case starting(HotkeyMode)
    case listening(HotkeyMode)
    case processing(HotkeyMode)
    case success(String)
    case fallback(String)
    case noSpeech
    case error(String)

    public var isActive: Bool {
        switch self {
        case .starting, .listening, .processing: return true
        default: return false
        }
    }

    public var isTransient: Bool {
        switch self {
        case .success, .fallback, .noSpeech, .error: return true
        default: return false
        }
    }

    /// The indicator appears only while listening or processing; starting is intentionally hidden
    /// until the first audio buffer arrives.
    public var showsIndicator: Bool {
        switch self {
        case .listening, .processing, .success, .fallback, .noSpeech, .error: return true
        case .idle, .starting: return false
        }
    }

    public var mode: HotkeyMode? {
        switch self {
        case .starting(let mode), .listening(let mode), .processing(let mode): return mode
        default: return nil
        }
    }
}

/// Orchestrates the whole flow for one hold-to-talk utterance: capture context and audio at key-down,
/// finish speech on key-up, apply VAD, cleanup, and insertion (or execute a command), write history,
/// and keep the UI state machine in sync. Main-actor bound because AppKit, AVAudioEngine taps, and UI
/// callbacks all live there.
@MainActor
public final class DictationCoordinator {
    public var onStateChange: ((CoordinatorState) -> Void)?
    public var onHistoryChanged: (() -> Void)?
    /// Called when text should be shown in the copy fallback window (title, text). The text is also
    /// placed on the clipboard with the transient marker.
    public var onFallback: ((_ title: String, _ text: String) -> Void)?
    /// Reports which speech engine handled the current/last utterance (for the menu and indicator).
    public var onEngineResolved: ((RoutingDecision) -> Void)?
    public var onPartialTranscript: ((String) -> Void)?

    public let audio: AudioCapture
    public let router: EngineRouter
    public let database: AppDatabase
    public let inserter: TextInserter
    public let pipeline: TextPipeline
    public let vadGate: VoiceActivityGate
    public let executor: CommandExecutor

    public private(set) var state: CoordinatorState = .idle {
        didSet {
            if state != oldValue { onStateChange?(state) }
        }
    }

    public private(set) var settings: AppSettings

    // MARK: Active utterance

    private var activeID: UUID?
    private var processingID: UUID?
    private var activeMode: HotkeyMode?
    private var activeDictationMode: DictationMode?
    private var activeOutput: (language: LanguageMode, script: OutputScript)?
    private var activeStartedAt: Date?
    private var activeKeyUpAt: Date?
    private var activeFirstAudioAt: Date?
    private var activeContext: FocusContext?
    private var contextTask: Task<FocusContext, Never>?
    private var activeDecision: RoutingDecision?

    private var streamContinuation: AsyncStream<[Float]>.Continuation?
    private var streamFinished = true
    private var samples: [Float] = []
    private var speechTask: Task<Transcript, Error>?
    private var activeSession: (any SpeechSession)?
    private var partialTask: Task<Void, Never>?
    private var pendingReleaseTask: Task<Void, Never>?
    private var handsFree = false

    private struct BlockedContextError: Error {
        let reason: String
    }

    public init(
        database: AppDatabase,
        secrets: any SecretStore,
        settings: AppSettings,
        audio: AudioCapture? = nil,
        inserter: TextInserter? = nil,
        vadGate: VoiceActivityGate? = nil,
        cleanupManager: CleanupManager? = nil,
        transformService: TextTransformService? = nil,
        actionService: (any CommandActionService)? = nil
    ) {
        self.database = database
        self.settings = settings
        let capture = audio ?? AudioCapture()
        let textInserter = inserter ?? TextInserter()
        let gate = vadGate ?? VoiceActivityGate()
        self.audio = capture
        self.inserter = textInserter
        self.vadGate = gate
        self.router = EngineRouter(secrets: secrets)
        let manager = cleanupManager ?? CleanupManager(secrets: secrets)
        self.pipeline = TextPipeline(cleanupManager: manager)
        let transforms = transformService ?? TextTransformService(secrets: secrets)
        self.executor = CommandExecutor(
            transformService: transforms,
            inserter: textInserter,
            actions: actionService
        )

        self.audio.onSamples = { [weak self] samples in
            self?.handleAudioSamples(samples)
        }
        self.audio.onError = { [weak self] message in
            Log.audio.error("Audio capture error: \(message, privacy: .public)")
            self?.handleAudioFailure(message)
        }
    }

    // MARK: Settings & warm-up

    public func updateSettings(_ newSettings: AppSettings) {
        let old = settings
        settings = newSettings
        if old.engineSelection != newSettings.engineSelection
            || old.selectedLocalModelID != newSettings.selectedLocalModelID
            || old.globalDictationModel != newSettings.globalDictationModel
            || old.languageMode != newSettings.languageMode
            || old.outputScript != newSettings.outputScript
            || old.localOnly != newSettings.localOnly
            || old.preferredCloudEngine != newSettings.preferredCloudEngine {
            let routeSettings = newSettings
            Task { [weak self] in
                await self?.router.warmUp(settings: routeSettings)
            }
        }
    }

    /// Warms models and VAD in the background. Never blocks the UI and never throws.
    public func warmUp() {
        let current = settings
        let vad = vadGate
        Task.detached(priority: .utility) {
            await vad.prepareSilero()
        }
        Task { [weak self] in
            await self?.router.warmUp(settings: current)
        }
    }

    public func shutdown() {
        cancelActiveSilently()
        audio.shutdown()
    }

    public func clearTransientState() {
        guard activeID == nil, processingID == nil, state.isTransient else { return }
        state = .idle
    }

    /// Whether the active (or default) dictation mode will attempt AI text cleanup or custom prompting.
    public var currentModeUsesAICleanup: Bool {
        let mode = activeDictationMode ?? settings.activeMode
        if mode.hasCustomInstructions { return true }
        if mode.textHandling.cleanupMode == .disabled { return false }
        let choice = mode.textModel == .default ? settings.globalTextModel : mode.textModel
        switch choice {
        case .off:
            return false
        case .onDevice, .cloud:
            return true
        case .default:
            return settings.cleanupBackend != .rulesOnly
        }
    }

    // MARK: Hotkey entry points

    public func handleKeyDown(mode: HotkeyMode, modeID: UUID? = nil) {
        if activeID != nil, processingID == nil, activeMode == mode,
           modeID == nil || activeDictationMode?.id == modeID {
            if pendingReleaseTask != nil {
                pendingReleaseTask?.cancel()
                pendingReleaseTask = nil
                handsFree = true
                onPartialTranscript?("")
                return
            }
            if handsFree {
                finishRecording(mode: mode)
                return
            }
        }
        guard activeID == nil, processingID == nil else {
            Log.app.info("Ignoring key-down; an utterance is already in progress")
            return
        }

        let safety = ContextReader.captureSafetySnapshot()
        if let reason = safety.blockReason {
            Log.context.info("Dictation blocked: \(reason, privacy: .public)")
            state = .error(reason)
            return
        }

        let id = UUID()
        let now = Date()
        let currentSettings = mode == .dictation
            ? settings.resolvingDictationOutput(for: safety.bundleID)
            : settings
        let resolvedDictationMode = (mode == .dictation)
            ? currentSettings.resolvedMode(explicitModeID: modeID, frontmostBundleID: safety.bundleID)
            : DictationMode.makeDefault(shortcut: currentSettings.dictationHotkey)
        let contextOptions = (mode == .dictation) ? resolvedDictationMode.contextSettings : ModeContextSettings()
        let modelOverride: DictationModelChoice? = (mode == .dictation && resolvedDictationMode.dictationModel != .auto)
            ? resolvedDictationMode.dictationModel
            : nil
        let dictionary = (try? database.fetchDictionary()) ?? []

        // Read window title, selection, and mode-enabled context off-main concurrently while audio starts.
        let includeDeveloperVocabulary = mode == .dictation && currentSettings.localOnly && currentSettings.localDeveloperMode
        let contextTask = Task.detached(priority: .userInitiated) {
            ContextReader.captureDetails(
                from: safety, options: contextOptions, includeDeveloperVocabulary: includeDeveloperVocabulary
            )
        }

        activeID = id
        activeMode = mode
        activeDictationMode = resolvedDictationMode
        activeOutput = (currentSettings.languageMode, currentSettings.outputScript)
        activeStartedAt = now
        activeKeyUpAt = nil
        activeFirstAudioAt = nil
        activeContext = nil
        self.contextTask = contextTask
        activeDecision = nil
        activeSession = nil
        samples = []
        samples.reserveCapacity(16000 * 20)
        streamFinished = false

        var continuation: AsyncStream<[Float]>.Continuation!
        let stream = AsyncStream<[Float]>(bufferingPolicy: .unbounded) { continuation = $0 }
        streamContinuation = continuation

        let router = self.router
        let speechTask = Task<Transcript, Error> { @MainActor [weak self] in
            let resolvedContext = await contextTask.value
            if let reason = resolvedContext.blockReason {
                self?.abortBlockedUtterance(id: id, reason: reason)
                throw BlockedContextError(reason: reason)
            }
            self?.storeContext(resolvedContext, for: id)
            let vocabulary = VocabularyExtractor.extract(
                dictionary: dictionary,
                selectedText: resolvedContext.selectedText,
                surroundingText: resolvedContext.surroundingText,
                extras: resolvedContext.developerTerms
            )
            let routed = try await router.makeSession(
                settings: currentSettings,
                vocabulary: vocabulary,
                override: modelOverride
            )
            let accepted = await self?.registerSession(routed, for: id) ?? false
            guard accepted else {
                await routed.session.cancel()
                throw CancellationError()
            }
            if Task.isCancelled {
                await routed.session.cancel()
                throw CancellationError()
            }
            for await chunk in stream {
                if Task.isCancelled { break }
                await routed.session.feed(chunk)
            }
            if Task.isCancelled {
                await routed.session.cancel()
                throw CancellationError()
            }
            return try await routed.session.finish()
        }
        self.speechTask = speechTask

        state = .starting(mode)

        do {
            try audio.start(
                preferBuiltIn: currentSettings.microphonePreference == .builtInPreferred,
                duckOtherAudio: currentSettings.duckOtherAudio
            )
        } catch {
            Log.audio.error("Microphone start failed: \(error.localizedDescription, privacy: .public)")
            cancelActiveSilently()
            state = .error(error.localizedDescription)
        }
    }

    public func handleKeyUp(mode: HotkeyMode) {
        guard let id = activeID, processingID == nil, activeMode == mode, activeKeyUpAt == nil else { return }
        if handsFree { return }
        // Only a short dictation tap can be the first half of a double-tap.
        // A normal hold or command ends immediately so playback can resume.
        guard mode == .dictation, let startedAt = activeStartedAt,
              Date().timeIntervalSince(startedAt) <= 0.25 else {
            finishRecording(mode: mode)
            return
        }
        pendingReleaseTask?.cancel()
        pendingReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 330_000_000)
            guard !Task.isCancelled, let self, self.activeID == id else { return }
            self.pendingReleaseTask = nil
            self.finishRecording(mode: mode)
        }
    }

    private func finishRecording(mode: HotkeyMode) {
        guard let id = activeID, processingID == nil, activeMode == mode, activeKeyUpAt == nil else { return }
        pendingReleaseTask?.cancel()
        pendingReleaseTask = nil
        handsFree = false
        let keyUpAt = Date()
        activeKeyUpAt = keyUpAt
        audio.stop(keepWarmSeconds: settings.keepMicWarmSeconds)

        streamFinished = true
        streamContinuation?.finish()
        streamContinuation = nil

        processingID = id
        state = .processing(mode)

        guard let startedAt = activeStartedAt,
              let resolvedContextTask = contextTask,
              let output = activeOutput,
              let task = speechTask else {
            clearProcessing(id)
            state = .error("JustSpeak lost track of that recording. Please try again.")
            return
        }
        let cachedContext = activeContext
        let firstAudioAt = activeFirstAudioAt
        let recorded = samples
        let resolvedDictationMode = activeDictationMode ?? settings.activeMode

        Task { @MainActor [weak self] in
            let context: FocusContext
            if let cachedContext {
                context = cachedContext
            } else {
                context = await resolvedContextTask.value
            }
            await self?.completeUtterance(
                id: id,
                mode: mode,
                dictationMode: resolvedDictationMode,
                output: output,
                startedAt: startedAt,
                keyUpAt: keyUpAt,
                firstAudioAt: firstAudioAt,
                context: context,
                samples: recorded,
                speechTask: task
            )
        }
    }

    public func handleKeyUp(modeID: UUID) {
        guard activeMode == .dictation, activeDictationMode?.id == modeID else { return }
        handleKeyUp(mode: .dictation)
    }

    public func handleCancel(mode: HotkeyMode) {
        guard activeID != nil, processingID == nil, activeMode == mode else { return }
        Log.app.info("Utterance cancelled by another key")
        pendingReleaseTask?.cancel()
        pendingReleaseTask = nil
        cancelActiveSilently()
        state = .idle
    }

    public func handleEscape() {
        guard activeID != nil, processingID == nil else { return }
        Log.app.info("Utterance cancelled with Escape")
        pendingReleaseTask?.cancel()
        pendingReleaseTask = nil
        cancelActiveSilently()
        state = .idle
    }

    public func handleCancel(modeID: UUID) {
        guard activeMode == .dictation, activeDictationMode?.id == modeID else { return }
        handleCancel(mode: .dictation)
    }

    // MARK: Audio callbacks

    private func handleAudioSamples(_ newSamples: [Float]) {
        guard activeID != nil, !streamFinished, !newSamples.isEmpty else { return }
        if activeFirstAudioAt == nil {
            activeFirstAudioAt = Date()
            if activeKeyUpAt == nil, let mode = activeMode, state == .starting(mode) {
                state = .listening(mode)
            }
        }
        samples.append(contentsOf: newSamples)
        streamContinuation?.yield(newSamples)
    }

    private func handleAudioFailure(_ message: String) {
        guard activeID != nil, processingID == nil else { return }
        cancelActiveSilently()
        state = .error(message)
    }

    // MARK: Session registration

    private func storeContext(_ context: FocusContext, for id: UUID) {
        guard activeID == id || processingID == id else { return }
        activeContext = context
    }

    private func abortBlockedUtterance(id: UUID, reason: String) {
        guard activeID == id, processingID == nil else { return }
        Log.context.info("Dictation blocked after context check: \(reason, privacy: .public)")
        cancelActiveSilently()
        state = .error(reason)
    }

    private func registerSession(_ routed: RoutedSpeechSession, for id: UUID) async -> Bool {
        guard activeID == id || processingID == id else {
            return false
        }
        activeSession = routed.session
        activeDecision = routed.decision
        onEngineResolved?(routed.decision)
        partialTask?.cancel()
        partialTask = Task { @MainActor [weak self] in
            for await text in routed.session.partials {
                guard !Task.isCancelled, self?.activeID == id || self?.processingID == id else { break }
                self?.onPartialTranscript?(text)
            }
        }
        return true
    }

    private func cancelActiveSilently() {
        pendingReleaseTask?.cancel()
        pendingReleaseTask = nil
        partialTask?.cancel()
        partialTask = nil
        handsFree = false
        let id = activeID
        audio.stop(keepWarmSeconds: 0)
        streamFinished = true
        streamContinuation?.finish()
        streamContinuation = nil
        contextTask?.cancel()
        speechTask?.cancel()
        let session = activeSession
        Task {
            await session?.cancel()
        }
        activeID = nil
        if processingID == id { processingID = nil }
        activeMode = nil
        activeDictationMode = nil
        activeOutput = nil
        activeStartedAt = nil
        activeKeyUpAt = nil
        activeFirstAudioAt = nil
        activeContext = nil
        contextTask = nil
        activeDecision = nil
        activeSession = nil
        speechTask = nil
        streamContinuation = nil
        samples = []
    }

    private func clearProcessing(_ id: UUID) {
        guard processingID == id else { return }
        processingID = nil
        partialTask?.cancel()
        partialTask = nil
        onPartialTranscript?("")
        activeID = nil
        activeMode = nil
        activeDictationMode = nil
        activeOutput = nil
        activeStartedAt = nil
        activeKeyUpAt = nil
        activeFirstAudioAt = nil
        activeContext = nil
        contextTask = nil
        activeDecision = nil
        activeSession = nil
        speechTask = nil
        streamContinuation = nil
        samples = []
        if state.isActive { state = .idle }
    }

    // MARK: Completion

    private func completeUtterance(
        id: UUID,
        mode: HotkeyMode,
        dictationMode: DictationMode,
        output: (language: LanguageMode, script: OutputScript),
        startedAt: Date,
        keyUpAt: Date,
        firstAudioAt: Date?,
        context: FocusContext,
        samples: [Float],
        speechTask: Task<Transcript, Error>
    ) async {
        // Keep the starting app's output choice throughout the utterance, but use
        // current settings for decisions such as whether cloud processing is allowed.
        func utteranceSettings() -> AppSettings {
            var resolved = settings
            resolved.languageMode = output.language
            resolved.outputScript = output.script
            // Once local developer hints enter a capture, keep that utterance on-device.
            if !context.developerTerms.isEmpty { resolved.localOnly = true }
            return resolved
        }
        let vadStarted = Date()
        let vadTask = Task { [vadGate] in
            await vadGate.hasSpeech(samples)
        }

        let dictionary = (try? database.fetchDictionary()) ?? []
        var transcript: Transcript
        var resolvedDecision = activeDecision ?? currentDecisionFallback(settings: utteranceSettings())
        do {
            transcript = try await speechTask.value
        } catch let blocked as BlockedContextError {
            _ = await vadTask.value
            clearProcessing(id)
            state = .error(blocked.reason)
            return
        } catch {
            if error is CancellationError {
                _ = await vadTask.value
                clearProcessing(id)
                state = .idle
                return
            }
            let speechDetectedBeforeFallback = await vadTask.value
            if mode == .dictation,
               speechDetectedBeforeFallback,
               let fallbackChoice = dictationMode.fallbackDictationModel,
               fallbackChoice != .auto,
               router.canUseFallback(fallbackChoice, primaryDecision: resolvedDecision, settings: utteranceSettings()) {
                Log.speech.info("Primary dictation failed (\(error.localizedDescription, privacy: .public)); trying fallback model \(fallbackChoice.displayName, privacy: .public)")
                do {
                    let vocab = VocabularyExtractor.extract(
                        dictionary: dictionary,
                        selectedText: context.selectedText,
                        surroundingText: context.surroundingText,
                        extras: context.developerTerms
                    )
                    let (fallbackTranscript, fallbackDecision) = try await router.transcribeBuffer(
                        samples,
                        settings: utteranceSettings(),
                        choice: fallbackChoice,
                        vocabulary: vocab,
                        primaryDecision: resolvedDecision
                    )
                    transcript = fallbackTranscript
                    resolvedDecision = fallbackDecision
                    onEngineResolved?(fallbackDecision)
                } catch {
                    clearProcessing(id)
                    Log.speech.error("Fallback dictation also failed: \(error.localizedDescription, privacy: .public)")
                    state = .error(Self.friendlyMessage(for: error))
                    return
                }
            } else {
                _ = await vadTask.value
                clearProcessing(id)
                Log.speech.error("Speech failed: \(error.localizedDescription, privacy: .public)")
                state = .error(Self.friendlyMessage(for: error))
                return
            }
        }
        let speechDoneAt = Date()
        let speechDetected = await vadTask.value
        let vadMs = Date().timeIntervalSince(vadStarted) * 1000

        guard speechDetected else {
            Log.pipeline.info("No speech detected (VAD); skipping transcription")
            clearProcessing(id)
            state = .noSpeech
            return
        }

        let raw = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            clearProcessing(id)
            state = .noSpeech
            return
        }

        let decision = resolvedDecision

        if mode == .command {
            await completeCommand(
                id: id,
                startedAt: startedAt,
                keyUpAt: keyUpAt,
                firstAudioAt: firstAudioAt,
                speechDoneAt: speechDoneAt,
                vadMs: vadMs,
                transcript: transcript,
                raw: raw,
                decision: decision,
                context: context,
                samples: samples,
                settings: utteranceSettings()
            )
            return
        }

        let cleanupContext = CleanupContext(
            tone: dictationMode.contextSettings.includeActiveAppName ? context.tone : .neutral,
            languageMode: output.language,
            outputScript: output.script,
            selectedText: dictationMode.contextSettings.includeCursorContext ? context.selectedText : nil,
            surroundingText: dictationMode.contextSettings.includeCursorContext ? context.surroundingText : nil,
            activeAppName: dictationMode.contextSettings.includeActiveAppName ? context.appName : nil,
            windowContents: dictationMode.contextSettings.includeActiveWindowContents ? context.windowContents : nil,
            clipboardText: dictationMode.contextSettings.includeClipboard ? context.clipboardText : nil,
            browserURL: dictationMode.contextSettings.includeActiveBrowserURL ? context.browserURL : nil,
            customInstructions: dictationMode.hasCustomInstructions ? dictationMode.instructions : nil,
            developerTerms: context.developerTerms
        )
        let pipelineStarted = Date()
        let outcome = await pipeline.process(
            rawTranscript: raw,
            context: cleanupContext,
            settings: utteranceSettings(),
            dictionary: dictionary,
            textModelChoice: dictationMode.textModel,
            textHandling: dictationMode.textHandling
        )
        let pipelineMs = Date().timeIntervalSince(pipelineStarted) * 1000

        guard !outcome.finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            clearProcessing(id)
            state = .noSpeech

            let trace = makeTrace(
                startedAt: startedAt,
                keyUpAt: keyUpAt,
                firstAudioAt: firstAudioAt,
                speechDoneAt: speechDoneAt,
                vadMs: vadMs,
                rulesMs: outcome.rulesMs,
                cleanupMs: outcome.cleanupMs,
                cleanupTimedOut: outcome.cleanupTimedOut,
                cleanupSkippedReason: outcome.cleanupSkippedReason,
                guardrailRejection: outcome.guardrailRejection,
                insertMs: nil,
                releaseToTextMs: nil,
                stages: ["speech": (speechDoneAt.timeIntervalSince(keyUpAt)) * 1000, "pipeline": pipelineMs]
            )
            let audioPath = await persistRecording(samples: samples, id: id)
            let record = HistoryRecord(
                id: id.uuidString,
                createdAt: startedAt,
                kind: .dictation,
                rawTranscript: raw,
                finalText: outcome.finalText,
                engine: decision.engine.rawValue,
                language: transcript.language ?? output.language.rawValue,
                languageMode: output.language.rawValue,
                appName: context.appName,
                bundleID: context.bundleID,
                tone: context.tone.rawValue,
                outcome: .empty,
                audioPath: audioPath,
                durationMs: Double(samples.count) / AudioConverter16k.sampleRate * 1000,
                timingsJSON: Self.encode(trace),
                usedAICleanup: outcome.usedAICleanup,
                cleanupSkippedReason: outcome.cleanupSkippedReason,
                guardrailRejected: outcome.guardrailRejection != nil,
                errorMessage: "Nothing left to insert after cleanup."
            )
            try? database.saveHistory(record)
            Log.pipeline.info("Dictation \(trace.logLine, privacy: .public)")
            onHistoryChanged?()
            return
        }

        // Apply Mode output behavior (Clipboard-only, Paste, Type, or Insert & Keep in Clipboard).
        var finalOutcome: HistoryOutcome = .failed
        var errorMessage: String?
        var insertMs: Double?
        var releaseToTextMs: Double?
        var modeUsed: String?
        var userMessage = ""

        if dictationMode.outputMode == .copyToClipboard {
            TextInserter.copyToClipboard(outcome.finalText)
            finalOutcome = .inserted
            insertMs = 0
            releaseToTextMs = Date().timeIntervalSince(keyUpAt) * 1000
            modeUsed = ModeOutputMode.copyToClipboard.rawValue
            userMessage = "Copied to clipboard"
        } else {
            let effectiveInsertionMethod: InsertionMethod = {
                switch dictationMode.outputMode {
                case .paste: return .paste
                case .type: return .type
                default: return settings.insertionMethod
                }
            }()

            let fresh = ContextReader.capture()
            if let reason = fresh.blockReason {
                finalOutcome = .fallback
                errorMessage = reason
                userMessage = reason
            } else if fresh.bundleID != context.bundleID {
                finalOutcome = .fallback
                errorMessage = "The active app changed while JustSpeak was working, so the text wasn't inserted. Copy it instead."
                userMessage = "The active app changed while JustSpeak was working. Copy the text instead."
            } else {
                do {
                    let insertion = try await inserter.insert(
                        text: outcome.finalText,
                        expectedBundleID: context.bundleID,
                        expectedAppName: context.appName,
                        method: effectiveInsertionMethod
                    )
                    if dictationMode.outputMode == .insertAndClipboard {
                        TextInserter.copyToClipboard(outcome.finalText)
                    }
                    finalOutcome = .inserted
                    insertMs = insertion.insertMs
                    releaseToTextMs = insertion.landedAt.timeIntervalSince(keyUpAt) * 1000
                    modeUsed = effectiveInsertionMethod.rawValue
                    if dictationMode.outputMode == .insertAndClipboard {
                        userMessage = "Inserted & copied"
                    } else {
                        userMessage = insertion.didFallbackToTyping || effectiveInsertionMethod == .type ? "Typed" : "Inserted"
                    }
                } catch let error as InsertionError {
                    switch error {
                    case .appChanged, .secureInput, .sensitiveApp, .accessibilityRequired:
                        finalOutcome = .fallback
                        errorMessage = error.localizedDescription
                        userMessage = error.localizedDescription
                    default:
                        finalOutcome = .failed
                        errorMessage = error.localizedDescription
                        userMessage = error.localizedDescription
                    }
                } catch {
                    finalOutcome = .failed
                    errorMessage = error.localizedDescription
                    userMessage = error.localizedDescription
                }
            }
        }

        clearProcessing(id)
        switch finalOutcome {
        case .inserted:
            state = .success(userMessage)
        case .fallback:
            TextInserter.copyToClipboard(outcome.finalText)
            onFallback?("Dictation ready to copy", outcome.finalText)
            state = .fallback("Copied — paste it where you want it")
        default:
            state = .error(userMessage)
        }

        // Persist audio and history after insertion and HUD state transition so disk I/O never delays text landing.
        let audioPath = await persistRecording(samples: samples, id: id)
        let trace = makeTrace(
            startedAt: startedAt,
            keyUpAt: keyUpAt,
            firstAudioAt: firstAudioAt,
            speechDoneAt: speechDoneAt,
            vadMs: vadMs,
            rulesMs: outcome.rulesMs,
            cleanupMs: outcome.cleanupMs,
            cleanupTimedOut: outcome.cleanupTimedOut,
            cleanupSkippedReason: outcome.cleanupSkippedReason,
            guardrailRejection: outcome.guardrailRejection,
            insertMs: insertMs,
            releaseToTextMs: releaseToTextMs,
            stages: [
                "speech": speechDoneAt.timeIntervalSince(keyUpAt) * 1000,
                "vad": vadMs,
                "pipeline": pipelineMs,
                "insert": insertMs ?? 0,
            ]
        )
        let record = HistoryRecord(
            id: id.uuidString,
            createdAt: startedAt,
            kind: .dictation,
            rawTranscript: raw,
            finalText: outcome.finalText,
            engine: decision.engine.rawValue,
            language: transcript.language ?? output.language.rawValue,
            languageMode: output.language.rawValue,
            appName: context.appName,
            bundleID: context.bundleID,
            tone: context.tone.rawValue,
            outcome: finalOutcome,
            insertionMethod: modeUsed,
            audioPath: audioPath,
            durationMs: Double(samples.count) / AudioConverter16k.sampleRate * 1000,
            timingsJSON: Self.encode(trace),
            usedAICleanup: outcome.usedAICleanup,
            cleanupSkippedReason: outcome.cleanupSkippedReason,
            guardrailRejected: outcome.guardrailRejection != nil,
            errorMessage: errorMessage
        )
        try? database.saveHistory(record)
        Log.pipeline.info("Dictation \(trace.logLine, privacy: .public) outcome=\(finalOutcome.rawValue, privacy: .public)")
        onHistoryChanged?()
    }

    private func persistRecording(samples: [Float], id: UUID) async -> String? {
        let audioURL = AppPaths.audioDirectory.appendingPathComponent("\(id.uuidString).wav")
        return await Task.detached(priority: .utility) {
            do {
                try WAVFile.write(samples: samples, to: audioURL)
                return audioURL.path
            } catch {
                Log.store.error("Could not save recording: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }.value
    }

    private func completeCommand(
        id: UUID,
        startedAt: Date,
        keyUpAt: Date,
        firstAudioAt: Date?,
        speechDoneAt: Date,
        vadMs: Double,
        transcript: Transcript,
        raw: String,
        decision: RoutingDecision,
        context: FocusContext,
        samples: [Float],
        settings: AppSettings
    ) async {
        let intent = CommandParser.parse(raw)
        let audioURL = AppPaths.audioDirectory.appendingPathComponent("\(id.uuidString).wav")
        var audioPath: String?
        do {
            try WAVFile.write(samples: samples, to: audioURL)
            audioPath = audioURL.path
        } catch {
            Log.store.error("Could not save command recording: \(error.localizedDescription, privacy: .public)")
        }

        let result = await executor.execute(
            phrase: raw,
            intent: intent,
            startContext: context,
            settings: settings,
            freshContext: { ContextReader.capture() }
        )

        let finishedAt = Date()
        let finalText = result.finalText.isEmpty ? raw : result.finalText
        var record = HistoryRecord(
            id: id.uuidString,
            createdAt: startedAt,
            kind: .command,
            rawTranscript: raw,
            finalText: finalText,
            engine: decision.engine.rawValue,
            language: transcript.language ?? settings.languageMode.rawValue,
            languageMode: settings.languageMode.rawValue,
            appName: context.appName,
            bundleID: context.bundleID,
            tone: context.tone.rawValue,
            outcome: result.outcome,
            commandName: result.commandName,
            audioPath: audioPath,
            durationMs: Double(samples.count) / AudioConverter16k.sampleRate * 1000,
            errorMessage: result.outcome == .commandExecuted ? nil : result.message
        )
        let trace = makeTrace(
            startedAt: startedAt,
            keyUpAt: keyUpAt,
            firstAudioAt: firstAudioAt,
            speechDoneAt: speechDoneAt,
            vadMs: vadMs,
            rulesMs: nil,
            cleanupMs: nil,
            cleanupTimedOut: false,
            cleanupSkippedReason: nil,
            guardrailRejection: nil,
            insertMs: result.insertMs,
            releaseToTextMs: (finishedAt.timeIntervalSince(keyUpAt)) * 1000,
            stages: ["speech": speechDoneAt.timeIntervalSince(keyUpAt) * 1000, "command": finishedAt.timeIntervalSince(speechDoneAt) * 1000]
        )
        record.timingsJSON = Self.encode(trace)
        try? database.saveHistory(record)
        Log.pipeline.info("Command \(result.commandName, privacy: .public) \(trace.logLine, privacy: .public) outcome=\(result.outcome.rawValue, privacy: .public)")

        clearProcessing(id)
        if result.needsCopyFallback {
            TextInserter.copyToClipboard(finalText)
            onFallback?("Command result ready to copy", finalText)
            state = .fallback(result.message)
        } else {
            switch result.outcome {
            case .commandExecuted, .commandCancelled:
                state = .success(result.message)
            case .fallback:
                TextInserter.copyToClipboard(finalText)
                onFallback?("Command result ready to copy", finalText)
                state = .fallback(result.message)
            default:
                state = .error(result.message)
            }
        }
        onHistoryChanged?()
    }

    // MARK: Retry

    /// Re-inserts a saved dictation, or re-transcribes its saved audio when no final text was stored.
    /// Commands are never retried. The caller should bring the original app to the front first.
    public func retry(recordID: String) async {
        guard activeID == nil, processingID == nil else { return }
        guard let loaded = try? database.historyRecord(id: recordID) else { return }
        var record = loaded
        guard record.kind == .dictation else {
            state = .error("Commands can't be retried. Say the command again with Right Command.")
            return
        }

        processingID = UUID()
        let retryToken = processingID
        let startedAt = Date()
        let currentSettings = settings.resolvingDictationOutput(for: record.bundleID)
        defer {
            if let retryToken, processingID == retryToken {
                processingID = nil
                if state.isActive { state = .idle }
            }
        }

        var finalText = record.finalText
        if finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let audioPath = record.audioPath, FileManager.default.fileExists(atPath: audioPath) else {
                state = .error("That recording has no saved audio to transcribe again.")
                return
            }
            state = .processing(.dictation)
            do {
                let samples = try WAVFile.readSamples(from: URL(fileURLWithPath: audioPath))
                let routed = try await router.makeSession(settings: currentSettings, vocabulary: vocabulary(for: nil, settings: currentSettings))
                var offset = 0
                while offset < samples.count {
                    let end = min(offset + 3200, samples.count)
                    await routed.session.feed(Array(samples[offset..<end]))
                    offset = end
                }
                let transcript = try await routed.session.finish()
                let raw = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else {
                    state = .noSpeech
                    return
                }
                let dictionary = (try? database.fetchDictionary()) ?? []
                let context = CleanupContext(
                    tone: Tone(rawValue: record.tone ?? "") ?? .neutral,
                    languageMode: currentSettings.languageMode,
                    outputScript: currentSettings.outputScript
                )
                let pipelineOutcome = await pipeline.process(
                    rawTranscript: raw,
                    context: context,
                    settings: currentSettings,
                    dictionary: dictionary
                )
                record.rawTranscript = raw
                record.finalText = pipelineOutcome.finalText
                record.engine = routed.decision.engine.rawValue
                record.language = transcript.language ?? currentSettings.languageMode.rawValue
                record.languageMode = currentSettings.languageMode.rawValue
                record.usedAICleanup = pipelineOutcome.usedAICleanup
                record.cleanupSkippedReason = pipelineOutcome.cleanupSkippedReason
                record.guardrailRejected = pipelineOutcome.guardrailRejection != nil
                finalText = pipelineOutcome.finalText
                try? database.saveHistory(record)
            } catch {
                state = .error(Self.friendlyMessage(for: error))
                return
            }
        }

        guard !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state = .noSpeech
            return
        }

        let fresh = ContextReader.capture()
        let targetBundle = record.bundleID ?? fresh.bundleID
        if let reason = fresh.blockReason {
            TextInserter.copyToClipboard(finalText)
            onFallback?("Dictation ready to copy", finalText)
            state = .fallback(reason)
            updateRetryRecord(&record, outcome: .fallback, errorMessage: reason, insertionMethod: nil)
            return
        }
        if fresh.bundleID != targetBundle {
            TextInserter.copyToClipboard(finalText)
            onFallback?("Dictation ready to copy", finalText)
            let message = "The active app changed, so the text wasn't inserted. Copy it instead."
            state = .fallback(message)
            updateRetryRecord(&record, outcome: .fallback, errorMessage: message, insertionMethod: nil)
            return
        }

        do {
            let insertion = try await inserter.insert(
                text: finalText,
                expectedBundleID: record.bundleID ?? fresh.bundleID,
                expectedAppName: record.appName,
                method: currentSettings.insertionMethod
            )
            updateRetryRecord(&record, outcome: .inserted, errorMessage: nil, insertionMethod: currentSettings.insertionMethod.rawValue, insertMs: insertion.insertMs, retryStartedAt: startedAt)
            state = .success("Inserted")
        } catch let error as InsertionError {
            switch error {
            case .appChanged, .secureInput, .sensitiveApp, .accessibilityRequired:
                TextInserter.copyToClipboard(finalText)
                onFallback?("Dictation ready to copy", finalText)
                state = .fallback(error.localizedDescription)
                updateRetryRecord(&record, outcome: .fallback, errorMessage: error.localizedDescription, insertionMethod: nil)
            default:
                updateRetryRecord(&record, outcome: .failed, errorMessage: error.localizedDescription, insertionMethod: nil)
                state = .error(error.localizedDescription)
            }
        } catch {
            updateRetryRecord(&record, outcome: .failed, errorMessage: error.localizedDescription, insertionMethod: nil)
            state = .error(error.localizedDescription)
        }
    }

    private func updateRetryRecord(
        _ record: inout HistoryRecord,
        outcome: HistoryOutcome,
        errorMessage: String?,
        insertionMethod: String?,
        insertMs: Double? = nil,
        retryStartedAt: Date? = nil
    ) {
        record.outcome = outcome
        record.errorMessage = errorMessage
        if let insertionMethod { record.insertionMethod = insertionMethod }
        if let retryStartedAt {
            var trace = record.timings ?? TimingTrace()
            trace.insertMs = insertMs
            trace.releaseToTextMs = insertMs
            trace.totalMs = (trace.totalMs ?? 0) + Date().timeIntervalSince(retryStartedAt) * 1000
            trace.stages["retry"] = Date().timeIntervalSince(retryStartedAt) * 1000
            record.timingsJSON = Self.encode(trace)
        }
        try? database.saveHistory(record)
        onHistoryChanged?()
    }

    // MARK: Helpers

    private func vocabulary(for context: FocusContext?, settings: AppSettings) -> [String] {
        let dictionary = (try? database.fetchDictionary()) ?? []
        return VocabularyExtractor.extract(
            dictionary: dictionary,
            selectedText: context?.selectedText,
            surroundingText: context?.surroundingText
        )
    }

    private func currentDecisionFallback(settings: AppSettings) -> RoutingDecision {
        RoutingDecision(engine: .auto, isCloud: false, reason: "Not reported")
    }

    private func makeTrace(
        startedAt: Date,
        keyUpAt: Date,
        firstAudioAt: Date?,
        speechDoneAt: Date,
        vadMs: Double,
        rulesMs: Double?,
        cleanupMs: Double?,
        cleanupTimedOut: Bool,
        cleanupSkippedReason: String?,
        guardrailRejection: String?,
        insertMs: Double?,
        releaseToTextMs: Double?,
        stages: [String: Double]
    ) -> TimingTrace {
        TimingTrace(
            firstAudioAfterKeyDownMs: firstAudioAt.map { $0.timeIntervalSince(startedAt) * 1000 },
            keyUpAfterKeyDownMs: keyUpAt.timeIntervalSince(startedAt) * 1000,
            speechFinalAfterKeyUpMs: speechDoneAt.timeIntervalSince(keyUpAt) * 1000,
            vadMs: vadMs,
            rulesMs: rulesMs,
            cleanupMs: cleanupMs,
            cleanupTimedOut: cleanupTimedOut,
            cleanupSkippedReason: cleanupSkippedReason,
            guardrailRejection: guardrailRejection,
            insertMs: insertMs,
            releaseToTextMs: releaseToTextMs,
            totalMs: Date().timeIntervalSince(startedAt) * 1000,
            stages: stages
        )
    }

    private static func encode(_ trace: TimingTrace) -> String? {
        guard let data = try? JSONEncoder().encode(trace) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func friendlyMessage(for error: Error) -> String {
        if let speech = error as? SpeechError {
            return speech.errorDescription ?? "Speech recognition failed."
        }
        if let capture = error as? AudioCaptureError {
            return capture.errorDescription ?? "Microphone capture failed."
        }
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return "Something went wrong: \(error.localizedDescription)"
    }
}
