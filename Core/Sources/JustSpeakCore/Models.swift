import Foundation

public enum HistoryKind: String, Codable, Sendable {
    case dictation
    case command
}

public enum HistoryOutcome: String, Codable, Sendable {
    case inserted
    case fallback
    case failed
    case empty
    case commandExecuted
    case commandCancelled
    case commandFailed

    public var displayName: String {
        switch self {
        case .inserted: return "Inserted"
        case .fallback: return "Ready to copy"
        case .failed: return "Failed"
        case .empty: return "No speech"
        case .commandExecuted: return "Command ran"
        case .commandCancelled: return "Cancelled"
        case .commandFailed: return "Command failed"
        }
    }

    public var isFailure: Bool {
        switch self {
        case .failed, .commandFailed, .empty: return true
        default: return false
        }
    }
}

/// Latency measurements for one dictation or command. All values are milliseconds.
public struct TimingTrace: Codable, Equatable, Sendable {
    public var firstAudioAfterKeyDownMs: Double?
    public var keyUpAfterKeyDownMs: Double?
    public var speechFinalAfterKeyUpMs: Double?
    public var vadMs: Double?
    public var rulesMs: Double?
    public var cleanupMs: Double?
    public var cleanupTimedOut: Bool
    public var cleanupSkippedReason: String?
    public var guardrailRejection: String?
    public var insertMs: Double?
    public var releaseToTextMs: Double?
    public var totalMs: Double?
    public var stages: [String: Double]

    public init(
        firstAudioAfterKeyDownMs: Double? = nil,
        keyUpAfterKeyDownMs: Double? = nil,
        speechFinalAfterKeyUpMs: Double? = nil,
        vadMs: Double? = nil,
        rulesMs: Double? = nil,
        cleanupMs: Double? = nil,
        cleanupTimedOut: Bool = false,
        cleanupSkippedReason: String? = nil,
        guardrailRejection: String? = nil,
        insertMs: Double? = nil,
        releaseToTextMs: Double? = nil,
        totalMs: Double? = nil,
        stages: [String: Double] = [:]
    ) {
        self.firstAudioAfterKeyDownMs = firstAudioAfterKeyDownMs
        self.keyUpAfterKeyDownMs = keyUpAfterKeyDownMs
        self.speechFinalAfterKeyUpMs = speechFinalAfterKeyUpMs
        self.vadMs = vadMs
        self.rulesMs = rulesMs
        self.cleanupMs = cleanupMs
        self.cleanupTimedOut = cleanupTimedOut
        self.cleanupSkippedReason = cleanupSkippedReason
        self.guardrailRejection = guardrailRejection
        self.insertMs = insertMs
        self.releaseToTextMs = releaseToTextMs
        self.totalMs = totalMs
        self.stages = stages
    }

    private enum CodingKeys: String, CodingKey {
        case firstAudioAfterKeyDownMs, keyUpAfterKeyDownMs, speechFinalAfterKeyUpMs, vadMs, rulesMs, cleanupMs
        case cleanupTimedOut, cleanupSkippedReason, guardrailRejection, insertMs, releaseToTextMs, totalMs, stages
    }

    /// Tolerant decoding: older or partial timing payloads should still load in History.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        firstAudioAfterKeyDownMs = try container.decodeIfPresent(Double.self, forKey: .firstAudioAfterKeyDownMs)
        keyUpAfterKeyDownMs = try container.decodeIfPresent(Double.self, forKey: .keyUpAfterKeyDownMs)
        speechFinalAfterKeyUpMs = try container.decodeIfPresent(Double.self, forKey: .speechFinalAfterKeyUpMs)
        vadMs = try container.decodeIfPresent(Double.self, forKey: .vadMs)
        rulesMs = try container.decodeIfPresent(Double.self, forKey: .rulesMs)
        cleanupMs = try container.decodeIfPresent(Double.self, forKey: .cleanupMs)
        cleanupTimedOut = try container.decodeIfPresent(Bool.self, forKey: .cleanupTimedOut) ?? false
        cleanupSkippedReason = try container.decodeIfPresent(String.self, forKey: .cleanupSkippedReason)
        guardrailRejection = try container.decodeIfPresent(String.self, forKey: .guardrailRejection)
        insertMs = try container.decodeIfPresent(Double.self, forKey: .insertMs)
        releaseToTextMs = try container.decodeIfPresent(Double.self, forKey: .releaseToTextMs)
        totalMs = try container.decodeIfPresent(Double.self, forKey: .totalMs)
        stages = try container.decodeIfPresent([String: Double].self, forKey: .stages) ?? [:]
    }

    /// One-line timing log, e.g. `keyDown=0 firstAudio=38 keyUp=2140 final=+310 cleanup=+140 (+20) insert=+45 releaseToText=372 total=2512`.
    public var logLine: String {
        func f(_ value: Double?) -> String {
            guard let value else { return "-" }
            return String(format: "%.0f", value)
        }
        var parts: [String] = []
        parts.append("firstAudio=\(f(firstAudioAfterKeyDownMs))ms")
        parts.append("hold=\(f(keyUpAfterKeyDownMs))ms")
        parts.append("final=+\(f(speechFinalAfterKeyUpMs))ms")
        parts.append("vad=\(f(vadMs))ms")
        parts.append("rules=\(f(rulesMs))ms")
        parts.append("cleanup=\(f(cleanupMs))ms\(cleanupTimedOut ? "(timeout)" : "")")
        parts.append("insert=\(f(insertMs))ms")
        parts.append("releaseToText=\(f(releaseToTextMs))ms")
        parts.append("total=\(f(totalMs))ms")
        if let reason = cleanupSkippedReason { parts.append("skip=\(reason)") }
        if let rejection = guardrailRejection { parts.append("guardrail=\(rejection)") }
        return parts.joined(separator: " ")
    }
}

public struct HistoryRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var createdAt: Date
    public var kind: HistoryKind
    public var rawTranscript: String
    public var finalText: String
    public var engine: String
    public var language: String
    public var languageMode: String
    public var appName: String?
    public var bundleID: String?
    public var tone: String?
    public var outcome: HistoryOutcome
    public var insertionMethod: String?
    public var commandName: String?
    public var audioPath: String?
    public var durationMs: Double?
    public var timingsJSON: String?
    public var usedAICleanup: Bool
    public var cleanupSkippedReason: String?
    public var guardrailRejected: Bool
    public var errorMessage: String?

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        kind: HistoryKind = .dictation,
        rawTranscript: String,
        finalText: String,
        engine: String,
        language: String,
        languageMode: String,
        appName: String? = nil,
        bundleID: String? = nil,
        tone: String? = nil,
        outcome: HistoryOutcome,
        insertionMethod: String? = nil,
        commandName: String? = nil,
        audioPath: String? = nil,
        durationMs: Double? = nil,
        timingsJSON: String? = nil,
        usedAICleanup: Bool = false,
        cleanupSkippedReason: String? = nil,
        guardrailRejected: Bool = false,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.kind = kind
        self.rawTranscript = rawTranscript
        self.finalText = finalText
        self.engine = engine
        self.language = language
        self.languageMode = languageMode
        self.appName = appName
        self.bundleID = bundleID
        self.tone = tone
        self.outcome = outcome
        self.insertionMethod = insertionMethod
        self.commandName = commandName
        self.audioPath = audioPath
        self.durationMs = durationMs
        self.timingsJSON = timingsJSON
        self.usedAICleanup = usedAICleanup
        self.cleanupSkippedReason = cleanupSkippedReason
        self.guardrailRejected = guardrailRejected
        self.errorMessage = errorMessage
    }

    public var timings: TimingTrace? {
        guard let timingsJSON, let data = timingsJSON.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TimingTrace.self, from: data)
    }
}

/// A user dictionary entry. `source` is what the speaker says (also used to boost recognition);
/// `replacement` is what gets written.
public struct DictionaryEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var source: String
    public var replacement: String
    public var enabled: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        source: String,
        replacement: String,
        enabled: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.source = source
        self.replacement = replacement
        self.enabled = enabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Terms worth boosting in a speech engine.
    public var boostTerms: [String] {
        var terms: [String] = []
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSource.isEmpty { terms.append(trimmedSource) }
        if !trimmedReplacement.isEmpty && trimmedReplacement.caseInsensitiveCompare(trimmedSource) != .orderedSame {
            terms.append(trimmedReplacement)
        }
        return terms
    }
}
