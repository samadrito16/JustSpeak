import Foundation

/// The result of a speech engine for one utterance.
public struct Transcript: Sendable, Equatable {
    public let text: String
    /// BCP-47-ish language code reported or requested for this transcript, if any.
    public let language: String?

    public init(text: String, language: String? = nil) {
        self.text = text
        self.language = language
    }
}

/// A speech-to-text engine. Prepare loads and warms models; sessions handle one utterance.
public protocol SpeechEngine: Sendable {
    func prepare() async throws
    func makeSession(vocabulary: [String]) async throws -> any SpeechSession
}

/// One utterance. Audio is 16 kHz mono Float32 samples.
public protocol SpeechSession: Sendable {
    var partials: AsyncStream<String> { get }
    func feed(_ samples: [Float]) async
    func finish() async throws -> Transcript
    func cancel() async
}

public enum SpeechEngineID: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case parakeet
    case whisperKit
    case soniox
    case sarvam
    case openaiWhisper
    case groqWhisper

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .parakeet: return "Parakeet (local)"
        case .whisperKit: return "WhisperKit (local)"
        case .soniox: return "Soniox (cloud)"
        case .sarvam: return "Sarvam (cloud)"
        case .openaiWhisper: return "OpenAI (cloud)"
        case .groqWhisper: return "Groq Whisper (cloud)"
        }
    }

    public var isLocal: Bool {
        switch self {
        case .auto, .parakeet, .whisperKit: return true
        case .soniox, .sarvam, .openaiWhisper, .groqWhisper: return false
        }
    }

    public var isCloud: Bool {
        switch self {
        case .soniox, .sarvam, .openaiWhisper, .groqWhisper: return true
        default: return false
        }
    }
}

/// Explicit dictation model choice that can select Auto, any local model by ID, or any cloud provider + model.
public enum DictationModelChoice: Codable, Hashable, Sendable {
    case auto
    case local(modelID: String)
    case cloud(provider: APIProviderKind, model: String)

    public var displayName: String {
        switch self {
        case .auto:
            return "Auto (recommended)"
        case .local(let modelID):
            return LocalModelCatalog.spec(id: modelID)?.name ?? modelID
        case .cloud(let provider, let model):
            return "\(provider.displayName) · \(model)"
        }
    }

    public var isCloud: Bool {
        if case .cloud = self { return true }
        return false
    }
}

/// Explicit AI text/cleanup model choice that can defer to defaults, disable AI, use on-device AI,
/// or target a specific cloud provider + model.
public enum TextModelChoice: Codable, Hashable, Sendable {
    case `default`
    case off
    case onDevice
    case cloud(provider: APIProviderKind, model: String)

    public var displayName: String {
        switch self {
        case .default:
            return "Default"
        case .off:
            return "Off (Rules only)"
        case .onDevice:
            return "Apple On-Device AI"
        case .cloud(let provider, let model):
            return "\(provider.displayName) · \(model)"
        }
    }
}

public enum LanguageMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case english
    case hinglish
    case benglish

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .english: return "English"
        case .hinglish: return "Hinglish"
        case .benglish: return "Benglish"
        }
    }

    public var detail: String {
        switch self {
        case .english: return "English dictation with Parakeet on the Neural Engine."
        case .hinglish: return "Hindi + English mixed speech."
        case .benglish: return "Bengali + English mixed speech."
        }
    }

    /// True when Parakeet TDT v3 (European languages only) can handle the mode.
    public var isEnglishOnly: Bool { self == .english }
}

public enum OutputScript: String, Codable, CaseIterable, Identifiable, Sendable {
    case native
    case latin

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .native: return "Native script"
        case .latin: return "English letters"
        }
    }

    public var detail: String {
        switch self {
        case .native: return "Hindi in Devanagari, Bengali in Bengali script, English words in Latin."
        case .latin: return "Romanized output, for example “mera naam Rahul hai”."
        }
    }
}

public enum SpeechError: Error, LocalizedError, Equatable, Sendable {
    case missingAPIKey(SpeechEngineID)
    case localOnlyBlocked(SpeechEngineID)
    case unsupportedLanguage(String)
    case notPrepared(String)
    case emptyAudio
    case connectionFailed(String)
    case server(String)
    case timeout(String)
    case cancelled
    case noSpeech
    case other(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let engine):
            return "Add a \(engine.displayName) API key in Settings, or choose a local engine."
        case .localOnlyBlocked(let engine):
            return "Local-only mode is on, so \(engine.displayName) can't be used. Add a local option or turn off Local-only mode."
        case .unsupportedLanguage(let message):
            return message
        case .notPrepared(let message):
            return message
        case .emptyAudio:
            return "No audio was recorded."
        case .connectionFailed(let message):
            return "Couldn't connect: \(message)"
        case .server(let message):
            return "Speech service error: \(message)"
        case .timeout(let message):
            return "Timed out: \(message)"
        case .cancelled:
            return "Cancelled."
        case .noSpeech:
            return "No speech detected."
        case .other(let message):
            return message
        }
    }
}
