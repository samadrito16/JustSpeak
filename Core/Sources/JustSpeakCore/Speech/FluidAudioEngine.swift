import FluidAudio
import Foundation

/// Local TDT engine via FluidAudio (Parakeet v3/v2/Ultra/Redux, Bark 3.0, Phonon-2/2.5, etc.).
public actor FluidAudioEngine: SpeechEngine {
    public let version: AsrModelVersion
    public let allowDownload: Bool
    private var manager: AsrManager?
    private var prepareTask: Task<AsrManager, Error>?

    public init(version: AsrModelVersion = .v3, allowDownload: Bool = true) {
        self.version = version
        self.allowDownload = allowDownload
    }

    public func prepare() async throws {
        _ = try await loadedManager()
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        let manager = try await loadedManager()
        return FluidSpeechSession(manager: manager, version: version, vocabulary: vocabulary)
    }

    private func loadedManager() async throws -> AsrManager {
        if let manager { return manager }
        if let prepareTask { return try await prepareTask.value }
        let version = self.version
        let allowDownload = self.allowDownload
        if !allowDownload && !AsrModels.modelsExist(
            at: AsrModels.defaultCacheDirectory(for: version),
            version: version,
            encoderPrecision: .int8
        ) {
            throw SpeechError.notPrepared("This local speech model isn't downloaded on disk.")
        }
        let task = Task<AsrManager, Error> {
            let models = try await AsrModels.downloadAndLoad(
                version: version,
                encoderPrecision: .int8
            )
            let manager = AsrManager(config: .default, models: models)
            // Run one dummy pass at launch so Core ML / ANE graphs compile before the first real dictation.
            var warmupState = try TdtDecoderState()
            let dummy = [Float](repeating: 0, count: 16_000)
            _ = try? await manager.transcribe(dummy, decoderState: &warmupState, language: nil)
            return manager
        }
        prepareTask = task
        do {
            let loaded = try await task.value
            manager = loaded
            prepareTask = nil
            Log.speech.info("FluidAudio TDT model loaded: \(String(describing: version), privacy: .public)")
            return loaded
        } catch {
            prepareTask = nil
            throw SpeechError.notPrepared("Couldn't load the local speech model: \(error.localizedDescription)")
        }
    }
}

/// One Parakeet utterance. Audio is buffered until key-up, then decoded in one pass with decoder-state
/// vocabulary biasing applied through FluidAudio's v3-family custom vocabulary path.
public final class FluidSpeechSession: SpeechSession, @unchecked Sendable {
    private let manager: AsrManager
    private let version: AsrModelVersion
    private let vocabulary: [String]
    private let lock = NSLock()
    private var samples: [Float] = []
    private var cancelled = false
    private var finished = false
    public let partials: AsyncStream<String>
    private let partialsContinuation: AsyncStream<String>.Continuation

    init(manager: AsrManager, version: AsrModelVersion = .v3, vocabulary: [String]) {
        self.manager = manager
        self.version = version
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
        // Parakeet's ASR guard requires at least 0.3s (4,800 samples at 16 kHz); pad short clips cleanly.
        let paddedAudio = Self.padIfNeeded(audio, minimumSamples: 4800)

        if version.isV3Family {
            let terms = Self.cleanedVocabulary(vocabulary)
            await manager.setCustomVocabulary(terms.map { CustomVocabularyTerm(text: $0) })
        }

        do {
            var state = try TdtDecoderState()
            let result = try await manager.transcribe(paddedAudio, decoderState: &state, language: nil)
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            partialsContinuation.yield(text)
            return Transcript(text: text, language: "en")
        } catch let error as SpeechError {
            throw error
        } catch {
            throw SpeechError.other("Parakeet couldn't transcribe this audio: \(error.localizedDescription)")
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

    static func cleanedVocabulary(_ vocabulary: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in vocabulary {
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard term.count >= 2, term.count <= 64 else { continue }
            let key = term.lowercased()
            if seen.insert(key).inserted {
                result.append(term)
            }
            if result.count >= 50 { break }
        }
        return result
    }

    static func padIfNeeded(_ samples: [Float], minimumSamples: Int) -> [Float] {
        guard samples.count < minimumSamples else { return samples }
        return samples + [Float](repeating: 0, count: minimumSamples - samples.count)
    }
}
