import Foundation

/// Cloud speech-to-text engine for OpenAI (`/v1/audio/transcriptions`) and Groq (`/openai/v1/audio/transcriptions`).
public final class OpenAICompatibleSTTEngine: SpeechEngine, @unchecked Sendable {
    public let engineID: SpeechEngineID
    public let providerName: String
    public let baseURL: String
    public let model: String
    public let languageMode: LanguageMode
    private let apiKeyProvider: @Sendable () -> String?

    public init(
        engineID: SpeechEngineID,
        providerName: String,
        baseURL: String,
        model: String,
        languageMode: LanguageMode,
        apiKeyProvider: @escaping @Sendable () -> String?
    ) {
        self.engineID = engineID
        self.providerName = providerName
        self.baseURL = baseURL
        self.model = model
        self.languageMode = languageMode
        self.apiKeyProvider = apiKeyProvider
    }

    public func prepare() async throws {
        guard let key = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw SpeechError.missingAPIKey(engineID)
        }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SpeechError.other("Select or enter a \(providerName) dictation model ID in AI Models.")
        }
    }

    public func makeSession(vocabulary: [String]) async throws -> any SpeechSession {
        guard let key = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw SpeechError.missingAPIKey(engineID)
        }
        let endpoint = try endpointURL()
        let model = self.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw SpeechError.other("Select or enter a \(providerName) dictation model ID in AI Models.")
        }
        let languageCode = self.languageHint
        let prompt = WhisperSpeechSession.promptText(for: vocabulary)

        return BufferedSpeechSession(language: languageCode ?? "auto", vocabulary: vocabulary) { samples, _ in
            try await Self.transcribe(
                samples: samples,
                endpoint: endpoint,
                apiKey: key,
                model: model,
                language: languageCode,
                prompt: prompt
            )
        }
    }

    private var languageHint: String? {
        switch languageMode {
        case .english: return "en"
        case .hinglish: return "hi"
        case .benglish: return "bn"
        }
    }

    private func endpointURL() throws -> URL {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if !trimmed.hasSuffix("/audio/transcriptions") {
            trimmed += "/audio/transcriptions"
        }
        guard let url = URL(string: trimmed) else {
            throw SpeechError.connectionFailed("Invalid \(providerName) transcription endpoint URL.")
        }
        return url
    }

    private static func transcribe(
        samples: [Float],
        endpoint: URL,
        apiKey: String,
        model: String,
        language: String?,
        prompt: String?
    ) async throws -> String {
        let wavData = WAVFile.encode(samples: samples, sampleRate: 16000)
        let boundary = "JustSpeak-\(UUID().uuidString)"
        var body = Data()

        func appendField(name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n".utf8))

        appendField(name: "model", value: model)
        if let language, !language.isEmpty {
            appendField(name: "language", value: language)
        }
        if let prompt, !prompt.isEmpty {
            appendField(name: "prompt", value: prompt)
        }
        body.append(Data("--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SpeechError.connectionFailed("No HTTP response from transcription server.")
        }
        guard (200...299).contains(http.statusCode) else {
            let message = parseError(data) ?? "HTTP \(http.statusCode)"
            throw SpeechError.server(message)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw SpeechError.server("Missing transcription text in response.")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseError(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
            return String(message.prefix(240))
        }
        if let message = json["message"] as? String {
            return String(message.prefix(240))
        }
        return nil
    }
}
