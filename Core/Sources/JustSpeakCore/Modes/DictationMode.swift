import Foundation

public enum ModeOutputMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case defaultMethod
    case paste
    case type
    case copyToClipboard
    case insertAndClipboard

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .defaultMethod: return "Default"
        case .paste: return "Paste at Cursor"
        case .type: return "Type Keystrokes"
        case .copyToClipboard: return "Copy to Clipboard"
        case .insertAndClipboard: return "Insert & Keep in Clipboard"
        }
    }
}

public enum SmartSetting: String, Codable, CaseIterable, Identifiable, Sendable {
    case `default`
    case enabled
    case disabled

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: return "Default"
        case .enabled: return "On"
        case .disabled: return "Off"
        }
    }

    public func resolved(default defaultValue: Bool) -> Bool {
        switch self {
        case .default: return defaultValue
        case .enabled: return true
        case .disabled: return false
        }
    }
}

public struct ModeContextSettings: Codable, Equatable, Hashable, Sendable {
    public var includeActiveWindowContents: Bool
    public var includeClipboard: Bool
    public var includeActiveAppName: Bool
    public var includeCursorContext: Bool
    public var includeActiveBrowserURL: Bool

    public init(
        includeActiveWindowContents: Bool = false,
        includeClipboard: Bool = false,
        includeActiveAppName: Bool = true,
        includeCursorContext: Bool = true,
        includeActiveBrowserURL: Bool = false
    ) {
        self.includeActiveWindowContents = includeActiveWindowContents
        self.includeClipboard = includeClipboard
        self.includeActiveAppName = includeActiveAppName
        self.includeCursorContext = includeCursorContext
        self.includeActiveBrowserURL = includeActiveBrowserURL
    }
}

public struct ModeTextHandling: Codable, Equatable, Hashable, Sendable {
    public var smartSpacing: SmartSetting
    public var smartCapitalization: SmartSetting
    public var smartParagraphs: SmartSetting
    public var cleanupMode: SmartSetting

    public init(
        smartSpacing: SmartSetting = .default,
        smartCapitalization: SmartSetting = .default,
        smartParagraphs: SmartSetting = .default,
        cleanupMode: SmartSetting = .default
    ) {
        self.smartSpacing = smartSpacing
        self.smartCapitalization = smartCapitalization
        self.smartParagraphs = smartParagraphs
        self.cleanupMode = cleanupMode
    }
}

public struct ModeAppTrigger: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var bundleID: String
    public var appName: String

    public var id: String { bundleID }

    public init(bundleID: String, appName: String) {
        self.bundleID = bundleID
        self.appName = appName
    }
}

/// Custom dictation workflow with its own instructions, shortcut, app triggers, model overrides,
/// output mode, context toggles, and text handling options.
public struct DictationMode: Codable, Equatable, Identifiable, Sendable {
    public static let defaultModeID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!

    public var id: UUID
    public var name: String
    public var isDefault: Bool
    public var instructions: String
    public var shortcut: HotkeyTrigger?
    public var appTriggers: [ModeAppTrigger]
    public var outputMode: ModeOutputMode
    public var dictationModel: DictationModelChoice
    public var fallbackDictationModel: DictationModelChoice?
    public var textModel: TextModelChoice
    public var contextSettings: ModeContextSettings
    public var textHandling: ModeTextHandling

    public init(
        id: UUID = UUID(),
        name: String,
        isDefault: Bool = false,
        instructions: String = "",
        shortcut: HotkeyTrigger? = nil,
        appTriggers: [ModeAppTrigger] = [],
        outputMode: ModeOutputMode = .defaultMethod,
        dictationModel: DictationModelChoice = .auto,
        fallbackDictationModel: DictationModelChoice? = nil,
        textModel: TextModelChoice = .default,
        contextSettings: ModeContextSettings = ModeContextSettings(),
        textHandling: ModeTextHandling = ModeTextHandling()
    ) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
        self.instructions = instructions
        self.shortcut = shortcut
        self.appTriggers = appTriggers
        self.outputMode = outputMode
        self.dictationModel = dictationModel
        self.fallbackDictationModel = fallbackDictationModel
        self.textModel = textModel
        self.contextSettings = contextSettings
        self.textHandling = textHandling
    }

    public static func makeDefault(shortcut: HotkeyTrigger = .rightOption) -> DictationMode {
        DictationMode(
            id: defaultModeID,
            name: "Default Mode",
            isDefault: true,
            instructions: "",
            shortcut: shortcut
        )
    }

    public var hasCustomInstructions: Bool {
        !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var summarySubtitle: String {
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Dictation only"
        }
        return "\"\(trimmed)\""
    }
}
