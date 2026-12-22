import Foundation

public enum SecretKey: String, Codable, CaseIterable, Sendable {
    case soniox = "soniox-api-key"
    case sarvam = "sarvam-api-key"
    case cloudCleanup = "cloud-cleanup-api-key"
    case openai = "openai-api-key"
    case gemini = "gemini-api-key"
    case groq = "groq-api-key"
    case openrouter = "openrouter-api-key"
    case together = "together-api-key"
    case mistral = "mistral-api-key"
    case custom = "custom-api-key"

    public var displayName: String {
        switch self {
        case .soniox: return "Soniox API key"
        case .sarvam: return "Sarvam API key"
        case .cloudCleanup: return "Cloud cleanup API key"
        case .openai: return "OpenAI API key"
        case .gemini: return "Google Gemini API key"
        case .groq: return "Groq API key"
        case .openrouter: return "OpenRouter API key"
        case .together: return "Together AI API key"
        case .mistral: return "Mistral API key"
        case .custom: return "Custom API key"
        }
    }
}

public protocol SecretStore: Sendable {
    func secret(for key: SecretKey) -> String?
    func setSecret(_ value: String?, for key: SecretKey) throws
}

public extension SecretStore {
    /// Looks up the provider's dedicated Keychain entry and optionally falls back to the legacy
    /// shared `.cloudCleanup` slot when `legacyProviderMatches` is true.
    func secret(for provider: APIProviderKind, allowLegacyFallback: Bool = false) -> String? {
        if let direct = secret(for: provider.secretKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !direct.isEmpty {
            return direct
        }
        if allowLegacyFallback,
           let legacy = secret(for: .cloudCleanup)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !legacy.isEmpty {
            return legacy
        }
        return nil
    }
}

public enum KeychainError: Error, LocalizedError {
    case unexpectedStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            return "Keychain error \(status)"
        }
    }
}

/// Stores API keys in the login Keychain as generic passwords. Keys are never written to disk by the app.
public final class KeychainStore: SecretStore, @unchecked Sendable {
    private let service: String

    public init(service: String = "com.justspeak.app.keys") {
        self.service = service
    }

    public func secret(for key: SecretKey) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setSecret(_ value: String?, for key: SecretKey) throws {
        let lookup: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            let status = SecItemDelete(lookup as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                throw KeychainError.unexpectedStatus(status)
            }
            return
        }
        let data = Data(trimmed.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(lookup as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            throw KeychainError.unexpectedStatus(updateStatus)
        }
        var add = lookup
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unexpectedStatus(addStatus)
        }
    }
}

/// In-memory secret store for tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [SecretKey: String]

    public init(_ initial: [SecretKey: String] = [:]) {
        self.storage = initial
    }

    public func secret(for key: SecretKey) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    public func setSecret(_ value: String?, for key: SecretKey) throws {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            storage.removeValue(forKey: key)
        } else {
            storage[key] = trimmed
        }
    }
}
