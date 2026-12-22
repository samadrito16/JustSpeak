import Foundation
import Testing
@testable import JustSpeakCore

@Suite("Settings and secrets")
struct SettingsTests {
    @Test func defaultsMatchDocumentedBehavior() {
        let settings = AppSettings()
        #expect(settings.engineSelection == .auto)
        #expect(settings.languageMode == .english)
        #expect(settings.outputScript == .native)
        #expect(settings.localOnly)
        #expect(settings.preferredCloudEngine == .soniox)
        #expect(settings.cleanupBackend == .onDevice)
        #expect(settings.cleanupTimeoutSeconds == 1.5)
        #expect(settings.skipCleanupForShortSentences)
        #expect(settings.cloudCleanupBaseURL == "")
        #expect(settings.cloudCleanupModel == "")
        #expect(settings.insertionMethod == .paste)
        #expect(settings.microphonePreference == .builtInPreferred)
        #expect(settings.keepMicWarmSeconds == 0)
    }

    @Test func preferredCloudEngineRules() {
        let settings = AppSettings()
        #expect(settings.preferredCloudEngine(for: .hinglish) == .soniox)
        #expect(settings.preferredCloudEngine(for: .benglish) == .sarvam)
        #expect(settings.cloudEngineForMixedLanguage == .soniox)
        var sarvamPreferred = settings
        sarvamPreferred.preferredCloudEngine = .sarvam
        #expect(sarvamPreferred.preferredCloudEngine(for: .hinglish) == .sarvam)
        #expect(sarvamPreferred.preferredCloudEngine(for: .benglish) == .sarvam)
    }

    @Test func settingsRoundTripThroughJSON() throws {
        var settings = AppSettings()
        settings.engineSelection = .whisperKit
        settings.languageMode = .benglish
        settings.outputScript = .latin
        settings.localOnly = false
        settings.preferredCloudEngine = .sarvam
        settings.cleanupBackend = .cloud
        settings.cleanupTimeoutSeconds = 2.25
        settings.skipCleanupForShortSentences = false
        settings.cloudCleanupBaseURL = "https://example.com/v1"
        settings.cloudCleanupModel = "custom-model"
        settings.insertionMethod = .type
        settings.microphonePreference = .systemDefault
        settings.keepMicWarmSeconds = 45
        settings.dictationHotkey = HotkeyTrigger.keyCombo(keyCode: 49, modifiers: [.option], keyLabel: "Space")
        settings.commandHotkey = .leftCommand
        settings.sonioxModel = "stt-rt-preview"
        settings.sarvamModel = "saaras:v4"
        settings.detectedKeys = [
            DetectedKeyInfo(
                secretKey: .cloudCleanup,
                provider: .groq,
                baseURL: APIProviderKind.groq.baseURL,
                selectedModel: "llama-3.3-70b-versatile",
                availableModels: ["llama-3.3-70b-versatile"],
                verified: true,
                updatedAt: Date(timeIntervalSince1970: 1000)
            ),
        ]

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(decoded == settings)
    }

    @Test func decodingLegacyJSONUsesDefaultsForMissingKeys() throws {
        let json = Data(#"{"languageMode":"hinglish","localOnly":false}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: json)
        #expect(decoded.languageMode == .hinglish)
        #expect(decoded.localOnly == false)
        #expect(decoded.engineSelection == .auto)
        #expect(decoded.cleanupTimeoutSeconds == 1.5)
        #expect(decoded.insertionMethod == .paste)
        #expect(decoded.dictationHotkey == .rightOption)
        #expect(decoded.commandHotkey == .rightCommand)

        let empty = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(empty == AppSettings())
    }

    @Test func settingsStorePersistsResetsAndRecoversFromCorruptData() {
        let suite = "justspeak.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, key: "settings")

        #expect(store.load() == AppSettings())

        var changed = AppSettings()
        changed.languageMode = .hinglish
        changed.localOnly = false
        changed.cleanupTimeoutSeconds = 1.25
        store.save(changed)
        #expect(store.load() == changed)

        defaults.set(Data("not json".utf8), forKey: "settings")
        #expect(store.load() == AppSettings())

        store.save(changed)
        store.reset()
        #expect(store.load() == AppSettings())
    }

    @Test func inMemorySecretStoreStoresTrimmedValuesAndDeletesEmptyOnes() throws {
        let store = InMemorySecretStore([.soniox: "  initial  "])
        #expect(store.secret(for: .soniox) == "  initial  ")
        #expect(store.secret(for: .sarvam) == nil)

        try store.setSecret("  key-1  ", for: .soniox)
        #expect(store.secret(for: .soniox) == "key-1")
        try store.setSecret("   ", for: .soniox)
        #expect(store.secret(for: .soniox) == nil)

        try store.setSecret("sarvam-key", for: .sarvam)
        #expect(store.secret(for: .sarvam) == "sarvam-key")
        try store.setSecret(nil, for: .sarvam)
        #expect(store.secret(for: .sarvam) == nil)
    }

    @Test func secretDisplayNamesAndKeysAreStable() {
        #expect(SecretKey.soniox.rawValue == "soniox-api-key")
        #expect(SecretKey.sarvam.rawValue == "sarvam-api-key")
        #expect(SecretKey.cloudCleanup.rawValue == "cloud-cleanup-api-key")
        #expect(SecretKey.soniox.displayName == "Soniox API key")
    }
}

@Suite("App database")
struct AppDatabaseTests {
    private func makeRecord(
        id: String,
        createdAt: Double,
        appName: String? = nil,
        raw: String = "raw",
        final: String = "final",
        outcome: HistoryOutcome = .inserted,
        audioPath: String? = nil
    ) -> HistoryRecord {
        HistoryRecord(
            id: id,
            createdAt: Date(timeIntervalSince1970: createdAt),
            kind: .dictation,
            rawTranscript: raw,
            finalText: final,
            engine: "parakeet",
            language: "en",
            languageMode: "english",
            appName: appName,
            bundleID: appName == nil ? nil : "com.example.\(appName!.lowercased())",
            tone: "neutral",
            outcome: outcome,
            insertionMethod: "paste",
            audioPath: audioPath,
            durationMs: 1234.5,
            timingsJSON: #"{"totalMs":1500}"#,
            usedAICleanup: false,
            cleanupSkippedReason: nil,
            guardrailRejected: false,
            errorMessage: nil
        )
    }

    @Test func historyCRUDAndSearch() throws {
        let db = try AppDatabase(inMemory: true)
        #expect(try db.historyCount() == 0)
        #expect(try db.fetchHistory().isEmpty)
        #expect(try db.historyRecord(id: "missing") == nil)

        let first = makeRecord(
            id: "first",
            createdAt: 100,
            appName: "Notes",
            raw: "um hello world",
            final: "Hello, world.",
            audioPath: "/tmp/first.wav"
        )
        let second = makeRecord(
            id: "second",
            createdAt: 200,
            appName: "Slack",
            raw: "meeting moved to five",
            final: "Meeting moved to 5.",
            outcome: .failed,
            audioPath: "/tmp/second.wav"
        )
        try db.saveHistory(first)
        try db.saveHistory(second)
        #expect(try db.historyCount() == 2)

        let all = try db.fetchHistory()
        #expect(all.map(\.id) == ["second", "first"])
        #expect(try db.fetchHistory(limit: 1).map(\.id) == ["second"])

        let loadedFirst = try #require(try db.historyRecord(id: "first"))
        #expect(loadedFirst == first)
        #expect(loadedFirst.timings?.totalMs == 1500)
        #expect(loadedFirst.rawTranscript == "um hello world")

        #expect(try db.fetchHistory(search: "slack").map(\.id) == ["second"])
        #expect(try db.fetchHistory(search: "HELLO").map(\.id) == ["first"])
        #expect(try db.fetchHistory(search: "5.").map(\.id) == ["second"])
        #expect(try db.fetchHistory(search: "nothing-matches").isEmpty)

        // Saving the same id replaces the row.
        var updated = first
        updated.finalText = "Hello again."
        try db.saveHistory(updated)
        #expect(try db.historyCount() == 2)
        #expect(try db.historyRecord(id: "first")?.finalText == "Hello again.")
    }

    @Test func updatingHistoryOutcome() throws {
        let db = try AppDatabase(inMemory: true)
        try db.saveHistory(makeRecord(id: "r1", createdAt: 10, audioPath: "/tmp/r1.wav"))
        try db.updateHistoryOutcome(
            id: "r1",
            outcome: .fallback,
            finalText: "New text",
            errorMessage: nil,
            insertionMethod: "type",
            usedAICleanup: true,
            cleanupSkippedReason: "guardrail",
            guardrailRejected: true,
            timingsJSON: #"{"totalMs":99}"#
        )
        let record = try #require(try db.historyRecord(id: "r1"))
        #expect(record.outcome == .fallback)
        #expect(record.finalText == "New text")
        #expect(record.insertionMethod == "type")
        #expect(record.usedAICleanup)
        #expect(record.cleanupSkippedReason == "guardrail")
        #expect(record.guardrailRejected)
        #expect(record.timings?.totalMs == 99)
        #expect(record.rawTranscript == "raw")
        #expect(record.audioPath == "/tmp/r1.wav")

        try db.updateHistoryOutcome(id: "r1", outcome: .failed, finalText: nil, errorMessage: "Insert failed")
        let failed = try #require(try db.historyRecord(id: "r1"))
        #expect(failed.outcome == .failed)
        #expect(failed.errorMessage == "Insert failed")
        #expect(failed.finalText == "New text")
        #expect(failed.usedAICleanup)
    }

    @Test func deletingAndClearingHistoryReturnsAudioPaths() throws {
        let db = try AppDatabase(inMemory: true)
        try db.saveHistory(makeRecord(id: "a", createdAt: 1, audioPath: "/tmp/a.wav"))
        try db.saveHistory(makeRecord(id: "b", createdAt: 2))
        try db.saveHistory(makeRecord(id: "c", createdAt: 3, audioPath: "/tmp/c.wav"))

        let deleted = try db.deleteHistory(id: "a")
        #expect(deleted == "/tmp/a.wav")
        #expect(try db.historyCount() == 2)
        #expect(try db.deleteHistory(id: "missing") == nil)

        let cleared = try db.clearHistory()
        #expect(cleared == ["/tmp/c.wav"])
        #expect(try db.historyCount() == 0)
    }

    @Test func dictionaryCRUD() throws {
        let db = try AppDatabase(inMemory: true)
        #expect(try db.fetchDictionary().isEmpty)

        let openAI = DictionaryEntry(
            id: "d1",
            source: "open ai",
            replacement: "OpenAI",
            enabled: true,
            createdAt: Date(timeIntervalSince1970: 10),
            updatedAt: Date(timeIntervalSince1970: 10)
        )
        let kubectl = DictionaryEntry(
            id: "d2",
            source: "kube control",
            replacement: "kubectl",
            enabled: true,
            createdAt: Date(timeIntervalSince1970: 20),
            updatedAt: Date(timeIntervalSince1970: 20)
        )
        try db.saveDictionaryEntry(openAI)
        try db.saveDictionaryEntry(kubectl)
        #expect(try db.fetchDictionary() == [kubectl, openAI]) // sorted by source

        var renamed = openAI
        renamed.replacement = "Open AI"
        try db.saveDictionaryEntry(renamed)
        #expect(try db.fetchDictionary().first(where: { $0.id == "d1" })?.replacement == "Open AI")

        try db.setDictionaryEntryEnabled(id: "d1", enabled: false)
        #expect(try db.fetchDictionary().first(where: { $0.id == "d1" })?.enabled == false)

        try db.deleteDictionaryEntry(id: "d2")
        #expect(try db.fetchDictionary().map(\.id) == ["d1"])
        try db.deleteDictionaryEntry(id: "missing")
        #expect(try db.fetchDictionary().count == 1)
    }

    @Test func dictionaryEntryBoostTerms() {
        #expect(DictionaryEntry(source: "open ai", replacement: "OpenAI").boostTerms == ["open ai", "OpenAI"])
        #expect(DictionaryEntry(source: "Rohan", replacement: "rohan").boostTerms == ["Rohan"])
        #expect(DictionaryEntry(source: " kube control ", replacement: "").boostTerms == ["kube control"])
        #expect(DictionaryEntry(source: "  ", replacement: "  ").boostTerms == [])
    }

    @Test func historyOutcomePresentation() {
        #expect(HistoryOutcome.inserted.displayName == "Inserted")
        #expect(HistoryOutcome.fallback.displayName == "Ready to copy")
        #expect(HistoryOutcome.failed.isFailure)
        #expect(HistoryOutcome.commandFailed.isFailure)
        #expect(HistoryOutcome.empty.isFailure)
        #expect(!HistoryOutcome.commandCancelled.isFailure)
        #expect(!HistoryOutcome.inserted.isFailure)
    }

    @Test func timingTraceLogLine() {
        let trace = TimingTrace(
            firstAudioAfterKeyDownMs: 38,
            keyUpAfterKeyDownMs: 2140,
            speechFinalAfterKeyUpMs: 310,
            vadMs: 12,
            rulesMs: 3,
            cleanupMs: 140,
            cleanupTimedOut: true,
            cleanupSkippedReason: "timeout",
            guardrailRejection: "numbers-changed",
            insertMs: 45,
            releaseToTextMs: 372,
            totalMs: 2512
        )
        let line = trace.logLine
        #expect(line.contains("firstAudio=38ms"))
        #expect(line.contains("hold=2140ms"))
        #expect(line.contains("final=+310ms"))
        #expect(line.contains("cleanup=140ms(timeout)"))
        #expect(line.contains("insert=45ms"))
        #expect(line.contains("releaseToText=372ms"))
        #expect(line.contains("total=2512ms"))
        #expect(line.contains("skip=timeout"))
        #expect(line.contains("guardrail=numbers-changed"))
    }
}

private struct FakeProbeTransport: APIProbeTransport {
    let handler: @Sendable (URLRequest) async throws -> (Data, Int)

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        try await handler(request)
    }
}

@Suite("API key detector")
struct APIKeyDetectorTests {
    @Test func guessesKnownPrefixes() {
        #expect(APIKeyDetector.guessProvider(from: "sk-proj-abc123") == .openai)
        #expect(APIKeyDetector.guessProvider(from: "sk-abc123") == .openai)
        #expect(APIKeyDetector.guessProvider(from: "gsk_abc123") == .groq)
        #expect(APIKeyDetector.guessProvider(from: "sk-or-v1-abc123") == .openrouter)
        #expect(APIKeyDetector.guessProvider(from: "AIzaSyAbc123") == .gemini)
        #expect(APIKeyDetector.guessProvider(from: "3f2504e0-4f89-11d3-9a0c-0305e82c3301") == nil)
        #expect(APIKeyDetector.guessProvider(from: "   ") == nil)
    }

    @Test func detectsOpenAIAndFiltersChatModels() async throws {
        let transport = FakeProbeTransport { request in
            #expect(request.url?.absoluteString == "https://api.openai.com/v1/models")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-proj-test")
            let payload = Data(#"{"data":[{"id":"gpt-4o-mini"},{"id":"gpt-4.1-mini"},{"id":"whisper-1"},{"id":"text-embedding-3-small"}]}"#.utf8)
            return (payload, 200)
        }
        let info = try await APIKeyDetector(transport: transport).detect(rawKey: "sk-proj-test")
        #expect(info.provider == .openai)
        #expect(info.secretKey == .openai)
        #expect(info.verified)
        #expect(info.availableModels == ["gpt-4o-mini", "gpt-4.1-mini"])
        #expect(info.availableSpeechModels == ["whisper-1"])
        #expect(info.selectedModel == "gpt-4o-mini")
    }

    @Test func probesAmbiguousKeyAndFindsSarvam() async throws {
        let transport = FakeProbeTransport { request in
            let host = request.url?.host ?? ""
            if host == "api.sarvam.ai" {
                #expect(request.value(forHTTPHeaderField: "api-subscription-key") == "uuid-sarvam-key")
                return (Data(#"{"error":"missing audio"}"#.utf8), 400)
            }
            return (Data(), 401)
        }
        let info = try await APIKeyDetector(transport: transport).detect(rawKey: "uuid-sarvam-key")
        #expect(info.provider == .sarvam)
        #expect(info.secretKey == .sarvam)
        #expect(info.verified)
        #expect(info.availableModels.isEmpty)
    }

    @Test func probesAmbiguousKeyAndFindsSoniox() async throws {
        let transport = FakeProbeTransport { request in
            let host = request.url?.host ?? ""
            if host == "api.soniox.com" {
                return (Data(#"{"models":[{"id":"stt-rt-v6"},{"id":"stt-async-v3"}]}"#.utf8), 200)
            }
            return (Data(), 401)
        }
        let info = try await APIKeyDetector(transport: transport).detect(rawKey: "soniox-opaque-key")
        #expect(info.provider == .soniox)
        #expect(info.secretKey == .soniox)
        #expect(info.verified)
        #expect(info.availableModels == ["stt-rt-v6"])
    }

    @Test func rejectsInvalidPrefixKey() async {
        let transport = FakeProbeTransport { _ in
            (Data(#"{"error":{"message":"Invalid key"}}"#.utf8), 401)
        }
        await #expect(throws: APIKeyDetectionError.self) {
            _ = try await APIKeyDetector(transport: transport).detect(rawKey: "gsk_bad")
        }
    }

    @Test func offlineFallbackReturnsEmptyModelsInsteadOfHardcodedDefaults() async throws {
        let transport = FakeProbeTransport { _ in
            throw URLError(.notConnectedToInternet)
        }
        let info = try await APIKeyDetector(transport: transport).detect(rawKey: "gsk_offline")
        #expect(info.provider == .groq)
        #expect(!info.verified)
        #expect(info.availableModels.isEmpty)
        #expect(info.availableSpeechModels.isEmpty)
        #expect(info.statusNote?.contains("offline") == true)

        // With no model chosen yet, CloudChatClient does not fall back to a hardcoded model string.
        let settings = AppSettings()
        let store = InMemorySecretStore([.cloudCleanup: "sk-test"])
        #expect(CloudChatClient.configured(settings: settings, secrets: store) == nil)
    }

    @Test func customURLRejectsInsecureHTTP() async {
        let detector = APIKeyDetector(transport: FakeProbeTransport { _ in (Data(), 200) })
        await #expect(throws: APIKeyDetectionError.self) {
            _ = try await detector.detect(rawKey: "my-key", customBaseURL: "http://example.com/v1")
        }
    }

    @Test func detectsGeminiWithOpenAIOrNativeEndpointAndSanitizesPrefix() async throws {
        let transport = FakeProbeTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("/v1beta/openai/models") {
                return (Data(), 404)
            }
            if url == "https://generativelanguage.googleapis.com/v1beta/models" {
                #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "AIzaSyTest123")
                let payload = Data(#"{"models":[{"name":"models/gemini-2.5-flash","supportedGenerationMethods":["generateContent"]},{"name":"models/text-embedding-004","supportedGenerationMethods":["embedContent"]}]}"#.utf8)
                return (payload, 200)
            }
            return (Data(), 401)
        }
        let info = try await APIKeyDetector(transport: transport).detect(rawKey: "  \"Bearer AIzaSyTest123\" ")
        #expect(info.provider == .gemini)
        #expect(info.secretKey == .gemini)
        #expect(info.verified)
        #expect(info.availableModels == ["gemini-2.5-flash"])
    }

    @Test func probesAmbiguousKeyAndFindsGemini() async throws {
        let transport = FakeProbeTransport { request in
            let host = request.url?.host ?? ""
            if host == "generativelanguage.googleapis.com" {
                let payload = Data(#"{"data":[{"id":"models/gemini-2.5-flash"},{"id":"models/gemini-2.5-flash-lite"}]}"#.utf8)
                return (payload, 200)
            }
            return (Data(), 401)
        }
        let info = try await APIKeyDetector(transport: transport).detect(rawKey: "AQ.Ab8RN6TestGeminiKey")
        #expect(info.provider == .gemini)
        #expect(info.secretKey == .gemini)
        #expect(info.verified)
        #expect(info.availableModels == ["gemini-2.5-flash", "gemini-2.5-flash-lite"])
    }

    @Test func providerCategoriesAndExplicitProviderDetectionWork() async throws {
        #expect(APIProviderKind.speechProviders == [.soniox, .sarvam, .openai, .groq])
        #expect(APIProviderKind.cleanupProviders.contains(.gemini))
        #expect(!APIProviderKind.cleanupProviders.contains(.soniox))

        let transport = FakeProbeTransport { request in
            #expect(request.url?.absoluteString == "https://api.groq.com/openai/v1/models")
            let payload = Data(#"{"data":[{"id":"llama-3.3-70b-versatile"},{"id":"whisper-large-v3"}]}"#.utf8)
            return (payload, 200)
        }
        let info = try await APIKeyDetector(transport: transport).detect(rawKey: "opaque-or-explicit-key", provider: .groq)
        #expect(info.provider == .groq)
        #expect(info.secretKey == .groq)
        #expect(info.availableModels == ["llama-3.3-70b-versatile"])
        #expect(info.availableSpeechModels == ["whisper-large-v3"])
    }

    @Test func perProviderKeysStayIsolatedAndModesPersistAndResolve() throws {
        let store = InMemorySecretStore()
        try store.setSecret("openai-key", for: .openai)
        try store.setSecret("gemini-key", for: .gemini)
        try store.setSecret("groq-key", for: .groq)
        #expect(store.secret(for: .openai) == "openai-key")
        #expect(store.secret(for: .gemini) == "gemini-key")
        #expect(store.secret(for: .groq) == "groq-key")

        let suiteName = "justspeak.modes.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let settingsStore = SettingsStore(defaults: defaults, key: "modes")

        let banglishID = UUID()
        let banglish = DictationMode(
            id: banglishID,
            name: "Banglish Transcription",
            isDefault: false,
            instructions: "Translate spoken Bengali into phonetic Latin.",
            shortcut: .rightCommand,
            appTriggers: [ModeAppTrigger(bundleID: "net.whatsapp.WhatsApp", appName: "WhatsApp")],
            outputMode: .copyToClipboard,
            dictationModel: .cloud(provider: .groq, model: "whisper-large-v3-turbo"),
            fallbackDictationModel: .local(modelID: "whisper-small"),
            textModel: .cloud(provider: .gemini, model: "gemini-2.5-flash"),
            contextSettings: ModeContextSettings(includeClipboard: true, includeActiveBrowserURL: true),
            textHandling: ModeTextHandling(smartCapitalization: .enabled)
        )
        var settings = AppSettings()
        settings.modes.append(banglish)
        settings.activeModeID = DictationMode.defaultModeID
        settingsStore.save(settings)

        let loaded = settingsStore.load()
        #expect(loaded.modes.count == 2)
        #expect(loaded.resolvedMode(explicitModeID: banglishID, frontmostBundleID: nil).id == banglishID)
        #expect(loaded.resolvedMode(explicitModeID: nil, frontmostBundleID: "net.whatsapp.WhatsApp").id == banglishID)
        #expect(loaded.resolvedMode(explicitModeID: nil, frontmostBundleID: "com.apple.Notes").isDefault)
    }
}
