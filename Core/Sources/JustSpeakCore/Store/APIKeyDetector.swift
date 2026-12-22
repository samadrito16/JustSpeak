import Foundation

public enum ProviderCategory: String, Codable, Sendable {
    case speech
    case cleanup
}

public enum APIProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case openai
    case groq
    case openrouter
    case gemini
    case together
    case mistral
    case soniox
    case sarvam
    case custom

    public static let speechProviders: [APIProviderKind] = [.soniox, .sarvam, .openai, .groq]
    public static let cleanupProviders: [APIProviderKind] = [.openai, .gemini, .groq, .openrouter, .mistral, .together, .custom]

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openai: return "OpenAI"
        case .groq: return "Groq"
        case .openrouter: return "OpenRouter"
        case .gemini: return "Google Gemini"
        case .together: return "Together AI"
        case .mistral: return "Mistral"
        case .soniox: return "Soniox"
        case .sarvam: return "Sarvam AI"
        case .custom: return "Custom OpenAI-Compatible"
        }
    }

    public var supportsSpeechRecognition: Bool {
        switch self {
        case .soniox, .sarvam, .openai, .groq: return true
        default: return false
        }
    }

    public var supportsTextProcessing: Bool {
        switch self {
        case .soniox, .sarvam: return false
        default: return true
        }
    }

    public var category: ProviderCategory {
        switch self {
        case .soniox, .sarvam: return .speech
        default: return .cleanup
        }
    }

    public var secretKey: SecretKey {
        switch self {
        case .soniox: return .soniox
        case .sarvam: return .sarvam
        case .openai: return .openai
        case .gemini: return .gemini
        case .groq: return .groq
        case .openrouter: return .openrouter
        case .together: return .together
        case .mistral: return .mistral
        case .custom: return .custom
        }
    }

    public var baseURL: String {
        switch self {
        case .openai: return "https://api.openai.com/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .together: return "https://api.together.xyz/v1"
        case .mistral: return "https://api.mistral.ai/v1"
        case .soniox: return "https://api.soniox.com/v1"
        case .sarvam: return "https://api.sarvam.ai"
        case .custom: return ""
        }
    }
}

public struct DetectedKeyInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: String { secretKey.rawValue }
    public var secretKey: SecretKey
    public var provider: APIProviderKind
    public var baseURL: String
    public var selectedModel: String
    public var availableModels: [String]
    public var selectedSpeechModel: String
    public var availableSpeechModels: [String]
    public var verified: Bool
    public var statusNote: String?
    public var updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case secretKey, provider, baseURL, selectedModel, availableModels
        case selectedSpeechModel, availableSpeechModels, verified, statusNote, updatedAt
    }

    public init(
        secretKey: SecretKey,
        provider: APIProviderKind,
        baseURL: String,
        selectedModel: String,
        availableModels: [String],
        selectedSpeechModel: String = "",
        availableSpeechModels: [String] = [],
        verified: Bool,
        statusNote: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.secretKey = secretKey
        self.provider = provider
        self.baseURL = baseURL
        self.selectedModel = selectedModel
        self.availableModels = availableModels
        self.availableSpeechModels = availableSpeechModels
        if !selectedSpeechModel.isEmpty {
            self.selectedSpeechModel = selectedSpeechModel
        } else {
            self.selectedSpeechModel = availableSpeechModels.first ?? ""
        }
        self.verified = verified
        self.statusNote = statusNote
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        secretKey = try c.decode(SecretKey.self, forKey: .secretKey)
        provider = try c.decode(APIProviderKind.self, forKey: .provider)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        selectedModel = try c.decode(String.self, forKey: .selectedModel)
        availableModels = try c.decodeIfPresent([String].self, forKey: .availableModels) ?? []
        availableSpeechModels = try c.decodeIfPresent([String].self, forKey: .availableSpeechModels) ?? []
        let decodedSelectedSpeech = try c.decodeIfPresent(String.self, forKey: .selectedSpeechModel) ?? ""
        selectedSpeechModel = decodedSelectedSpeech.isEmpty ? (availableSpeechModels.first ?? "") : decodedSelectedSpeech
        verified = try c.decodeIfPresent(Bool.self, forKey: .verified) ?? false
        statusNote = try c.decodeIfPresent(String.self, forKey: .statusNote)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

public enum APIKeyDetectionError: Error, LocalizedError, Equatable, Sendable {
    case emptyKey
    case unrecognizedKey(String)
    case invalidKey(String)
    case invalidBaseURL(String)

    public var errorDescription: String? {
        switch self {
        case .emptyKey:
            return "Paste an API key first."
        case .unrecognizedKey(let message):
            return message
        case .invalidKey(let message):
            return message
        case .invalidBaseURL(let message):
            return message
        }
    }
}

public protocol APIProbeTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionProbeTransport: APIProbeTransport, Sendable {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }
}

/// Auto-detects the provider for an API key and fetches available models under that key.
public struct APIKeyDetector: Sendable {
    private let transport: any APIProbeTransport

    public init(transport: any APIProbeTransport = URLSessionProbeTransport()) {
        self.transport = transport
    }

    /// Trims whitespace, surrounding quotes, and any accidental `Bearer ` prefix.
    public static func sanitizeKey(_ rawKey: String) -> String {
        var key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        key = key.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”"))
        if key.lowercased().hasPrefix("bearer ") {
            key = String(key.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return key
    }

    /// Fast offline prefix heuristic. Returns nil when a key format is shared or ambiguous.
    public static func guessProvider(from rawKey: String) -> APIProviderKind? {
        let key = sanitizeKey(rawKey)
        guard !key.isEmpty else { return nil }
        if key.hasPrefix("sk-or-") { return .openrouter }
        if key.hasPrefix("gsk_") { return .groq }
        if key.hasPrefix("AIza") { return .gemini }
        if key.hasPrefix("sk-proj-") || key.hasPrefix("sk-svcacct-") || key.hasPrefix("sk-") {
            return .openai
        }
        return nil
    }

    public func detect(rawKey: String, provider: APIProviderKind? = nil, customBaseURL: String? = nil) async throws -> DetectedKeyInfo {
        let key = Self.sanitizeKey(rawKey)
        guard !key.isEmpty else { throw APIKeyDetectionError.emptyKey }

        if provider == .custom {
            let trimmedURL = customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmedURL.isEmpty else {
                throw APIKeyDetectionError.invalidBaseURL("Enter your OpenAI-compatible base URL.")
            }
            return try await probeCustomOpenAICompatible(key: key, baseURL: trimmedURL)
        }

        if let provider {
            return try await probeGuessedProvider(provider, key: key)
        }

        if let customBaseURL {
            let trimmedURL = customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedURL.isEmpty {
                return try await probeCustomOpenAICompatible(key: key, baseURL: trimmedURL)
            }
        }

        if let guessed = Self.guessProvider(from: key) {
            return try await probeGuessedProvider(guessed, key: key)
        }

        // Ambiguous format (e.g. Soniox, Sarvam, Gemini, Mistral, Together): probe supported providers.
        return try await probeAmbiguousKey(key: key)
    }

    public func refreshModels(for info: DetectedKeyInfo, rawKey: String) async throws -> DetectedKeyInfo {
        let key = Self.sanitizeKey(rawKey)
        guard !key.isEmpty else { throw APIKeyDetectionError.emptyKey }
        if info.provider == .custom {
            return try await probeCustomOpenAICompatible(key: key, baseURL: info.baseURL, preferredSelection: info.selectedModel)
        }
        return try await probeGuessedProvider(info.provider, key: key, preferredSelection: info.selectedModel)
    }

    // MARK: Probing

    private func probeCustomOpenAICompatible(
        key: String,
        baseURL: String,
        preferredSelection: String? = nil
    ) async throws -> DetectedKeyInfo {
        let normalized = Self.normalizeBaseURL(baseURL)
        guard let url = URL(string: normalized + "/models"),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              scheme == "https" || (scheme == "http" && (host == "localhost" || host == "127.0.0.1" || host == "::1")) else {
            throw APIKeyDetectionError.invalidBaseURL("Use a valid https:// URL (http is only allowed for localhost).")
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let (data, status) = try await transport.send(request)
        if status == 401 || status == 403 {
            throw APIKeyDetectionError.invalidKey("That key was rejected by \(host).")
        }
        guard (200...299).contains(status) else {
            throw APIKeyDetectionError.unrecognizedKey("Endpoint returned HTTP \(status).")
        }
        let models = Self.parseOpenAIModels(from: data, provider: .custom)
        let selected = preferredSelection.flatMap { models.contains($0) ? $0 : nil } ?? models.first ?? preferredSelection ?? ""
        return DetectedKeyInfo(
            secretKey: .custom,
            provider: .custom,
            baseURL: normalized,
            selectedModel: selected,
            availableModels: models,
            verified: true,
            statusNote: models.isEmpty ? "Connected — enter a model ID manually below." : nil
        )
    }

    private func probeGuessedProvider(
        _ provider: APIProviderKind,
        key: String,
        preferredSelection: String? = nil
    ) async throws -> DetectedKeyInfo {
        if provider == .sarvam {
            let status = try await probeSarvam(key: key)
            if status == 401 || status == 403 {
                throw APIKeyDetectionError.invalidKey("Sarvam rejected that API key.")
            }
            let verified = (200...499).contains(status) && status != 401 && status != 403 && status != 404
            let selected = preferredSelection ?? ""
            return DetectedKeyInfo(
                secretKey: .sarvam,
                provider: .sarvam,
                baseURL: provider.baseURL,
                selectedModel: selected,
                availableModels: [],
                selectedSpeechModel: selected,
                availableSpeechModels: [],
                verified: verified,
                statusNote: verified
                    ? "Verified — enter your Sarvam model ID manually below (API does not list models)."
                    : "Saved (couldn't verify online — enter a model ID manually below)"
            )
        }

        if provider == .gemini {
            return try await probeGemini(key: key, preferredSelection: preferredSelection)
        }

        guard let url = URL(string: provider.baseURL + "/models") else {
            throw APIKeyDetectionError.invalidBaseURL("Invalid provider URL.")
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        do {
            let (data, status) = try await transport.send(request)
            if status == 401 || status == 403 {
                throw APIKeyDetectionError.invalidKey("\(provider.displayName) rejected that API key.")
            }
            if (200...299).contains(status) {
                let models = provider == .soniox
                    ? Self.parseSonioxModels(from: data)
                    : Self.parseOpenAIModels(from: data, provider: provider)
                let speechModels = provider.supportsSpeechRecognition
                    ? (provider == .soniox ? models : Self.parseOpenAISpeechModels(from: data, provider: provider))
                    : []
                let selected = preferredSelection.flatMap { models.contains($0) ? $0 : nil } ?? models.first ?? preferredSelection ?? ""
                let selectedSpeech = speechModels.first ?? ""
                return DetectedKeyInfo(
                    secretKey: provider.secretKey,
                    provider: provider,
                    baseURL: provider.baseURL,
                    selectedModel: selected,
                    availableModels: models,
                    selectedSpeechModel: selectedSpeech,
                    availableSpeechModels: speechModels,
                    verified: true,
                    statusNote: models.isEmpty && speechModels.isEmpty ? "Connected — no models listed; enter a model ID manually." : nil
                )
            }
            return DetectedKeyInfo(
                secretKey: provider.secretKey,
                provider: provider,
                baseURL: provider.baseURL,
                selectedModel: preferredSelection ?? "",
                availableModels: [],
                selectedSpeechModel: preferredSelection ?? "",
                availableSpeechModels: [],
                verified: false,
                statusNote: "Detected \(provider.displayName) (HTTP \(status) fetching models — tap Refresh or enter a model ID)"
            )
        } catch let error as APIKeyDetectionError {
            throw error
        } catch {
            return DetectedKeyInfo(
                secretKey: provider.secretKey,
                provider: provider,
                baseURL: provider.baseURL,
                selectedModel: preferredSelection ?? "",
                availableModels: [],
                selectedSpeechModel: preferredSelection ?? "",
                availableSpeechModels: [],
                verified: false,
                statusNote: "Detected \(provider.displayName) (offline — tap Refresh or enter a model ID)"
            )
        }
    }

    private func probeAmbiguousKey(key: String) async throws -> DetectedKeyInfo {
        let candidates: [APIProviderKind] = [.gemini, .soniox, .sarvam, .openai, .mistral, .together]
        enum ProbeOutcome: Sendable {
            case match(DetectedKeyInfo)
            case authRejected
            case unreachable
        }

        let results = await withTaskGroup(of: ProbeOutcome.self) { group in
            for provider in candidates {
                group.addTask {
                    do {
                        let info = try await probeGuessedProvider(provider, key: key)
                        return info.verified ? .match(info) : .unreachable
                    } catch APIKeyDetectionError.invalidKey {
                        return .authRejected
                    } catch {
                        return .unreachable
                    }
                }
            }
            var collected: [ProbeOutcome] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected
        }

        for outcome in results {
            if case .match(let info) = outcome {
                return info
            }
        }
        let sawAuthReject = results.contains {
            if case .authRejected = $0 { return true }
            return false
        }
        if sawAuthReject {
            throw APIKeyDetectionError.invalidKey("No supported provider accepted this API key. Check the key or expand Custom URL below.")
        }
        throw APIKeyDetectionError.unrecognizedKey("Couldn't reach providers to auto-detect this key. Check your internet connection or expand Custom URL below.")
    }

    private func probeGemini(key: String, preferredSelection: String? = nil) async throws -> DetectedKeyInfo {
        let openAIURL = URL(string: APIProviderKind.gemini.baseURL + "/models")!
        var openAIRequest = URLRequest(url: openAIURL)
        openAIRequest.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let nativeURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!
        var nativeRequest = URLRequest(url: nativeURL)
        nativeRequest.setValue(key, forHTTPHeaderField: "x-goog-api-key")

        var lastStatus = 0
        var sawAuthRejection = false

        for request in [openAIRequest, nativeRequest] {
            do {
                let (data, status) = try await transport.send(request)
                lastStatus = status
                if (200...299).contains(status) {
                    let models = Self.parseGeminiModels(from: data)
                    let selected = preferredSelection.flatMap { models.contains($0) ? $0 : nil } ?? models.first ?? preferredSelection ?? ""
                    return DetectedKeyInfo(
                        secretKey: .gemini,
                        provider: .gemini,
                        baseURL: APIProviderKind.gemini.baseURL,
                        selectedModel: selected,
                        availableModels: models,
                        verified: true,
                        statusNote: models.isEmpty ? "Connected — no chat models listed; enter a model ID manually." : nil
                    )
                }
                if status == 400 || status == 401 || status == 403 {
                    // Google returns 400 (API_KEY_INVALID) or 401/403 for bad Gemini keys.
                    sawAuthRejection = true
                }
            } catch {
                // Try next endpoint or fall through to offline/error handling.
            }
        }

        if sawAuthRejection {
            throw APIKeyDetectionError.invalidKey("Google Gemini rejected that API key.")
        }
        return DetectedKeyInfo(
            secretKey: .gemini,
            provider: .gemini,
            baseURL: APIProviderKind.gemini.baseURL,
            selectedModel: preferredSelection ?? "",
            availableModels: [],
            verified: false,
            statusNote: lastStatus > 0
                ? "Detected Google Gemini (HTTP \(lastStatus) fetching models — tap Refresh or enter a model ID)"
                : "Detected Google Gemini (offline — tap Refresh or enter a model ID)"
        )
    }

    static func parseGeminiModels(from data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var rawIDs: [String] = []
        if let list = json["data"] as? [[String: Any]] {
            rawIDs = list.compactMap { $0["id"] as? String }
        } else if let list = json["models"] as? [[String: Any]] {
            rawIDs = list.compactMap { entry in
                if let methods = entry["supportedGenerationMethods"] as? [String],
                   !methods.contains("generateContent") {
                    return nil
                }
                return (entry["id"] as? String) ?? (entry["name"] as? String)
            }
        }
        return deduplicatePreservingOrder(
            rawIDs
                .map { $0.replacingOccurrences(of: "models/", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && isUsefulChatModel($0, provider: .gemini) }
        )
    }

    private func probeSarvam(key: String) async throws -> Int {
        guard let url = URL(string: "https://api.sarvam.ai/speech-to-text") else { return 0 }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "api-subscription-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        let (_, status) = try await transport.send(request)
        return status
    }

    // MARK: Model parsing

    static func parseOpenAIModels(from data: Data, provider: APIProviderKind) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var rawIDs: [String] = []
        if let list = json["data"] as? [[String: Any]] {
            rawIDs = list.compactMap { $0["id"] as? String }
        } else if let list = json["models"] as? [[String: Any]] {
            rawIDs = list.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
        }
        return deduplicatePreservingOrder(
            rawIDs
                .map { $0.replacingOccurrences(of: "models/", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && isUsefulChatModel($0, provider: provider) }
        )
    }

    static func parseSonioxModels(from data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["models"] as? [[String: Any]] ?? json["data"] as? [[String: Any]] else {
            return []
        }
        let ids = list.compactMap { $0["id"] as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && ($0.contains("stt-rt") || $0.contains("rt")) }
        return deduplicatePreservingOrder(ids)
    }

    static func parseOpenAISpeechModels(from data: Data, provider: APIProviderKind) -> [String] {
        guard provider == .openai || provider == .groq else { return [] }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] ?? json["models"] as? [[String: Any]] else {
            return []
        }
        let ids = list.compactMap { $0["id"] as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { id in
                let lower = id.lowercased()
                return lower.contains("whisper") || lower.contains("transcribe")
            }
        return deduplicatePreservingOrder(ids)
    }

    private static func isUsefulChatModel(_ id: String, provider: APIProviderKind) -> Bool {
        let lower = id.lowercased()
        let blockedFragments = [
            "embedding", "embed", "whisper", "tts", "dall-e", "image", "moderation",
            "audio", "realtime", "transcribe", "sora", "babbage", "davinci", "veo", "imagen",
            "aqa", "bisheng", "robotics", "computer-use", "deep-research",
        ]
        if blockedFragments.contains(where: { lower.contains($0) }) { return false }
        return true
    }

    private static func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    private static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/models") { trimmed = String(trimmed.dropLast("/models".count)) }
        if trimmed.hasSuffix("/chat/completions") { trimmed = String(trimmed.dropLast("/chat/completions".count)) }
        return trimmed
    }
}
