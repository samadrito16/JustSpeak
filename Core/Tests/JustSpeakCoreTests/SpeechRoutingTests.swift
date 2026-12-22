import Foundation
import Testing
@testable import JustSpeakCore

private func routingSettings(
    engine: SpeechEngineID = .auto,
    language: LanguageMode = .english,
    localOnly: Bool = true,
    preferredCloud: SpeechEngineID = .soniox
) -> AppSettings {
    var settings = AppSettings()
    settings.engineSelection = engine
    settings.languageMode = language
    settings.localOnly = localOnly
    settings.preferredCloudEngine = preferredCloud
    return settings
}

private func routingError(
    _ settings: AppSettings,
    keys: Set<SpeechEngineID> = []
) -> SpeechError? {
    do {
        _ = try EngineRouting.resolve(settings) { keys.contains($0) }
        return nil
    } catch let error as SpeechError {
        return error
    } catch {
        return nil
    }
}

@Suite("Speech engine routing")
struct EngineRoutingTests {
    @Test func autoEnglishAlwaysUsesParakeetLocally() {
        for localOnly in [true, false] {
            for keys in [Set<SpeechEngineID>(), [.soniox, .sarvam]] {
                let decision = try? EngineRouting.resolve(
                    routingSettings(language: .english, localOnly: localOnly)
                ) { keys.contains($0) }
                #expect(decision?.engine == .parakeet)
                #expect(decision?.isCloud == false)
                #expect(decision?.reason.contains("Parakeet") == true)
            }
        }
    }

    @Test func autoHinglishRespectsLocalOnly() {
        let settings = routingSettings(language: .hinglish, localOnly: true)
        let decision = try? EngineRouting.resolve(settings) { _ in true }
        #expect(decision?.engine == .whisperKit)
        #expect(decision?.isCloud == false)
        #expect(decision?.reason.contains("local-only") == true)
    }

    @Test func autoHinglishUsesPreferredCloudEngineWhenKeyExists() {
        let settings = routingSettings(language: .hinglish, localOnly: false)
        let soniox = try? EngineRouting.resolve(settings) { $0 == .soniox }
        #expect(soniox == RoutingDecision(engine: .soniox, isCloud: true, reason: "Auto: Hinglish uses Soniox (cloud) (Soniox key found)"))

        var preferredSarvam = settings
        preferredSarvam.preferredCloudEngine = .sarvam
        let sarvam = try? EngineRouting.resolve(preferredSarvam) { $0 == .sarvam }
        #expect(sarvam?.engine == .sarvam)
        #expect(sarvam?.isCloud == true)
    }

    @Test func autoHinglishFallsBackToLocalWhisperKitWhenKeyMissing() {
        let settings = routingSettings(language: .hinglish, localOnly: false)
        let decision = try? EngineRouting.resolve(settings) { _ in false }
        #expect(decision?.engine == .whisperKit)
        #expect(decision?.isCloud == false)
        #expect(decision?.reason.contains("no Soniox key") == true)

        var preferredSarvam = settings
        preferredSarvam.preferredCloudEngine = .sarvam
        let sarvamDecision = try? EngineRouting.resolve(preferredSarvam) { _ in false }
        #expect(sarvamDecision?.engine == .whisperKit)
        #expect(sarvamDecision?.reason.contains("no Sarvam key") == true)
    }

    @Test func autoBenglishPrefersSarvam() {
        let settings = routingSettings(language: .benglish, localOnly: false)
        let decision = try? EngineRouting.resolve(settings) { $0 == .sarvam }
        #expect(decision?.engine == .sarvam)
        #expect(decision?.isCloud == true)
        #expect(decision?.reason.contains("Sarvam") == true)
    }

    @Test func autoBenglishDoesNotUseSonioxForBengali() {
        let settings = routingSettings(language: .benglish, localOnly: false)
        // Even if only a Soniox key exists, Auto uses local WhisperKit rather than a cloud engine
        // that cannot handle Bengali.
        let decision = try? EngineRouting.resolve(settings) { $0 == .soniox }
        #expect(decision?.engine == .whisperKit)
        #expect(decision?.isCloud == false)
    }

    @Test func autoBenglishLocalOnlyStaysLocal() {
        let settings = routingSettings(language: .benglish, localOnly: true)
        let decision = try? EngineRouting.resolve(settings) { _ in true }
        #expect(decision?.engine == .whisperKit)
        #expect(decision?.isCloud == false)
    }

    @Test func explicitCloudIsBlockedByLocalOnlyEvenWithKey() {
        for engine in [SpeechEngineID.soniox, .sarvam] {
            let settings = routingSettings(engine: engine, language: .hinglish, localOnly: true)
            #expect(routingError(settings, keys: [.soniox, .sarvam]) == .localOnlyBlocked(engine))
        }
    }

    @Test func explicitCloudWithoutKeyNeverFallsBackToLocal() {
        for engine in [SpeechEngineID.soniox, .sarvam] {
            var settings = routingSettings(engine: engine, language: .hinglish, localOnly: false)
            settings.languageMode = engine == .sarvam ? .benglish : .english
            #expect(routingError(settings, keys: []) == .missingAPIKey(engine))
            // Having the other provider's key does not satisfy an explicit choice.
            let other: SpeechEngineID = engine == .sarvam ? .soniox : .sarvam
            #expect(routingError(settings, keys: [other]) == .missingAPIKey(engine))
        }
    }

    @Test func explicitCloudWithKeyAndCloudAllowedIsSelected() {
        let soniox = routingSettings(engine: .soniox, language: .english, localOnly: false)
        let sonioxDecision = try? EngineRouting.resolve(soniox) { $0 == .soniox }
        #expect(sonioxDecision?.engine == .soniox)
        #expect(sonioxDecision?.isCloud == true)

        let sarvam = routingSettings(engine: .sarvam, language: .benglish, localOnly: false)
        let sarvamDecision = try? EngineRouting.resolve(sarvam) { $0 == .sarvam }
        #expect(sarvamDecision?.engine == .sarvam)
        #expect(sarvamDecision?.isCloud == true)
    }

    @Test func explicitLocalEngines() {
        let whisper = routingSettings(engine: .whisperKit, language: .benglish, localOnly: true)
        let whisperDecision = try? EngineRouting.resolve(whisper) { _ in false }
        #expect(whisperDecision?.engine == .whisperKit)
        #expect(whisperDecision?.isCloud == false)

        let parakeetEnglish = routingSettings(engine: .parakeet, language: .english, localOnly: true)
        #expect((try? EngineRouting.resolve(parakeetEnglish) { _ in false })?.engine == .parakeet)

        for language in [LanguageMode.hinglish, .benglish] {
            let parakeetMixed = routingSettings(engine: .parakeet, language: language, localOnly: false)
            let error = routingError(parakeetMixed, keys: [.soniox, .sarvam])
            guard case .unsupportedLanguage(let message) = error else {
                Issue.record("Expected unsupportedLanguage, got \(String(describing: error))")
                continue
            }
            #expect(message.contains("English only"))
        }
    }

    @Test func engineCapabilities() {
        #expect(SpeechEngineID.soniox.isCloud)
        #expect(SpeechEngineID.sarvam.isCloud)
        #expect(!SpeechEngineID.auto.isCloud)
        #expect(!SpeechEngineID.parakeet.isCloud)
        #expect(!SpeechEngineID.whisperKit.isCloud)
        #expect(SpeechEngineID.auto.isLocal)
        #expect(SpeechEngineID.parakeet.isLocal)
        #expect(SpeechEngineID.whisperKit.isLocal)
        #expect(!SpeechEngineID.soniox.isLocal)
        #expect(!SpeechEngineID.sarvam.isLocal)
        #expect(LanguageMode.english.isEnglishOnly)
        #expect(!LanguageMode.hinglish.isEnglishOnly)
        #expect(!LanguageMode.benglish.isEnglishOnly)
    }
}

@Suite("Engine router")
struct EngineRouterTests {
    @Test func hasKeyTrimsWhitespaceAndReadsStoreLive() throws {
        let store = InMemorySecretStore([.sarvam: "   "])
        let router = EngineRouter(secrets: store)
        #expect(!router.hasKey(for: .sarvam))
        #expect(!router.hasKey(for: .soniox))
        #expect(router.hasKey(for: .auto))
        #expect(router.hasKey(for: .parakeet))
        #expect(router.hasKey(for: .whisperKit))

        try store.setSecret("  my-sarvam-key  ", for: .sarvam)
        #expect(router.hasKey(for: .sarvam))
        try store.setSecret("   ", for: .sarvam)
        #expect(!router.hasKey(for: .sarvam))
    }

    @Test func prepareThrowsBeforeLoadingWhenChoiceIsBlocked() async {
        let router = EngineRouter(secrets: InMemorySecretStore())

        let localOnly = routingSettings(engine: .soniox, language: .hinglish, localOnly: true)
        var caught: SpeechError?
        do {
            _ = try await router.prepare(settings: localOnly)
        } catch let error as SpeechError {
            caught = error
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(caught == .localOnlyBlocked(.soniox))

        let missingKey = routingSettings(engine: .sarvam, language: .benglish, localOnly: false)
        caught = nil
        do {
            _ = try await router.prepare(settings: missingKey)
        } catch let error as SpeechError {
            caught = error
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(caught == .missingAPIKey(.sarvam))

        let unsupported = routingSettings(engine: .parakeet, language: .hinglish, localOnly: true)
        caught = nil
        do {
            _ = try await router.prepare(settings: unsupported)
        } catch let error as SpeechError {
            caught = error
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        if case .unsupportedLanguage = caught {
            // Expected.
        } else {
            Issue.record("Expected unsupportedLanguage, got \(String(describing: caught))")
        }
    }

    @Test func makeSessionRefusesBlockedChoicesWithoutNetwork() async {
        let store = InMemorySecretStore([.soniox: "key", .sarvam: "key"])
        let router = EngineRouter(secrets: store)

        let localOnly = routingSettings(engine: .sarvam, language: .benglish, localOnly: true)
        do {
            _ = try await router.makeSession(settings: localOnly, vocabulary: [])
            Issue.record("Expected local-only block")
        } catch let error as SpeechError {
            #expect(error == .localOnlyBlocked(.sarvam))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // An explicit cloud engine without its key must throw rather than substitute a local engine.
        let missingKey = routingSettings(engine: .soniox, language: .english, localOnly: false)
        do {
            _ = try await EngineRouter(secrets: InMemorySecretStore()).makeSession(settings: missingKey, vocabulary: [])
            Issue.record("Expected missingAPIKey")
        } catch let error as SpeechError {
            #expect(error == .missingAPIKey(.soniox))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func resolveMatchesPureRouting() throws {
        let store = InMemorySecretStore([.soniox: "key"])
        let router = EngineRouter(secrets: store)
        let settings = routingSettings(language: .hinglish, localOnly: false)
        #expect(try router.resolve(settings) == EngineRouting.resolve(settings) { $0 == .soniox })

        let autoEnglish = routingSettings(language: .english, localOnly: false)
        #expect(try router.resolve(autoEnglish).engine == .parakeet)
    }

    @Test func warmUpSwallowsBlockedChoices() async {
        let router = EngineRouter(secrets: InMemorySecretStore())
        let settings = routingSettings(engine: .soniox, language: .hinglish, localOnly: true)
        await router.warmUp(settings: settings)
    }

    @Test func fluidAudioPadsShortClipsAndWhisperFormatsVocabularyPrompt() {
        let short = [Float](repeating: 0.25, count: 1600)
        let padded = FluidSpeechSession.padIfNeeded(short, minimumSamples: 4800)
        #expect(padded.count == 4800)
        #expect(Array(padded.prefix(1600)) == short)
        #expect(Array(padded.dropFirst(1600)) == [Float](repeating: 0, count: 3200))

        let longEnough = [Float](repeating: 0.5, count: 5000)
        #expect(FluidSpeechSession.padIfNeeded(longEnough, minimumSamples: 4800).count == 5000)

        #expect(WhisperSpeechSession.promptText(for: []) == nil)
        #expect(WhisperSpeechSession.promptText(for: ["  Ananya ", "ananya", "kubectl"]) == "Vocabulary: Ananya, kubectl")
    }

    @Test func localModelCatalogHasUniqueValidEntries() {
        let ids = LocalModelCatalog.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(LocalModelCatalog.spec(id: LocalModelCatalog.defaultModelID) != nil)
        #expect(LocalModelCatalog.all.contains { $0.id == "cohere-transcribe-2-nano" && $0.recommended })
        #expect(LocalModelCatalog.all.contains { $0.supportsIndic && $0.backend.whisperVariant != nil })
        #expect(LocalModelCatalog.all.contains { $0.backend.isBuiltIn })
        for spec in LocalModelCatalog.all {
            if !spec.backend.isBuiltIn {
                #expect(LocalModelManager.localDirectory(for: spec) != nil, "\(spec.id)")
            }
        }
        // Every brand is assigned and has a non-empty brand name.
        #expect(Set(LocalModelCatalog.all.map(\.brand)).count >= 5)
    }

    @Test func localModelRemovalDeletesDirectoryAndRouterEvicts() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("justspeak-model-remove-\(UUID().uuidString)", isDirectory: true)
        let nestedRepo = root.appendingPathComponent("owner", isDirectory: true).appendingPathComponent("model-dir", isDirectory: true)
        try fm.createDirectory(at: nestedRepo, withIntermediateDirectories: true)
        let weightFile = nestedRepo.appendingPathComponent("weights.bin")
        try Data([1, 2, 3]).write(to: weightFile)

        try LocalModelManager.removeDirectoryAndEmptyParents(nestedRepo, stopAt: [root])
        #expect(!fm.fileExists(atPath: nestedRepo.path))
        #expect(!fm.fileExists(atPath: nestedRepo.deletingLastPathComponent().path))
        try? fm.removeItem(at: root)

        let router = EngineRouter(secrets: InMemorySecretStore())
        await router.evictLocalModel(id: "cohere-transcribe-2-nano")
    }

    @Test func manualDictationModelChoiceOverridesAutoRouting() throws {
        let store = InMemorySecretStore([.openai: "sk-openai", .groq: "gsk_groq"])
        let router = EngineRouter(secrets: store)
        var settings = routingSettings(engine: .auto, language: .english, localOnly: false)

        let localDecision = try router.resolve(settings, override: .local(modelID: "cohere-transcribe-2-nano"))
        #expect(localDecision.engine == .parakeet)
        #expect(!localDecision.isCloud)
        #expect(localDecision.explicitModelID == "cohere-transcribe-2-nano")

        let openaiDecision = try router.resolve(settings, override: .cloud(provider: .openai, model: "gpt-4o-transcribe"))
        #expect(openaiDecision.engine == .openaiWhisper)
        #expect(openaiDecision.isCloud)
        #expect(openaiDecision.explicitModelID == "gpt-4o-transcribe")

        settings.localOnly = true
        #expect(throws: SpeechError.localOnlyBlocked(.groqWhisper)) {
            try router.resolve(settings, override: .cloud(provider: .groq, model: "whisper-large-v3-turbo"))
        }
    }

    @Test func partialBundleWithoutCoreMLDataFailsVerification() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("justspeak-partial-\(UUID().uuidString)", isDirectory: true)
        let partialBundle = dir.appendingPathComponent("AudioEncoder.mlmodelc", isDirectory: true)
        try fm.createDirectory(at: partialBundle, withIntermediateDirectories: true)
        // Only weights folder, missing coremldata.bin -> must NOT count as valid bundle.
        try fm.createDirectory(at: partialBundle.appendingPathComponent("weights", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        #expect(!LocalModelManager.isValidCompiledBundle(partialBundle))
        try Data([0]).write(to: partialBundle.appendingPathComponent("coremldata.bin"))
        #expect(LocalModelManager.isValidCompiledBundle(partialBundle))

        let liveSpec = LocalModelCatalog.spec(id: "whisper-live:custom-whisper-model")
        #expect(liveSpec?.backend.whisperVariant == "custom-whisper-model")
    }

    @Test func fallbackRequiresMultipleDownloadedModelsAndNeverDownloadsMissingLocal() async {
        let store = InMemorySecretStore([.groq: "gsk_groq"])
        let settings = routingSettings(engine: .parakeet, language: .english, localOnly: false)
        let primaryLocal = try! EngineRouting.resolve(settings) { $0 == .groqWhisper }

        // Only 1 local model downloaded -> local fallback disabled even if another choice was saved.
        #expect(!EngineRouting.isFallbackEligible(
            .local(modelID: "whisper-small"),
            primaryDecision: primaryLocal,
            settings: settings,
            downloadedLocalIDs: ["parakeet-v3"],
            hasKey: { $0 == .groqWhisper }
        ))

        // Undownloaded model -> never eligible even when 2 other models are downloaded.
        #expect(!EngineRouting.isFallbackEligible(
            .local(modelID: "cohere-transcribe-2"),
            primaryDecision: primaryLocal,
            settings: settings,
            downloadedLocalIDs: ["parakeet-v3", "whisper-small"],
            hasKey: { $0 == .groqWhisper }
        ))

        // Same model as primary -> not eligible as fallback.
        #expect(!EngineRouting.isFallbackEligible(
            .local(modelID: "parakeet-v3"),
            primaryDecision: primaryLocal,
            settings: settings,
            downloadedLocalIDs: ["parakeet-v3", "whisper-small"],
            hasKey: { $0 == .groqWhisper }
        ))

        // Built-in Apple Speech Analyzer doesn't count as a downloaded fallback when <= 1 local model is downloaded.
        #expect(!EngineRouting.isFallbackEligible(
            .local(modelID: "apple-speech-analyzer"),
            primaryDecision: primaryLocal,
            settings: settings,
            downloadedLocalIDs: ["parakeet-v3", "whisper-small"],
            hasKey: { $0 == .groqWhisper }
        ))

        // Distinct downloaded local model when >1 downloaded -> eligible.
        #expect(EngineRouting.isFallbackEligible(
            .local(modelID: "whisper-small"),
            primaryDecision: primaryLocal,
            settings: settings,
            downloadedLocalIDs: ["parakeet-v3", "whisper-small"],
            hasKey: { $0 == .groqWhisper }
        ))

        // Cloud fallback is eligible when connected & not local-only, even with 1 downloaded model.
        #expect(EngineRouting.isFallbackEligible(
            .cloud(provider: .groq, model: "whisper-large-v3-turbo"),
            primaryDecision: primaryLocal,
            settings: settings,
            downloadedLocalIDs: ["parakeet-v3"],
            hasKey: { $0 == .groqWhisper }
        ))

        // Runtime transcribeBuffer refuses undownloaded local models without triggering downloads.
        let router = EngineRouter(secrets: store)
        do {
            _ = try await router.transcribeBuffer(
                [Float](repeating: 0.1, count: 3200),
                settings: settings,
                choice: .local(modelID: "cohere-transcribe-2"),
                vocabulary: [],
                primaryDecision: primaryLocal
            )
            Issue.record("Expected notPrepared when fallback model is not downloaded")
        } catch let error as SpeechError {
            guard case .notPrepared = error else {
                Issue.record("Expected notPrepared, got \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func localDownloadProgressTrackerNeverRegressesAndScalesSingleRepoWeight() {
        // Multi-step Parakeet download (4 sequential components: 0->0.5->1.0 each)
        let multi = LocalDownloadProgressTracker(totalSteps: 4)
        let p0 = multi.update(fractionCompleted: 0.0, isListing: true)
        let p1 = multi.update(fractionCompleted: 0.35, isListing: false)
        // Second component starts with .listing at 0.0 -> must NOT drop back to 0!
        let p2 = multi.update(fractionCompleted: 0.0, isListing: true)
        let p3 = multi.update(fractionCompleted: 0.5, isListing: false)
        // Third component regresses fraction -> advances step, still monotonically increasing.
        let p4 = multi.update(fractionCompleted: 0.0, isListing: true)
        let p5 = multi.update(fractionCompleted: 1.0, isListing: false)
        #expect(p0 >= 0.02)
        #expect(p1 > p0)
        #expect(p2 >= p1)
        #expect(p3 > p2)
        #expect(p4 >= p3)
        #expect(p5 > p4 && p5 <= 0.99)

        // Single-repo ModelHub.download stops at downloadPhaseWeight=0.5 -> scaled across 0..0.99.
        let single = LocalDownloadProgressTracker(totalSteps: 1, maxReportedPhaseWeight: 0.5)
        let s1 = single.update(fractionCompleted: 0.25, isListing: false)
        let s2 = single.update(fractionCompleted: 0.5, isListing: false)
        #expect(s1 >= 0.49 && s1 <= 0.51)
        #expect(s2 >= 0.98)
    }

    @Test func clearModelCacheDeletesAllCacheFilesAndReportsSize() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("justspeak-cache-clear-\(UUID().uuidString)", isDirectory: true)
        let appCache = root.appendingPathComponent("com.justspeak.app", isDirectory: true)
        let e5Cache = appCache.appendingPathComponent("com.apple.e5rt.e5bundlecache/26C62", isDirectory: true)
        let hfCache = root.appendingPathComponent("huggingface/models/argmaxinc", isDirectory: true)
        try fm.createDirectory(at: e5Cache, withIntermediateDirectories: true)
        try fm.createDirectory(at: hfCache, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let e5File = e5Cache.appendingPathComponent("graph.bin")
        let hfFile = hfCache.appendingPathComponent("weights.bin")
        try Data(repeating: 7, count: 4096).write(to: e5File)
        try Data(repeating: 9, count: 2048).write(to: hfFile)

        let before = LocalModelManager.modelCacheSizeBytes(cacheDirectories: [appCache, root.appendingPathComponent("huggingface")], partialSpecs: [])
        #expect(before >= 6144)

        let freed = try LocalModelManager.clearModelCache(
            cacheDirectories: [appCache, root.appendingPathComponent("huggingface")],
            partialSpecs: [],
            includeSharedCleanup: false
        )
        #expect(freed >= 6144)
        #expect(!fm.fileExists(atPath: e5File.path))
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("huggingface").path))

        let after = LocalModelManager.modelCacheSizeBytes(cacheDirectories: [appCache, root.appendingPathComponent("huggingface")], partialSpecs: [])
        #expect(after == 0)
    }
}
