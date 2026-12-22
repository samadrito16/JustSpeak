import Foundation

/// Soniox real-time streaming engine (cloud). Manual finalization is driven by the hotkey release.
/// The API key is read from the Keychain for every new session and sent only in the connection header.
public final class SonioxEngine: SpeechEngine, @unchecked Sendable {
    public static let endpoint = URL(string: "wss://stt-rt.soniox.com/transcribe-websocket")!

    public let languageMode: LanguageMode
    public let model: String
    private let apiKeyProvider: @Sendable () -> String?
    private let urlSession: URLSession

    public init(
        languageMode: LanguageMode = .hinglish,
        model: String,
        apiKeyProvider: @escaping @Sendable () -> String?
    ) {
        self.languageMode = languageMode
        self.model = model
        self.apiKeyProvider = apiKeyProvider
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        self.urlSession = URLSession(configuration: configuration)
    }

    public func prepare() async throws {
        guard let key = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw SpeechError.missingAPIKey(.soniox)
        }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SpeechError.other("Select or enter a Soniox model ID in AI Models.")
        }
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        guard let key = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw SpeechError.missingAPIKey(.soniox)
        }
        let selectedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selectedModel.isEmpty else {
            throw SpeechError.other("Select or enter a Soniox model ID in AI Models.")
        }
        var request = URLRequest(url: Self.endpoint)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let task = urlSession.webSocketTask(with: request)

        var config: [String: Any] = [
            "model": model,
            "audio_format": "pcm_s16le",
            "sample_rate": 16000,
            "num_channels": 1,
            "language_hints": Self.languageHints(for: languageMode),
            "enable_endpoint_detection": false,
            "enable_speaker_diarization": false,
        ]
        let terms = CloudSpeechSupport.cleanedTerms(vocabulary, limit: 50, maxLength: 64)
        if !terms.isEmpty {
            config["context"] = ["terms": terms]
        }
        let configData = try JSONSerialization.data(withJSONObject: config)
        guard let configJSON = String(data: configData, encoding: .utf8) else {
            throw SpeechError.connectionFailed("Couldn't encode the Soniox configuration.")
        }

        let session = SonioxSpeechSession(
            task: task,
            configJSON: configJSON,
            language: languageMode.rawValue
        )
        try await session.start()
        return session
    }

    static func languageHints(for mode: LanguageMode) -> [String] {
        switch mode {
        case .english: return ["en"]
        case .hinglish: return ["en", "hi"]
        case .benglish: return ["en", "bn"]
        }
    }
}

enum CloudSpeechSupport {
    static func cleanedTerms(_ terms: [String], limit: Int, maxLength: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in terms {
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, term.count <= maxLength else { continue }
            if seen.insert(term.lowercased()).inserted {
                result.append(term)
            }
            if result.count >= limit { break }
        }
        return result
    }

    static func pcmBase64(from samples: [Float]) -> String {
        AudioMath.pcm16LE(from: samples).base64EncodedString()
    }

    static func closeDescription(for task: URLSessionWebSocketTask) -> String {
        let code = task.closeCode.rawValue
        var parts: [String] = []
        if code != 0 {
            parts.append("WebSocket closed (code \(code))")
        }
        if let reason = task.closeReason, let text = String(data: reason, encoding: .utf8), !text.isEmpty {
            parts.append(text)
        }
        return parts.joined(separator: ": ")
    }
}

/// One Soniox stream. Actor isolation keeps WebSocket sends ordered and transcript state consistent.
public actor SonioxSpeechSession: SpeechSession {
    public nonisolated let partials: AsyncStream<String>
    private nonisolated let partialsContinuation: AsyncStream<String>.Continuation

    private let task: URLSessionWebSocketTask
    private let configJSON: String
    private let language: String

    private var receiveTask: Task<Void, Never>?
    private var finalTokens: [String] = []
    private var interimTokens: [String] = []
    private var finReceived = false
    private var streamFinished = false
    private var closing = false
    private var closed = false
    private var cancelled = false
    private var terminalError: SpeechError?

    private var finWaiter: CheckedContinuation<Void, Error>?
    private var finishedWaiter: CheckedContinuation<Void, Error>?
    private var finTimeoutTask: Task<Void, Never>?
    private var finishedTimeoutTask: Task<Void, Never>?

    init(task: URLSessionWebSocketTask, configJSON: String, language: String) {
        self.task = task
        self.configJSON = configJSON
        self.language = language
        var continuation: AsyncStream<String>.Continuation!
        self.partials = AsyncStream<String> { continuation = $0 }
        self.partialsContinuation = continuation
    }

    public func start() async throws {
        task.resume()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop()
        }
        do {
            try await task.send(.string(configJSON))
        } catch {
            let failure = SpeechError.connectionFailed(Self.describe(error, task: task))
            await fail(failure)
            throw failure
        }
    }

    public func feed(_ samples: [Float]) async {
        guard !samples.isEmpty, !closing, !closed, !cancelled else { return }
        if let terminalError {
            _ = terminalError
            return
        }
        let data = AudioMath.pcm16LE(from: samples)
        do {
            try await task.send(.data(data))
        } catch {
            let failure = SpeechError.connectionFailed(Self.describe(error, task: task))
            await fail(failure)
        }
    }

    public func finish() async throws -> Transcript {
        guard !cancelled else { throw SpeechError.cancelled }
        guard !closing else { throw SpeechError.other("This session is already finishing.") }
        closing = true
        defer { partialsContinuation.finish() }

        if let terminalError {
            closeSocket()
            throw terminalError
        }

        // A short trailing silence helps manual finalization accuracy.
        let silence = [Float](repeating: 0, count: 3200)
        if terminalError == nil {
            do {
                try await task.send(.data(AudioMath.pcm16LE(from: silence)))
                try await task.send(.string(#"{"type":"finalize"}"#))
            } catch {
                let failure = SpeechError.connectionFailed(Self.describe(error, task: task))
                await fail(failure)
            }
        }
        if let terminalError {
            closeSocket()
            throw terminalError
        }

        do {
            try await waitForFin(timeout: 8)
        } catch {
            closeSocket()
            throw error
        }

        // Gracefully end the stream and read until the finished response, bounded so a stuck socket
        // can't hold the transcript hostage after <fin> already arrived.
        do {
            try await task.send(.string(""))
        } catch {
            // The transcript is already final; a failed end frame is not worth discarding it.
        }
        try? await waitForFinished(timeout: 1.2)
        closeSocket()

        let text = finalTokens.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return Transcript(text: text, language: language)
    }

    public func cancel() async {
        guard !cancelled else { return }
        cancelled = true
        closing = true
        closed = true
        closeSocket()
        receiveTask?.cancel()
        partialsContinuation.finish()
        resumeFin(.failure(SpeechError.cancelled))
        resumeFinished(.failure(SpeechError.cancelled))
    }

    // MARK: Receive loop

    private func receiveLoop() async {
        while !Task.isCancelled && !closed {
            do {
                let message = try await task.receive()
                switch message {
                case .string(let text):
                    handle(text: text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        handle(text: text)
                    }
                @unknown default:
                    break
                }
            } catch {
                handleSocketEnd(error)
                break
            }
        }
    }

    private func handle(text: String) {
        guard !closed, !cancelled else { return }
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Log.speech.error("Soniox sent unreadable JSON")
            return
        }

        if let errorCode = json["error_code"] as? Int {
            let errorType = json["error_type"] as? String ?? "error"
            let message = json["error_message"] as? String ?? "Soniox error \(errorCode)"
            let failure: SpeechError
            if errorCode == 401 || errorCode == 403 {
                failure = .server("Authentication failed (\(errorCode)): \(message)")
            } else if errorCode == 402 || errorCode == 429 {
                failure = .server("\(message) [\(errorType)]")
            } else {
                failure = .server("\(message) [\(errorType)]")
            }
            failFromReceive(failure)
            return
        }

        var sawFinMarker = false
        if let tokens = json["tokens"] as? [[String: Any]] {
            var newFinal: [String] = []
            var newInterim: [String] = []
            for token in tokens {
                guard let tokenText = token["text"] as? String else { continue }
                if tokenText == "<fin>" {
                    sawFinMarker = true
                    continue
                }
                let isFinal = (token["is_final"] as? Bool) ?? false
                if isFinal {
                    newFinal.append(tokenText)
                } else {
                    newInterim.append(tokenText)
                }
            }
            finalTokens.append(contentsOf: newFinal)
            interimTokens = newInterim
            if !finReceived {
                let partial = (finalTokens + interimTokens).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                if !partial.isEmpty {
                    partialsContinuation.yield(partial)
                } else if !newFinal.isEmpty {
                    partialsContinuation.yield("")
                }
            }
        }

        if sawFinMarker {
            finReceived = true
            interimTokens.removeAll()
            finTimeoutTask?.cancel()
            resumeFin(.success(()))
        }

        if (json["finished"] as? Bool) == true {
            streamFinished = true
            interimTokens.removeAll()
            finishedTimeoutTask?.cancel()
            resumeFinished(.success(()))
            if !finReceived {
                // A finished stream without a finalize marker still has all final tokens.
                resumeFin(.success(()))
            }
            if closing {
                closed = true
                partialsContinuation.finish()
            }
        }
    }

    private func handleSocketEnd(_ error: Error?) {
        guard !closed, !cancelled else { return }
        closed = true
        let detail = error.map { Self.describe($0, task: task) } ?? "Socket closed."
        if closing && finReceived && (finReceived || streamFinished) {
            // Receiving close after we finalized and sent the end frame is normal.
            resumeFinished(.success(()))
            if finWaiter != nil { resumeFin(.success(())) }
            partialsContinuation.finish()
            return
        }
        let failure: SpeechError
        if closing && finReceived {
            failure = .connectionFailed("Connection closed after finalization: \(detail)")
        } else {
            failure = .connectionFailed(detail)
        }
        if terminalError == nil { terminalError = failure }
        resumeFin(.failure(failure))
        resumeFinished(.failure(failure))
        partialsContinuation.finish()
    }

    private func fail(_ error: SpeechError) async {
        guard terminalError == nil else { return }
        terminalError = error
        resumeFin(.failure(error))
        resumeFinished(.failure(error))
    }

    private func failFromReceive(_ error: SpeechError) {
        guard terminalError == nil else { return }
        terminalError = error
        resumeFin(.failure(error))
        resumeFinished(.failure(error))
    }

    // MARK: Waiters

    private func waitForFin(timeout: Double) async throws {
        if finReceived { return }
        if let terminalError { throw terminalError }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            finWaiter = continuation
            finTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.timeoutFin()
            }
        }
    }

    private func timeoutFin() {
        finTimeoutTask = nil
        guard finWaiter != nil else { return }
        resumeFin(.failure(SpeechError.timeout("Soniox didn't finalize the transcript in time.")))
    }

    private func resumeFin(_ result: Result<Void, Error>) {
        finTimeoutTask?.cancel()
        finTimeoutTask = nil
        guard let waiter = finWaiter else { return }
        finWaiter = nil
        switch result {
        case .success: waiter.resume()
        case .failure(let error): waiter.resume(throwing: error)
        }
    }

    private func waitForFinished(timeout: Double) async throws {
        if streamFinished { return }
        if let terminalError { throw terminalError }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            finishedWaiter = continuation
            finishedTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.timeoutFinished()
            }
        }
    }

    private func timeoutFinished() {
        finishedTimeoutTask = nil
        guard finishedWaiter != nil else { return }
        resumeFinished(.failure(SpeechError.timeout("Soniox stream end timed out.")))
    }

    private func resumeFinished(_ result: Result<Void, Error>) {
        finishedTimeoutTask?.cancel()
        finishedTimeoutTask = nil
        guard let waiter = finishedWaiter else { return }
        finishedWaiter = nil
        switch result {
        case .success: waiter.resume()
        case .failure(let error): waiter.resume(throwing: error)
        }
    }

    private func closeSocket() {
        closed = true
        receiveTask?.cancel()
        task.cancel(with: .normalClosure, reason: nil)
    }

    private static func describe(_ error: Error, task: URLSessionWebSocketTask) -> String {
        let close = CloudSpeechSupport.closeDescription(for: task)
        let message = error.localizedDescription
        if close.isEmpty { return message }
        return "\(message) (\(close))"
    }
}
