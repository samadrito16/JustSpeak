import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum ChatError: Error, LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case invalidConfiguration(String)
    case transport(String)
    case http(Int, String)
    case invalidResponse(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        case .invalidConfiguration(let message): return message
        case .transport(let message): return message
        case .http(let status, let message): return "AI service returned HTTP \(status): \(message)"
        case .invalidResponse(let message): return "Unexpected AI response: \(message)"
        case .emptyResponse: return "The AI service returned an empty response."
        }
    }
}

/// A small text-completion model. Used only for cleanup and explicit text transforms.
public protocol ChatClient: Sendable {
    var name: String { get }
    func complete(system: String, user: String, maxTokens: Int) async throws -> String
}

public enum ModelOutput {
    /// Removes surrounding whitespace, BOMs, and markdown code fences that some models wrap around answers.
    public static func clean(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```") else { return text }
        let lines = text.components(separatedBy: "\n")
        guard lines.count >= 2, let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") else {
            return text
        }
        let inner = lines.dropFirst().dropLast().joined(separator: "\n")
        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

#if canImport(FoundationModels)
/// Apple's on-device Foundation Models model, when Apple Intelligence is available.
public struct FoundationModelsChatClient: ChatClient, Sendable {
    public let name = "on-device"

    public init() {}

    public static var isAvailable: Bool {
        SystemLanguageModel.default.isAvailable
    }

    public static var availabilityDescription: String {
        switch SystemLanguageModel.default.availability {
        case .available:
            return "Available"
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return "Unavailable (Mac not eligible for Apple Intelligence)"
            case .appleIntelligenceNotEnabled:
                return "Unavailable (enable Apple Intelligence in System Settings › Apple Intelligence & Siri)"
            case .modelNotReady:
                return "Unavailable (on-device model is downloading or preparing)"
            @unknown default:
                return "Unavailable (\(String(describing: reason)))"
            }
        @unknown default:
            return "Unavailable"
        }
    }

    public func complete(system: String, user: String, maxTokens: Int) async throws -> String {
        guard Self.isAvailable else {
            throw ChatError.unavailable("Apple Intelligence is not available on this Mac.")
        }
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: system)
        let options = GenerationOptions(temperature: 0.1, maximumResponseTokens: maxTokens)
        do {
            let response = try await session.respond(to: user, options: options)
            let text = ModelOutput.clean(response.content)
            guard !text.isEmpty else { throw ChatError.emptyResponse }
            return text
        } catch let error as ChatError {
            throw error
        } catch {
            throw ChatError.transport(error.localizedDescription)
        }
    }
}
#endif

/// An OpenAI-compatible `/chat/completions` client for a small cloud cleanup model.
public struct CloudChatClient: ChatClient, Sendable {
    public let name = "cloud"
    public let baseURL: String
    public let model: String
    private let apiKey: String

    public init(baseURL: String, apiKey: String, model: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }

    /// Returns nil when no key or model is configured for the target provider (or globally).
    public static func configured(settings: AppSettings, secrets: any SecretStore) -> CloudChatClient? {
        if case .cloud(let provider, let model) = settings.globalTextModel,
           let direct = configured(provider: provider, model: model, baseURL: nil, secrets: secrets, settings: settings) {
            return direct
        }
        // Try saved detected keys that support text processing and have a selected model.
        for info in settings.detectedKeys where info.provider.supportsTextProcessing {
            let model = info.selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !model.isEmpty,
               let key = secrets.secret(for: info.provider, allowLegacyFallback: info.secretKey == .cloudCleanup),
               !key.isEmpty {
                return CloudChatClient(
                    baseURL: info.baseURL,
                    apiKey: key,
                    model: model
                )
            }
        }
        // Fall back to legacy single-key configuration only if both baseURL and model are set.
        guard let key = secrets.secret(for: .cloudCleanup)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            return nil
        }
        let baseURL = settings.cloudCleanupBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = settings.cloudCleanupModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseURL.isEmpty, !model.isEmpty else { return nil }
        return CloudChatClient(
            baseURL: baseURL,
            apiKey: key,
            model: model
        )
    }

    public static func configured(
        provider: APIProviderKind,
        model: String?,
        baseURL: String? = nil,
        secrets: any SecretStore,
        settings: AppSettings
    ) -> CloudChatClient? {
        guard provider.supportsTextProcessing else { return nil }
        let isLegacyProvider = settings.detectedKeys.contains { $0.provider == provider && $0.secretKey == .cloudCleanup }
        guard let key = secrets.secret(for: provider, allowLegacyFallback: isLegacyProvider), !key.isEmpty else {
            return nil
        }
        let detected = settings.detectedKeys.first(where: { $0.provider == provider })
        let resolvedURL = (baseURL ?? detected?.baseURL ?? (provider == .custom ? settings.cloudCleanupBaseURL : provider.baseURL))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedModel = trimmedModel.isEmpty
            ? (detected?.selectedModel.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            : trimmedModel
        guard !resolvedURL.isEmpty, !resolvedModel.isEmpty else { return nil }
        return CloudChatClient(
            baseURL: resolvedURL,
            apiKey: key,
            model: resolvedModel
        )
    }

    public func endpointURL() throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ChatError.invalidConfiguration("Add a cloud AI base URL in Settings.")
        }
        let base = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        let endpoint = base.hasSuffix("/chat/completions") ? base : base + "/chat/completions"
        guard let url = URL(string: endpoint), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            throw ChatError.invalidConfiguration("The cloud AI base URL is not a valid URL.")
        }
        let isLocal = host == "localhost" || host == "127.0.0.1" || host == "::1"
        guard scheme == "https" || (scheme == "http" && isLocal) else {
            throw ChatError.invalidConfiguration("The cloud AI base URL must use https (http is only allowed for localhost).")
        }
        return url
    }

    public func complete(system: String, user: String, maxTokens: Int) async throws -> String {
        guard !apiKey.isEmpty else {
            throw ChatError.invalidConfiguration("Add a cloud AI API key in Settings.")
        }
        let url = try endpointURL()
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 16
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let payload: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "temperature": 0.1,
            "max_tokens": maxTokens,
            "stream": false,
        ]
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        } catch {
            throw ChatError.invalidConfiguration("Could not encode the AI request.")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw ChatError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ChatError.invalidResponse("No HTTP response.")
        }
        guard (200...299).contains(http.statusCode) else {
            let message = Self.errorMessage(from: data)
            throw ChatError.http(http.statusCode, message)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw ChatError.invalidResponse("Missing choices[0].message.content.")
        }
        let text = ModelOutput.clean(content)
        guard !text.isEmpty else { throw ChatError.emptyResponse }
        return text
    }

    private static func errorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
                return String(message.prefix(240))
            }
            if let message = json["message"] as? String {
                return String(message.prefix(240))
            }
        }
        let raw = String(data: data, encoding: .utf8) ?? ""
        return raw.isEmpty ? "Request failed." : String(raw.prefix(240))
    }
}
