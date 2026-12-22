import AVFoundation
import CoreML
import FluidAudio
import Foundation
import Speech

/// Shared buffered session used by offline / batch local engines.
final class BufferedSpeechSession: SpeechSession, @unchecked Sendable {
    private let language: String?
    private let runner: @Sendable ([Float], [String]) async throws -> String
    private let vocabulary: [String]
    private let lock = NSLock()
    private var samples: [Float] = []
    private var cancelled = false
    private var finished = false
    public let partials: AsyncStream<String>
    private let partialsContinuation: AsyncStream<String>.Continuation

    init(
        language: String?,
        vocabulary: [String],
        runner: @escaping @Sendable ([Float], [String]) async throws -> String
    ) {
        self.language = language
        self.vocabulary = vocabulary
        self.runner = runner
        var continuation: AsyncStream<String>.Continuation!
        self.partials = AsyncStream<String> { continuation = $0 }
        self.partialsContinuation = continuation
    }

    func feed(_ newSamples: [Float]) async {
        guard !newSamples.isEmpty else { return }
        lock.withLock {
            if !cancelled && !finished {
                samples.append(contentsOf: newSamples)
            }
        }
    }

    func finish() async throws -> Transcript {
        let outcome: Result<[Float], SpeechError> = lock.withLock {
            if cancelled { return .failure(.cancelled) }
            if finished { return .failure(.other("This speech session already finished.")) }
            finished = true
            let copy = samples
            samples.removeAll(keepingCapacity: false)
            return .success(copy)
        }
        defer { partialsContinuation.finish() }
        let audio = try outcome.get()
        guard audio.count >= 1600 else {
            throw SpeechError.emptyAudio
        }
        let text = try await runner(audio, vocabulary)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        partialsContinuation.yield(text)
        return Transcript(text: text, language: language)
    }

    func cancel() async {
        lock.withLock {
            cancelled = true
            finished = true
            samples.removeAll(keepingCapacity: false)
        }
        partialsContinuation.finish()
    }
}

// MARK: - Cohere Transcribe

public actor CohereSpeechEngine: SpeechEngine {
    public let model: CohereAsrConfig.Model
    private let pipeline = CoherePipeline()
    private var loaded: CoherePipeline.LoadedModels?

    public init(model: CohereAsrConfig.Model = .transcribe2Nano) {
        self.model = model
    }

    public func prepare() async throws {
        _ = try await ensureLoaded()
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        let models = try await ensureLoaded()
        let pipeline = self.pipeline
        let language: CohereAsrConfig.Language? = self.model.detectsLanguage ? nil : .english
        return BufferedSpeechSession(language: nil, vocabulary: vocabulary) { audio, _ in
            let padded = FluidSpeechSession.padIfNeeded(audio, minimumSamples: 4800)
            let result = try await pipeline.transcribe(audio: padded, models: models, language: language)
            return result.text
        }
    }

    private func ensureLoaded() async throws -> CoherePipeline.LoadedModels {
        if let loaded { return loaded }
        let root = LocalModelManager.fluidAudioModelsRoot
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dir = root.appendingPathComponent(model.repo.folderName, isDirectory: true)
        let required = LocalModelBackend.cohere(model).requiredFiles
        let modelKind = self.model
        let models = try await ModelHub.loadWithRecovery(
            modelKind.repo,
            directory: root,
            requiredFiles: required
        ) {
            try await CoherePipeline.loadModels(
                encoderDir: dir,
                decoderDir: dir,
                vocabDir: dir,
                model: modelKind
            )
        }
        loaded = models
        return models
    }
}

// MARK: - Parakeet / Nemotron Unified 0.6B

public actor UnifiedSpeechEngine: SpeechEngine {
    public let family: UnifiedModelFamily
    private var manager: UnifiedAsrManager?

    public init(family: UnifiedModelFamily) {
        self.family = family
    }

    public func prepare() async throws {
        _ = try await ensureLoaded()
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        let manager = try await ensureLoaded()
        return BufferedSpeechSession(language: nil, vocabulary: vocabulary) { audio, _ in
            let padded = FluidSpeechSession.padIfNeeded(audio, minimumSamples: 4800)
            return try await manager.transcribe(padded)
        }
    }

    private func ensureLoaded() async throws -> UnifiedAsrManager {
        if let manager { return manager }
        let config = UnifiedConfig(family: family)
        let created = UnifiedAsrManager(config: config)
        try await created.loadModels(to: LocalModelManager.fluidAudioModelsRoot)
        manager = created
        return created
    }
}

// MARK: - Parakeet EOU 120M

public actor ParakeetEOUEngine: SpeechEngine {
    public let chunkSize: StreamingChunkSize
    private var manager: StreamingEouAsrManager?

    public init(chunkSize: StreamingChunkSize = .ms320) {
        self.chunkSize = chunkSize
    }

    public func prepare() async throws {
        _ = try await ensureLoaded()
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        let manager = try await ensureLoaded()
        return BufferedSpeechSession(language: "en", vocabulary: vocabulary) { audio, _ in
            await manager.reset()
            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16_000,
                channels: 1,
                interleaved: false
            ), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.count)) else {
                throw SpeechError.other("Could not prepare audio buffer for Parakeet EOU.")
            }
            buffer.frameLength = AVAudioFrameCount(audio.count)
            if let channel = buffer.floatChannelData?[0] {
                audio.withUnsafeBufferPointer { src in
                    guard let base = src.baseAddress else { return }
                    channel.update(from: base, count: audio.count)
                }
            }
            _ = try await manager.process(audioBuffer: buffer)
            return try await manager.finish()
        }
    }

    private func ensureLoaded() async throws -> StreamingEouAsrManager {
        if let manager { return manager }
        let created = StreamingEouAsrManager(chunkSize: chunkSize)
        try await created.loadModels(to: LocalModelManager.fluidAudioModelsRoot)
        manager = created
        return created
    }
}

// MARK: - SenseVoice Small

public actor SenseVoiceSpeechEngine: SpeechEngine {
    private var manager: SenseVoiceManager?

    public init() {}

    public func prepare() async throws {
        _ = try await ensureLoaded()
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        let manager = try await ensureLoaded()
        return BufferedSpeechSession(language: nil, vocabulary: vocabulary) { audio, _ in
            let padded = FluidSpeechSession.padIfNeeded(audio, minimumSamples: 4800)
            return try await manager.transcribe(audio: padded)
        }
    }

    private func ensureLoaded() async throws -> SenseVoiceManager {
        if let manager { return manager }
        let created = try await SenseVoiceManager.load(precision: .fp16)
        manager = created
        return created
    }
}

// MARK: - Canary 1B v2

public actor CanarySpeechEngine: SpeechEngine {
    private var manager: CanaryManager?

    public init() {}

    public func prepare() async throws {
        _ = try await ensureLoaded()
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        let manager = try await ensureLoaded()
        return BufferedSpeechSession(language: nil, vocabulary: vocabulary) { audio, _ in
            let padded = FluidSpeechSession.padIfNeeded(audio, minimumSamples: 4800)
            return try await manager.transcribe(audio: padded)
        }
    }

    private func ensureLoaded() async throws -> CanaryManager {
        if let manager { return manager }
        let models = try await CanaryModels.downloadAndLoad(precision: .int4)
        let created = CanaryManager(models: models)
        manager = created
        return created
    }
}

// MARK: - Nemotron 3.5 Transcribe Lite

public actor NemotronLiteSpeechEngine: SpeechEngine {
    private var manager: NemotronTranscribeLiteManager?

    public init() {}

    public func prepare() async throws {
        _ = try await ensureLoaded()
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        let manager = try await ensureLoaded()
        return BufferedSpeechSession(language: "en", vocabulary: vocabulary) { audio, _ in
            let padded = FluidSpeechSession.padIfNeeded(audio, minimumSamples: 4800)
            let result = try await manager.transcribe(audio: padded)
            return result.words.map(\.text).joined(separator: " ")
        }
    }

    private func ensureLoaded() async throws -> NemotronTranscribeLiteManager {
        if let manager { return manager }
        let models = try await NemotronTranscribeLiteModels.downloadAndLoad()
        let created = NemotronTranscribeLiteManager(models: models)
        manager = created
        return created
    }
}

// MARK: - Apple Speech Analyzer (macOS 26+)

public actor AppleSpeechAnalyzerEngine: SpeechEngine {
    public let languageMode: LanguageMode

    public init(languageMode: LanguageMode = .english) {
        self.languageMode = languageMode
    }

    private func targetLocale() -> Locale {
        switch languageMode {
        case .english: return Locale(identifier: "en_US")
        case .hinglish: return Locale(identifier: "hi_IN")
        case .benglish: return Locale(identifier: "bn_IN")
        }
    }

    public func prepare() async throws {
        let desired = targetLocale()
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: desired) else {
            throw SpeechError.unsupportedLanguage("Apple Speech Analyzer doesn't support \(desired.identifier) on this Mac.")
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        let desired = targetLocale()
        let supported = await SpeechTranscriber.supportedLocale(equivalentTo: desired) ?? Locale(identifier: "en_US")
        return BufferedSpeechSession(language: supported.identifier, vocabulary: vocabulary) { audio, _ in
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("justspeak-apple-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: tmp) }
            try WAVFile.write(samples: audio, to: tmp)

            let file = try AVAudioFile(forReading: tmp)
            let transcriber = SpeechTranscriber(locale: supported, preset: .transcription)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])

            let collector = Task<String, Error> {
                var segments: [String] = []
                for try await result in transcriber.results {
                    let snippet = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if result.isFinal && !snippet.isEmpty {
                        segments.append(snippet)
                    }
                }
                return segments.joined(separator: " ")
            }

            _ = try await analyzer.analyzeSequence(from: file)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await collector.value
        }
    }
}
