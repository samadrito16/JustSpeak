import Foundation

public enum CleanupBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case rulesOnly
    case onDevice
    case cloud

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rulesOnly: return "Rules only"
        case .onDevice: return "On-device AI"
        case .cloud: return "Cloud AI"
        }
    }

    public var detail: String {
        switch self {
        case .rulesOnly: return "Filler removal, spoken line breaks, and your dictionary. Fastest, no model."
        case .onDevice: return "Apple Foundation Models on this Mac. Falls back to your cloud model when allowed."
        case .cloud: return "A small, fast OpenAI-compatible chat model using your API key."
        }
    }
}

public enum InsertionMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case paste
    case type

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .paste: return "Paste (⌘V)"
        case .type: return "Type with keystrokes"
        }
    }

    public var detail: String {
        switch self {
        case .paste: return "Works in almost every app and undoes with one ⌘Z."
        case .type: return "Fallback for apps that block paste. Slower for long text."
        }
    }
}

public enum MicrophonePreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case builtInPreferred
    case systemDefault

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .builtInPreferred: return "Built-in mic when available"
        case .systemDefault: return "System default input"
        }
    }
}

public enum AppDictationOutput: String, Codable, CaseIterable, Identifiable, Sendable {
    case english
    case hinglishLatin
    case hinglishNative
    case benglishLatin
    case benglishNative

    public var id: Self { self }

    public var languageMode: LanguageMode {
        switch self {
        case .english: return .english
        case .hinglishLatin, .hinglishNative: return .hinglish
        case .benglishLatin, .benglishNative: return .benglish
        }
    }

    public var script: OutputScript {
        switch self {
        case .hinglishLatin, .benglishLatin: return .latin
        default: return .native
        }
    }

    public var displayName: String {
        self == .english ? "English" : "\(languageMode.displayName) · \(script.displayName)"
    }
}

public struct AppDictationPreference: Codable, Equatable, Sendable {
    public let appName: String
    public let output: AppDictationOutput
}

/// Everything the app remembers between launches. Secrets live in the Keychain, never here.
public struct AppSettings: Codable, Equatable, Sendable {
    public var engineSelection: SpeechEngineID = .auto
    public var languageMode: LanguageMode = .english
    public var outputScript: OutputScript = .native
    public var romanizationRules: [RomanizationRule] = []
    public private(set) var appDictationPreferences: [String: AppDictationPreference] = [:]
    public var localOnly: Bool = true
    public var localDeveloperMode: Bool = true
    public var preferredCloudEngine: SpeechEngineID = .soniox

    public var cleanupBackend: CleanupBackend = .onDevice
    public var cleanupTimeoutSeconds: Double = 1.5
    public var skipCleanupForShortSentences: Bool = true

    public var cloudCleanupBaseURL: String = ""
    public var cloudCleanupModel: String = ""
    public var sonioxModel: String = ""
    public var sarvamModel: String = ""
    public var openaiSpeechModel: String = ""
    public var groqSpeechModel: String = ""
    public var selectedLocalModelID: String = LocalModelCatalog.defaultModelID
    public var globalDictationModel: DictationModelChoice = .auto
    public var globalTextModel: TextModelChoice = .default
    public var detectedKeys: [DetectedKeyInfo] = []

    public var insertionMethod: InsertionMethod = .paste
    public var microphonePreference: MicrophonePreference = .builtInPreferred
    public var duckOtherAudio: Bool = true
    public var keepMicWarmSeconds: Double = 0

    public var dictationHotkey: HotkeyTrigger = .rightOption
    public var commandHotkey: HotkeyTrigger? = .rightCommand
    public var modes: [DictationMode] = [DictationMode.makeDefault()]
    public var activeModeID: UUID = DictationMode.defaultModeID

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        engineSelection = try c.decodeIfPresent(SpeechEngineID.self, forKey: .engineSelection) ?? defaults.engineSelection
        languageMode = try c.decodeIfPresent(LanguageMode.self, forKey: .languageMode) ?? defaults.languageMode
        outputScript = try c.decodeIfPresent(OutputScript.self, forKey: .outputScript) ?? defaults.outputScript
        romanizationRules = try c.decodeIfPresent([RomanizationRule].self, forKey: .romanizationRules) ?? defaults.romanizationRules
        appDictationPreferences = try c.decodeIfPresent(
            [String: AppDictationPreference].self, forKey: .appDictationPreferences
        ) ?? defaults.appDictationPreferences
        localOnly = try c.decodeIfPresent(Bool.self, forKey: .localOnly) ?? defaults.localOnly
        localDeveloperMode = try c.decodeIfPresent(Bool.self, forKey: .localDeveloperMode) ?? defaults.localDeveloperMode
        preferredCloudEngine = try c.decodeIfPresent(SpeechEngineID.self, forKey: .preferredCloudEngine) ?? defaults.preferredCloudEngine
        cleanupBackend = try c.decodeIfPresent(CleanupBackend.self, forKey: .cleanupBackend) ?? defaults.cleanupBackend
        cleanupTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .cleanupTimeoutSeconds) ?? defaults.cleanupTimeoutSeconds
        skipCleanupForShortSentences = try c.decodeIfPresent(Bool.self, forKey: .skipCleanupForShortSentences) ?? defaults.skipCleanupForShortSentences
        cloudCleanupBaseURL = try c.decodeIfPresent(String.self, forKey: .cloudCleanupBaseURL) ?? defaults.cloudCleanupBaseURL
        cloudCleanupModel = try c.decodeIfPresent(String.self, forKey: .cloudCleanupModel) ?? defaults.cloudCleanupModel
        sonioxModel = try c.decodeIfPresent(String.self, forKey: .sonioxModel) ?? defaults.sonioxModel
        sarvamModel = try c.decodeIfPresent(String.self, forKey: .sarvamModel) ?? defaults.sarvamModel
        openaiSpeechModel = try c.decodeIfPresent(String.self, forKey: .openaiSpeechModel) ?? defaults.openaiSpeechModel
        groqSpeechModel = try c.decodeIfPresent(String.self, forKey: .groqSpeechModel) ?? defaults.groqSpeechModel
        selectedLocalModelID = try c.decodeIfPresent(String.self, forKey: .selectedLocalModelID) ?? defaults.selectedLocalModelID
        globalDictationModel = try c.decodeIfPresent(DictationModelChoice.self, forKey: .globalDictationModel) ?? defaults.globalDictationModel
        globalTextModel = try c.decodeIfPresent(TextModelChoice.self, forKey: .globalTextModel) ?? defaults.globalTextModel
        detectedKeys = try c.decodeIfPresent([DetectedKeyInfo].self, forKey: .detectedKeys) ?? defaults.detectedKeys
        insertionMethod = try c.decodeIfPresent(InsertionMethod.self, forKey: .insertionMethod) ?? defaults.insertionMethod
        microphonePreference = try c.decodeIfPresent(MicrophonePreference.self, forKey: .microphonePreference) ?? defaults.microphonePreference
        duckOtherAudio = try c.decodeIfPresent(Bool.self, forKey: .duckOtherAudio) ?? defaults.duckOtherAudio
        keepMicWarmSeconds = try c.decodeIfPresent(Double.self, forKey: .keepMicWarmSeconds) ?? defaults.keepMicWarmSeconds
        dictationHotkey = try c.decodeIfPresent(HotkeyTrigger.self, forKey: .dictationHotkey) ?? defaults.dictationHotkey
        if c.contains(.commandHotkey) {
            commandHotkey = try c.decodeIfPresent(HotkeyTrigger.self, forKey: .commandHotkey)
        } else {
            commandHotkey = defaults.commandHotkey
        }
        var loadedModes = try c.decodeIfPresent([DictationMode].self, forKey: .modes) ?? []
        if loadedModes.isEmpty {
            loadedModes = [DictationMode.makeDefault(shortcut: dictationHotkey)]
        } else if !loadedModes.contains(where: { $0.isDefault || $0.id == DictationMode.defaultModeID }) {
            loadedModes.insert(DictationMode.makeDefault(shortcut: dictationHotkey), at: 0)
        }
        modes = loadedModes
        let decodedActive = try c.decodeIfPresent(UUID.self, forKey: .activeModeID) ?? defaults.activeModeID
        activeModeID = loadedModes.contains(where: { $0.id == decodedActive })
            ? decodedActive
            : (loadedModes.first?.id ?? DictationMode.defaultModeID)
    }

    public mutating func setAppDictationOutput(_ output: AppDictationOutput?, bundleID: String, appName: String) {
        let key = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        appDictationPreferences[key] = output.map { AppDictationPreference(appName: appName, output: $0) }
    }

    public func appDictationOutput(for bundleID: String?) -> AppDictationOutput? {
        guard let bundleID else { return nil }
        let key = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appDictationPreferences[key]?.output
    }

    public func resolvingDictationOutput(for bundleID: String?) -> AppSettings {
        guard let output = appDictationOutput(for: bundleID) else { return self }
        var resolved = self
        resolved.languageMode = output.languageMode
        resolved.outputScript = output.script
        return resolved
    }

    public var activeMode: DictationMode {
        modes.first(where: { $0.id == activeModeID })
            ?? modes.first(where: { $0.isDefault || $0.id == DictationMode.defaultModeID })
            ?? DictationMode.makeDefault(shortcut: dictationHotkey)
    }

    /// Resolves the Mode for an utterance: explicit shortcut Mode ID wins, then matching
    /// frontmost-app trigger, then active/default Mode.
    public func resolvedMode(explicitModeID: UUID?, frontmostBundleID: String?) -> DictationMode {
        if let explicitModeID, let explicit = modes.first(where: { $0.id == explicitModeID }) {
            return explicit
        }
        if let bundle = frontmostBundleID?.lowercased(), !bundle.isEmpty {
            if let triggered = modes.first(where: { mode in
                mode.appTriggers.contains { $0.bundleID.lowercased() == bundle }
            }) {
                return triggered
            }
        }
        return activeMode
    }

    /// The preferred cloud engine for mixed-language dictation when not local-only.
    /// Benglish prefers Sarvam (native Bengali support); Hinglish honors the user's preference.
    public func preferredCloudEngine(for mode: LanguageMode) -> SpeechEngineID {
        if mode == .benglish { return .sarvam }
        return preferredCloudEngine == .sarvam ? .sarvam : .soniox
    }

    /// The effective cloud engine for mixed-language dictation when not local-only.
    public var cloudEngineForMixedLanguage: SpeechEngineID {
        preferredCloudEngine(for: .hinglish)
    }
}

public final class SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "justspeak.settings.v1") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: key) else { return AppSettings() }
        do {
            return try JSONDecoder().decode(AppSettings.self, from: data)
        } catch {
            Log.app.error("Failed to decode settings: \(error.localizedDescription, privacy: .public)")
            return AppSettings()
        }
    }

    public func save(_ settings: AppSettings) {
        do {
            let data = try JSONEncoder().encode(settings)
            defaults.set(data, forKey: key)
        } catch {
            Log.app.error("Failed to encode settings: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func reset() {
        defaults.removeObject(forKey: key)
    }
}
