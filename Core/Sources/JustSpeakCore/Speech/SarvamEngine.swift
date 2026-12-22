import Foundation

/// Sarvam AI realtime streaming engine (cloud) using WebSockets with manual endpointing.
/// Keyterms are attached at connection time for dictionary/vocabulary boosting.
public final class SarvamEngine: SpeechEngine, @unchecked Sendable {
    public static let endpoint = URL(string: "wss://api.sarvam.ai/speech-to-text-realtime/ws")!

    public let languageMode: LanguageMode
    public let outputScript: OutputScript
    public let model: String
    private let apiKeyProvider: @Sendable () -> String?
    private let urlSession: URLSession

    public init(
        languageMode: LanguageMode = .hinglish,
        outputScript: OutputScript = .native,
        model: String,
        apiKeyProvider: @escaping @Sendable () -> String?
    ) {
        self.languageMode = languageMode
        self.outputScript = outputScript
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
            throw SpeechError.missingAPIKey(.sarvam)
        }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SpeechError.other("Enter a Sarvam model ID in AI Models.")
        }
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        guard let key = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw SpeechError.missingAPIKey(.sarvam)
        }
        let selectedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selectedModel.isEmpty else {
            throw SpeechError.other("Enter a Sarvam model ID in AI Models.")
        }
        guard var components = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false) else {
            throw SpeechError.connectionFailed("Couldn't build the Sarvam endpoint URL.")
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "language_code", value: languageMode == .benglish ? "bn-IN" : (languageMode == .hinglish ? "hi-IN" : "en-IN")),
            URLQueryItem(name: "model", value: selectedModel),
            URLQueryItem(name: "stream_type", value: "fast"),
            URLQueryItem(name: "mode", value: modeValue),
            URLQueryItem(name: "endpointing", value: "manual"),
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "16000"),
        ]
        let terms = CloudSpeechSupport.cleanedTerms(vocabulary, limit: 50, maxLength: 64)
        if !terms.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: terms),
           let json = String(data: data, encoding: .utf8) {
            items.append(URLQueryItem(name: "keyterms", value: json))
        }
        components.queryItems = items
        guard let url = components.url else {
            throw SpeechError.connectionFailed("Couldn't build the Sarvam request URL.")
        }

        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "api-subscription-key")
        let task = urlSession.webSocketTask(with: request)

        let session = SarvamSpeechSession(
            task: task,
            language: languageMode == .benglish ? "bn-IN" : (languageMode == .hinglish ? "hi-IN" : "en-IN")
        )
        try await session.start()
        return session
    }

    private var modeValue: String {
        switch languageMode {
        case .english:
            return "transcribe"
        case .hinglish, .benglish:
            return outputScript == .latin ? "translit" : "codemix"
        }
    }
}

/// One Sarvam realtime stream. Audio is sent in 100 ms base64 `audio_input` frames. On key-up the
/// remaining audio is padded, `speech_end` + `flush` request one final transcript, and `end` closes the
/// session cleanly after `session.end`.
public actor SarvamSpeechSession: SpeechSession {
    private static let chunkSamples = 1600 // 100 ms at 16 kHz

    public nonisolated let partials: AsyncStream<String>
    private nonisolated let partialsContinuation: AsyncStream<String>.Continuation

    private let task: URLSessionWebSocketTask
    private let language: String

    private var receiveTask: Task<Void, Never>?
    private var pending: [Float] = []
    private var finals: [String] = []
    private var partialText = ""
    private var begun = false
    private var finishing = false
    private var closing = false
    private var closed = false
    private var cancelled = false
    private var terminalError: SpeechError?

    private var flushRequested = false
    private var flushFinalReceived = false
    private var sessionEnded = false

    private var beginWaiter: CheckedContinuation<Void, Error>?
    private var flushWaiter: CheckedContinuation<Void, Error>?
    private var endWaiter: CheckedContinuation<Void, Error>?
    private var beginTimeoutTask: Task<Void, Never>?
    private var flushTimeoutTask: Task<Void, Never>?
    private var endTimeoutTask: Task<Void, Never>?

    init(task: URLSessionWebSocketTask, language: String) {
        self.task = task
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
            try await task.send(.string(#"{"event":"speech_start"}"#))
        } catch {
            let failure = SpeechError.connectionFailed(Self.describe(error, task: task))
            fail(failure)
            throw failure
        }
        do {
            try await waitForBegin(timeout: 6)
        } catch {
            closeSocket()
            throw error
        }
    }

    public func feed(_ samples: [Float]) async {
        guard !samples.isEmpty, !finishing, !closed, !cancelled, terminalError == nil else { return }
        pending.append(contentsOf: samples)
        await flushFullChunks()
    }

    private func flushFullChunks() async {
        while pending.count >= Self.chunkSamples {
            let chunk = Array(pending.prefix(Self.chunkSamples))
            pending.removeFirst(Self.chunkSamples)
            if !(await sendAudio(chunk)) { return }
        }
    }

    private func sendAudio(_ samples: [Float]) async -> Bool {
        guard !samples.isEmpty else { return true }
        let payload: [String: Any] = [
            "event": "audio_input",
            "audio": CloudSpeechSupport.pcmBase64(from: samples),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else {
            return true
        }
        do {
            try await task.send(.string(text))
            return true
        } catch {
            let failure = SpeechError.connectionFailed(Self.describe(error, task: task))
            fail(failure)
            return false
        }
    }

    public func finish() async throws -> Transcript {
        guard !cancelled else { throw SpeechError.cancelled }
        guard !finishing else { throw SpeechError.other("This session is already finishing.") }
        finishing = true
        defer { partialsContinuation.finish() }

        if let terminalError {
            closeSocket()
            throw terminalError
        }

        // Send any buffered tail, padded to a full 100 ms frame, plus one short silence frame so the
        // service has clean trailing audio to finalize against.
        if !pending.isEmpty {
            var tail = pending
            pending.removeAll()
            if tail.count < Self.chunkSamples {
                tail.append(contentsOf: [Float](repeating: 0, count: Self.chunkSamples - tail.count))
            }
            _ = await sendAudio(tail)
        }
        _ = await sendAudio([Float](repeating: 0, count: Self.chunkSamples))

        if terminalError == nil {
            // Mark the flush before sending it so a final transcript arriving immediately is not missed.
            flushRequested = true
            do {
                try await task.send(.string(#"{"event":"speech_end"}"#))
                try await task.send(.string(#"{"event":"flush"}"#))
            } catch {
                let failure = SpeechError.connectionFailed(Self.describe(error, task: task))
                fail(failure)
            }
        }
        if let terminalError {
            closeSocket()
            throw terminalError
        }

        var flushTimedOut = false
        do {
            try await waitForFlushFinal(timeout: 8)
        } catch let error as SpeechError {
            if case .timeout = error {
                flushTimedOut = true
            } else {
                closeSocket()
                throw error
            }
        } catch {
            closeSocket()
            throw SpeechError.other(error.localizedDescription)
        }

        // Ask the server to end the session and wait briefly for session.end, as its protocol requires.
        closing = true
        do {
            try? await task.send(.string(#"{"event":"end"}"#))
            try? await waitForSessionEnd(timeout: 1.5)
        }
        closeSocket()

        let text = Self.joinedTranscript(finals)
        if flushTimedOut && text.isEmpty {
            throw SpeechError.timeout("Sarvam didn't return a final transcript in time.")
        }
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
        resumeBegin(.failure(SpeechError.cancelled))
        resumeFlush(.failure(SpeechError.cancelled))
        resumeEnd(.failure(SpeechError.cancelled))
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
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = json["event"] as? String else {
            return
        }

        switch event {
        case "session.begin":
            begun = true
            beginTimeoutTask?.cancel()
            resumeBegin(.success(()))

        case "transcript.partial":
            let text = (json["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            partialText = text
            let partial = Self.joinedTranscript(finals + (text.isEmpty ? [] : [text]))
            if !partial.isEmpty {
                partialsContinuation.yield(partial)
            }

        case "transcript.final":
            let text = (json["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                finals.append(text)
            }
            partialText = ""
            let combined = Self.joinedTranscript(finals)
            if !combined.isEmpty {
                partialsContinuation.yield(combined)
            }
            if flushRequested && !flushFinalReceived {
                flushFinalReceived = true
                flushTimeoutTask?.cancel()
                resumeFlush(.success(()))
            }

        case "session.end":
            sessionEnded = true
            closing = true
            endTimeoutTask?.cancel()
            resumeEnd(.success(()))

        case "error":
            let code = json["code"] as? String ?? "error"
            let message = json["message"] as? String ?? "Sarvam error"
            let isFatal = (json["is_fatal"] as? Bool) ?? true
            if isFatal {
                let failure = Self.mapServerError(code: code, message: message)
                fail(failure)
            } else {
                Log.speech.error("Sarvam non-fatal error: \(code, privacy: .public) \(message, privacy: .public)")
            }

        default:
            break
        }
    }

    private func handleSocketEnd(_ error: Error?) {
        guard !closed, !cancelled else { return }
        closed = true
        if closing && (sessionEnded || flushFinalReceived) {
            // Closing after session.end (or after the final transcript arrived) is expected.
            resumeEnd(.success(()))
            resumeFlush(.success(()))
            partialsContinuation.finish()
            return
        }
        let detail = error.map { Self.describe($0, task: task) } ?? CloudSpeechSupport.closeDescription(for: task)
        let failure: SpeechError = detail.isEmpty
            ? SpeechError.connectionFailed("Sarvam closed the connection.")
            : SpeechError.connectionFailed(detail)
        if terminalError == nil { terminalError = failure }
        resumeBegin(.failure(failure))
        resumeFlush(.failure(failure))
        resumeEnd(.failure(failure))
        partialsContinuation.finish()
    }

    private func fail(_ error: SpeechError) {
        guard terminalError == nil else { return }
        terminalError = error
        resumeBegin(.failure(error))
        resumeFlush(.failure(error))
        resumeEnd(.failure(error))
    }

    // MARK: Waiters

    private func waitForBegin(timeout: Double) async throws {
        if begun { return }
        if let terminalError { throw terminalError }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            beginWaiter = continuation
            beginTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.timeoutBegin()
            }
        }
    }

    private func timeoutBegin() {
        beginTimeoutTask = nil
        guard beginWaiter != nil else { return }
        resumeBegin(.failure(SpeechError.timeout("Sarvam didn't start the session in time.")))
    }

    private func resumeBegin(_ result: Result<Void, Error>) {
        beginTimeoutTask?.cancel()
        beginTimeoutTask = nil
        guard let waiter = beginWaiter else { return }
        beginWaiter = nil
        switch result {
        case .success: waiter.resume()
        case .failure(let error): waiter.resume(throwing: error)
        }
    }

    private func waitForFlushFinal(timeout: Double) async throws {
        if flushFinalReceived { return }
        if let terminalError { throw terminalError }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            flushWaiter = continuation
            flushTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.timeoutFlush()
            }
        }
    }

    private func timeoutFlush() {
        flushTimeoutTask = nil
        guard flushWaiter != nil else { return }
        resumeFlush(.failure(SpeechError.timeout("Sarvam didn't return a final transcript in time.")))
    }

    private func resumeFlush(_ result: Result<Void, Error>) {
        flushTimeoutTask?.cancel()
        flushTimeoutTask = nil
        guard let waiter = flushWaiter else { return }
        flushWaiter = nil
        switch result {
        case .success: waiter.resume()
        case .failure(let error): waiter.resume(throwing: error)
        }
    }

    private func waitForSessionEnd(timeout: Double) async throws {
        if sessionEnded { return }
        if let terminalError { throw terminalError }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            endWaiter = continuation
            endTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.timeoutEnd()
            }
        }
    }

    private func timeoutEnd() {
        endTimeoutTask = nil
        guard endWaiter != nil else { return }
        resumeEnd(.failure(SpeechError.timeout("Sarvam didn't confirm session end in time.")))
    }

    private func resumeEnd(_ result: Result<Void, Error>) {
        endTimeoutTask?.cancel()
        endTimeoutTask = nil
        guard let waiter = endWaiter else { return }
        endWaiter = nil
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

    // MARK: Helpers

    static func joinedTranscript(_ parts: [String]) -> String {
        parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func mapServerError(code: String, message: String) -> SpeechError {
        switch code {
        case "invalid_subscription_key":
            return .server("Authentication failed: \(message)")
        case "inactivity_timeout":
            return .timeout(message)
        default:
            return .server("\(message) [\(code)]")
        }
    }

    private static func describe(_ error: Error, task: URLSessionWebSocketTask) -> String {
        let close = CloudSpeechSupport.closeDescription(for: task)
        let message = error.localizedDescription
        if close.isEmpty { return message }
        return "\(message) (\(close))"
    }
}
