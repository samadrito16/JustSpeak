import Foundation
import WhisperKit

private struct WhisperBox: @unchecked Sendable {
    let value: WhisperKit
}

/// Offline multilingual engine using WhisperKit Core ML models.
public actor WhisperKitEngine: SpeechEngine {
    public static var recommendedDefaultVariant: String {
        WhisperKit.recommendedModels().default
    }

    public let modelName: String
    public let languageHint: String?
    public let downloadBase: URL?
    public let allowDownload: Bool
    private var whisper: WhisperKit?
    private var prepareTask: Task<WhisperBox, Error>?

    public init(
        languageHint: String? = nil,
        modelName: String = WhisperKitEngine.recommendedDefaultVariant,
        downloadBase: URL? = nil,
        allowDownload: Bool = true
    ) {
        self.modelName = modelName
        self.languageHint = languageHint
        self.downloadBase = downloadBase
        self.allowDownload = allowDownload
    }

    public func prepare() async throws {
        _ = try await loadedWhisper()
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        let whisper = try await loadedWhisper()
        return WhisperSpeechSession(
            whisper: whisper,
            languageHint: languageHint,
            vocabulary: vocabulary
        )
    }

    private func loadedWhisper() async throws -> WhisperKit {
        if let whisper { return whisper }
        if let prepareTask { return (try await prepareTask.value).value }
        let model = modelName
        let downloadBase = self.downloadBase
        let allowDownload = self.allowDownload
        let task = Task<WhisperBox, Error> {
            let loaded = try await WhisperKit(
                model: model,
                downloadBase: downloadBase,
                verbose: false,
                prewarm: true,
                load: true,
                download: allowDownload
            )
            return WhisperBox(value: loaded)
        }
        prepareTask = task
        do {
            let loaded = (try await task.value).value
            whisper = loaded
            prepareTask = nil
            Log.speech.info("WhisperKit model loaded: \(model, privacy: .public)")
            return loaded
        } catch {
            prepareTask = nil
            throw SpeechError.notPrepared("Couldn't load the WhisperKit model: \(error.localizedDescription)")
        }
    }
}

public final class WhisperSpeechSession: SpeechSession, @unchecked Sendable {
    private let whisper: WhisperKit
    private let languageHint: String?
    private let vocabulary: [String]
    private let lock = NSLock()
    private var samples: [Float] = []
    private var cancelled = false
    private var finished = false
    public let partials: AsyncStream<String>
    private let partialsContinuation: AsyncStream<String>.Continuation

    init(whisper: WhisperKit, languageHint: String?, vocabulary: [String]) {
        self.whisper = whisper
        self.languageHint = languageHint
        self.vocabulary = vocabulary
        var continuation: AsyncStream<String>.Continuation!
        self.partials = AsyncStream<String> { continuation = $0 }
        self.partialsContinuation = continuation
    }

    public func feed(_ newSamples: [Float]) async {
        guard !newSamples.isEmpty else { return }
        appendSamples(newSamples)
    }

    public func finish() async throws -> Transcript {
        let outcome = takeSamplesForFinish()
        defer { partialsContinuation.finish() }
        let audio = try outcome.get()
        guard audio.count >= 1600 else {
            throw SpeechError.emptyAudio
        }

        var promptTokens: [Int]?
        if let promptText = Self.promptText(for: vocabulary),
           let tokenizer = whisper.tokenizer {
            let specialBegin = tokenizer.specialTokens.specialTokenBegin
            let encoded = tokenizer.encode(text: promptText).filter { $0 < specialBegin }
            if !encoded.isEmpty {
                promptTokens = Array(encoded.prefix(128))
            }
        }

        let options = DecodingOptions(
            task: .transcribe,
            language: languageHint,
            usePrefillPrompt: languageHint != nil || promptTokens != nil,
            detectLanguage: languageHint == nil,
            skipSpecialTokens: true,
            withoutTimestamps: true,
            promptTokens: promptTokens,
            chunkingStrategy: .vad
        )

        do {
            let results = try await whisper.transcribe(audioArray: audio, decodeOptions: options)
            let text = results
                .map { $0.text }
                .joined(separator: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            partialsContinuation.yield(text)
            return Transcript(text: text, language: languageHint)
        } catch let error as SpeechError {
            throw error
        } catch {
            throw SpeechError.other("WhisperKit couldn't transcribe this audio: \(error.localizedDescription)")
        }
    }

    public func cancel() async {
        markCancelled()
        partialsContinuation.finish()
    }

    private func appendSamples(_ newSamples: [Float]) {
        lock.withLock {
            if !cancelled && !finished {
                samples.append(contentsOf: newSamples)
            }
        }
    }

    private func takeSamplesForFinish() -> Result<[Float], SpeechError> {
        lock.withLock {
            if cancelled { return .failure(.cancelled) }
            if finished { return .failure(.other("This speech session already finished.")) }
            finished = true
            let audio = samples
            samples.removeAll(keepingCapacity: false)
            return .success(audio)
        }
    }

    private func markCancelled() {
        lock.withLock {
            cancelled = true
            finished = true
            samples.removeAll(keepingCapacity: false)
        }
    }

    static func promptText(for vocabulary: [String]) -> String? {
        let terms = CloudSpeechSupport.cleanedTerms(vocabulary, limit: 30, maxLength: 48)
        guard !terms.isEmpty else { return nil }
        return "Vocabulary: " + terms.joined(separator: ", ")
    }
}
