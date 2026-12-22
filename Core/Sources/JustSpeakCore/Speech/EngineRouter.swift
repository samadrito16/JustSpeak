import Foundation

public struct RoutingDecision: Equatable, Sendable {
    public let engine: SpeechEngineID
    public let isCloud: Bool
    public let reason: String
    public let explicitModelID: String?

    public init(engine: SpeechEngineID, isCloud: Bool, reason: String, explicitModelID: String? = nil) {
        self.engine = engine
        self.isCloud = isCloud
        self.reason = reason
        self.explicitModelID = explicitModelID
    }
}

public struct RoutedSpeechSession: Sendable {
    public let decision: RoutingDecision
    public let session: any SpeechSession
    public let languageMode: LanguageMode
    public let outputScript: OutputScript

    public init(decision: RoutingDecision, session: any SpeechSession, languageMode: LanguageMode, outputScript: OutputScript) {
        self.decision = decision
        self.session = session
        self.languageMode = languageMode
        self.outputScript = outputScript
    }
}

/// Pure routing rules shared by the router and the UI preview. Never touches the network and never
/// silently substitutes cloud for local or local for cloud.
public enum EngineRouting {
    public static func resolve(
        _ settings: AppSettings,
        override choice: DictationModelChoice? = nil,
        hasKey: (SpeechEngineID) -> Bool
    ) throws -> RoutingDecision {
        if let choice, choice != .auto {
            return try resolveExplicitChoice(choice, settings: settings, hasKey: hasKey)
        }
        if settings.engineSelection == .auto && settings.globalDictationModel != .auto {
            return try resolveExplicitChoice(settings.globalDictationModel, settings: settings, hasKey: hasKey)
        }
        let mode = settings.languageMode
        let selection = settings.engineSelection

        if selection == .auto {
            if mode == .english {
                return RoutingDecision(engine: .parakeet, isCloud: false, reason: "Auto: English uses Parakeet on-device")
            }
            if settings.localOnly {
                return RoutingDecision(engine: .whisperKit, isCloud: false, reason: "Auto: \(mode.displayName) uses WhisperKit locally (local-only)")
            }
            let cloud = settings.preferredCloudEngine(for: mode)
            if hasKey(cloud) {
                return RoutingDecision(
                    engine: cloud,
                    isCloud: true,
                    reason: "Auto: \(mode.displayName) uses \(cloud.displayName) (\(cloud == .sarvam ? "Sarvam key found" : "Soniox key found"))"
                )
            }
            return RoutingDecision(engine: .whisperKit, isCloud: false, reason: "Auto: no \(cloud == .sarvam ? "Sarvam" : "Soniox") key, so \(mode.displayName) uses local WhisperKit")
        }

        switch selection {
        case .soniox, .sarvam, .openaiWhisper, .groqWhisper:
            if settings.localOnly {
                throw SpeechError.localOnlyBlocked(selection)
            }
            guard hasKey(selection) else {
                throw SpeechError.missingAPIKey(selection)
            }
            let languageNote = (selection == .sarvam && mode == .english)
                ? " (English uses its English mode)"
                : ""
            return RoutingDecision(engine: selection, isCloud: true, reason: "Using \(selection.displayName)\(languageNote)")

        case .whisperKit:
            return RoutingDecision(engine: .whisperKit, isCloud: false, reason: "Using WhisperKit on-device")

        case .parakeet:
            if mode != .english {
                throw SpeechError.unsupportedLanguage("Parakeet v3 handles English only. For \(mode.displayName), choose Auto, WhisperKit, Soniox, or Sarvam.")
            }
            return RoutingDecision(engine: .parakeet, isCloud: false, reason: "Using Parakeet on-device")

        case .auto:
            return RoutingDecision(engine: .parakeet, isCloud: false, reason: "Auto")
        }
    }

    private static func resolveExplicitChoice(
        _ choice: DictationModelChoice,
        settings: AppSettings,
        hasKey: (SpeechEngineID) -> Bool
    ) throws -> RoutingDecision {
        switch choice {
        case .auto:
            return try resolve(settings, override: nil, hasKey: hasKey)
        case .local(let modelID):
            let spec = LocalModelCatalog.spec(id: modelID)
            let engineID = spec?.backend.speechEngineID ?? .parakeet
            return RoutingDecision(
                engine: engineID,
                isCloud: false,
                reason: "Using \(spec?.name ?? modelID) on-device",
                explicitModelID: modelID
            )
        case .cloud(let provider, let model):
            let engineID: SpeechEngineID
            switch provider {
            case .soniox: engineID = .soniox
            case .sarvam: engineID = .sarvam
            case .openai: engineID = .openaiWhisper
            case .groq: engineID = .groqWhisper
            default:
                throw SpeechError.unsupportedLanguage("\(provider.displayName) does not support dictation.")
            }
            if settings.localOnly {
                throw SpeechError.localOnlyBlocked(engineID)
            }
            guard hasKey(engineID) else {
                throw SpeechError.missingAPIKey(engineID)
            }
            return RoutingDecision(
                engine: engineID,
                isCloud: true,
                reason: "Using \(provider.displayName) · \(model)",
                explicitModelID: model
            )
        }
    }

    /// Resolves the concrete local model ID that a non-cloud routing decision will execute.
    public static func resolvedLocalModelID(for decision: RoutingDecision, settings: AppSettings) -> String? {
        guard !decision.isCloud else { return nil }
        switch decision.engine {
        case .whisperKit:
            if let explicit = decision.explicitModelID { return explicit }
            if let spec = LocalModelCatalog.spec(id: settings.selectedLocalModelID), spec.backend.whisperVariant != nil {
                return spec.id
            }
            return LocalModelCatalog.spec(id: WhisperKitEngine.recommendedDefaultVariant)?.id
                ?? LocalModelCatalog.defaultMultilingualIndicID
        case .parakeet, .auto:
            let modelID = decision.explicitModelID ?? settings.selectedLocalModelID
            if let spec = LocalModelCatalog.spec(id: modelID), spec.backend.whisperVariant == nil {
                return spec.id
            }
            return LocalModelCatalog.defaultModelID
        default:
            return nil
        }
    }

    /// Returns whether `fallbackChoice` can safely run without triggering any model download.
    /// Requires `> 1` downloaded disk model when falling back from one local model to another.
    public static func isFallbackEligible(
        _ fallbackChoice: DictationModelChoice?,
        primaryDecision: RoutingDecision,
        settings: AppSettings,
        downloadedLocalIDs: Set<String>,
        hasKey: (SpeechEngineID) -> Bool
    ) -> Bool {
        guard let fallbackChoice, fallbackChoice != .auto else { return false }
        guard let fallbackDecision = try? resolve(settings, override: fallbackChoice, hasKey: hasKey) else {
            return false
        }

        if fallbackDecision.isCloud {
            if primaryDecision.isCloud {
                return primaryDecision.engine != fallbackDecision.engine
                    || primaryDecision.explicitModelID != fallbackDecision.explicitModelID
            }
            return true
        }

        guard let targetID = resolvedLocalModelID(for: fallbackDecision, settings: settings),
              let spec = LocalModelCatalog.spec(id: targetID),
              !spec.backend.isBuiltIn,
              downloadedLocalIDs.contains(spec.id) else {
            return false
        }

        if !primaryDecision.isCloud {
            guard downloadedLocalIDs.count > 1 else { return false }
            if let primaryID = resolvedLocalModelID(for: primaryDecision, settings: settings), primaryID == spec.id {
                return false
            }
        }
        return true
    }
}

/// Chooses a speech engine from settings, enforcing local-only mode and language support.
/// It never silently switches an explicit choice, and a cloud engine is only used when selected
/// and its key is present. Auto mode falls back to local WhisperKit (not cloud) when a key is missing.
public actor EngineRouter {
    private let secrets: any SecretStore

    private var localEngines: [String: any SpeechEngine] = [:]
    private var whisperEngines: [String: WhisperKitEngine] = [:]
    private var sonioxEngines: [String: SonioxEngine] = [:]
    private var sarvamEngines: [String: SarvamEngine] = [:]
    private var openAISTTEngines: [String: OpenAICompatibleSTTEngine] = [:]

    public init(secrets: any SecretStore) {
        self.secrets = secrets
    }

    public nonisolated func hasKey(for engine: SpeechEngineID) -> Bool {
        switch engine {
        case .soniox:
            return !(secrets.secret(for: .soniox)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        case .sarvam:
            return !(secrets.secret(for: .sarvam)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        case .openaiWhisper:
            return !(secrets.secret(for: .openai, allowLegacyFallback: false) ?? "").isEmpty
        case .groqWhisper:
            return !(secrets.secret(for: .groq, allowLegacyFallback: false) ?? "").isEmpty
        case .auto, .parakeet, .whisperKit:
            return true
        }
    }

    /// Resolves which engine would handle a request. Throws for explicit choices that are blocked
    /// (local-only + cloud, unsupported language, or a selected cloud engine without a key).
    public nonisolated func resolve(_ settings: AppSettings, override choice: DictationModelChoice? = nil) throws -> RoutingDecision {
        try EngineRouting.resolve(settings, override: choice, hasKey: hasKey(for:))
    }

    /// Loads or warms the engine that `settings` resolves to.
    @discardableResult
    public func prepare(settings: AppSettings, override choice: DictationModelChoice? = nil) async throws -> RoutingDecision {
        let decision = try resolve(settings, override: choice)
        let engine = engine(for: decision, settings: settings)
        try await engine.prepare()
        return decision
    }

    public func makeSession(
        settings: AppSettings,
        vocabulary: [String],
        override choice: DictationModelChoice? = nil,
        allowDownload: Bool = true
    ) async throws -> RoutedSpeechSession {
        let decision = try resolve(settings, override: choice)
        if !allowDownload, let modelID = EngineRouting.resolvedLocalModelID(for: decision, settings: settings) {
            guard let spec = LocalModelCatalog.spec(id: modelID),
                  !spec.backend.isBuiltIn,
                  LocalModelManager.isDownloaded(spec) else {
                throw SpeechError.notPrepared("This model isn't downloaded on disk.")
            }
        }
        let engine = engine(for: decision, settings: settings, allowDownload: allowDownload)
        let session = try await engine.makeSession(vocabulary: vocabulary)
        return RoutedSpeechSession(
            decision: decision,
            session: session,
            languageMode: settings.languageMode,
            outputScript: settings.outputScript
        )
    }

    public nonisolated func canUseFallback(
        _ fallbackChoice: DictationModelChoice?,
        primaryDecision: RoutingDecision,
        settings: AppSettings,
        downloadedLocalIDs: Set<String> = LocalModelManager.downloadedDiskModelIDs()
    ) -> Bool {
        EngineRouting.isFallbackEligible(
            fallbackChoice,
            primaryDecision: primaryDecision,
            settings: settings,
            downloadedLocalIDs: downloadedLocalIDs,
            hasKey: hasKey(for:)
        )
    }

    /// Re-transcribes already recorded 16 kHz audio samples with an explicit model choice (for fallback).
    /// Never auto-downloads local models.
    public func transcribeBuffer(
        _ samples: [Float],
        settings: AppSettings,
        choice: DictationModelChoice,
        vocabulary: [String],
        primaryDecision: RoutingDecision? = nil
    ) async throws -> (Transcript, RoutingDecision) {
        if let primaryDecision, !canUseFallback(choice, primaryDecision: primaryDecision, settings: settings) {
            throw SpeechError.notPrepared("Fallback dictation model is not eligible or not downloaded.")
        }
        let routed = try await makeSession(
            settings: settings,
            vocabulary: vocabulary,
            override: choice,
            allowDownload: false
        )
        var offset = 0
        while offset < samples.count {
            let end = min(offset + 3200, samples.count)
            await routed.session.feed(Array(samples[offset..<end]))
            offset = end
        }
        let transcript = try await routed.session.finish()
        return (transcript, routed.decision)
    }

    public func evictLocalModel(id: String) {
        let prefix = "\(id):"
        for key in Array(localEngines.keys) where key.hasPrefix(prefix) {
            localEngines.removeValue(forKey: key)
        }
        if let spec = LocalModelCatalog.spec(id: id), let variant = spec.backend.whisperVariant {
            let suffix = ":\(variant)"
            for key in Array(whisperEngines.keys) where key.hasSuffix(suffix) {
                whisperEngines.removeValue(forKey: key)
            }
        }
    }

    public func warmUp(settings: AppSettings) async {
        do {
            let decision = try await prepare(settings: settings)
            Log.speech.info("Engine ready: \(decision.engine.rawValue, privacy: .public) — \(decision.reason, privacy: .public)")
        } catch {
            Log.speech.error("Engine warm-up skipped: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Engine instances

    private func engine(for decision: RoutingDecision, settings: AppSettings, allowDownload: Bool = true) -> any SpeechEngine {
        switch decision.engine {
        case .parakeet:
            let modelID = decision.explicitModelID ?? settings.selectedLocalModelID
            let spec = LocalModelCatalog.spec(id: modelID)
            let effectiveSpec: LocalModelSpec = {
                if let spec, spec.backend.whisperVariant == nil { return spec }
                return LocalModelCatalog.spec(id: LocalModelCatalog.defaultModelID)!
            }()
            let cacheKey = "\(effectiveSpec.id):\(settings.languageMode.rawValue)"
            if let existing = localEngines[cacheKey] { return existing }
            let created = makeLocalEngine(for: effectiveSpec, languageMode: settings.languageMode, allowDownload: allowDownload)
            if allowDownload {
                localEngines[cacheKey] = created
            }
            return created
        case .whisperKit:
            let mode = settings.languageMode
            let spec = LocalModelCatalog.spec(id: decision.explicitModelID ?? settings.selectedLocalModelID)
            let variant = spec?.backend.whisperVariant ?? WhisperKitEngine.recommendedDefaultVariant
            let cacheKey = "\(mode.rawValue):\(variant)"
            if let existing = whisperEngines[cacheKey] { return existing }
            let hint: String
            switch mode {
            case .english: hint = "en"
            case .hinglish: hint = "hi"
            case .benglish: hint = "bn"
            }
            let created = WhisperKitEngine(
                languageHint: hint,
                modelName: variant,
                downloadBase: LocalModelManager.whisperKitDownloadBase,
                allowDownload: allowDownload
            )
            if allowDownload {
                whisperEngines[cacheKey] = created
            }
            return created
        case .soniox:
            let mode = settings.languageMode
            let model = decision.explicitModelID ?? settings.sonioxModel
            let cacheKey = "\(mode.rawValue):\(model)"
            if let existing = sonioxEngines[cacheKey] { return existing }
            let secrets = self.secrets
            let created = SonioxEngine(languageMode: mode, model: model, apiKeyProvider: {
                secrets.secret(for: .soniox)
            })
            sonioxEngines[cacheKey] = created
            return created
        case .sarvam:
            let mode = settings.languageMode
            let script = settings.outputScript
            let model = decision.explicitModelID ?? settings.sarvamModel
            let key = "\(mode.rawValue):\(script.rawValue):\(model)"
            if let existing = sarvamEngines[key] { return existing }
            let secrets = self.secrets
            let created = SarvamEngine(languageMode: mode, outputScript: script, model: model, apiKeyProvider: {
                secrets.secret(for: .sarvam)
            })
            sarvamEngines[key] = created
            return created
        case .openaiWhisper:
            let mode = settings.languageMode
            let model = decision.explicitModelID ?? settings.openaiSpeechModel
            let cacheKey = "openai:\(mode.rawValue):\(model)"
            if let existing = openAISTTEngines[cacheKey] { return existing }
            let secrets = self.secrets
            let created = OpenAICompatibleSTTEngine(
                engineID: .openaiWhisper,
                providerName: "OpenAI",
                baseURL: APIProviderKind.openai.baseURL,
                model: model,
                languageMode: mode,
                apiKeyProvider: { secrets.secret(for: .openai) }
            )
            openAISTTEngines[cacheKey] = created
            return created
        case .groqWhisper:
            let mode = settings.languageMode
            let model = decision.explicitModelID ?? settings.groqSpeechModel
            let cacheKey = "groq:\(mode.rawValue):\(model)"
            if let existing = openAISTTEngines[cacheKey] { return existing }
            let secrets = self.secrets
            let created = OpenAICompatibleSTTEngine(
                engineID: .groqWhisper,
                providerName: "Groq",
                baseURL: APIProviderKind.groq.baseURL,
                model: model,
                languageMode: mode,
                apiKeyProvider: { secrets.secret(for: .groq) }
            )
            openAISTTEngines[cacheKey] = created
            return created
        case .auto:
            return engine(for: RoutingDecision(engine: .parakeet, isCloud: false, reason: "Auto"), settings: settings)
        }
    }

    private func makeLocalEngine(for spec: LocalModelSpec, languageMode: LanguageMode, allowDownload: Bool = true) -> any SpeechEngine {
        switch spec.backend {
        case .parakeetTDT(let version):
            return FluidAudioEngine(version: version, allowDownload: allowDownload)
        case .cohere(let model):
            return CohereSpeechEngine(model: model)
        case .unifiedParakeetEnglish:
            return UnifiedSpeechEngine(family: .parakeetEnglish)
        case .unifiedNemotronMultilingual:
            return UnifiedSpeechEngine(family: .nemotronMultilingual(.auto))
        case .parakeetEOU(let chunk):
            return ParakeetEOUEngine(chunkSize: chunk)
        case .senseVoice:
            return SenseVoiceSpeechEngine()
        case .canary:
            return CanarySpeechEngine()
        case .nemotronLite:
            return NemotronLiteSpeechEngine()
        case .appleSpeechAnalyzer:
            return AppleSpeechAnalyzerEngine(languageMode: languageMode)
        case .whisperKit(let variant):
            return WhisperKitEngine(
                languageHint: languageMode == .english ? "en" : (languageMode == .hinglish ? "hi" : "bn"),
                modelName: variant,
                downloadBase: LocalModelManager.whisperKitDownloadBase,
                allowDownload: allowDownload
            )
        }
    }
}
