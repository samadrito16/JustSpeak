import Foundation

public struct PipelineOutcome: Equatable, Sendable {
    public let rawTranscript: String
    public let rulesText: String
    public let finalText: String
    public let dictionaryReplacements: Int
    public let usedAICleanup: Bool
    public let cleanerName: String?
    public let cleanupSkippedReason: String?
    public let cleanupTimedOut: Bool
    public let guardrailRejection: String?
    public let cleanupErrorMessage: String?
    public let rulesMs: Double
    public let cleanupMs: Double

    public init(
        rawTranscript: String,
        rulesText: String,
        finalText: String,
        dictionaryReplacements: Int = 0,
        usedAICleanup: Bool = false,
        cleanerName: String? = nil,
        cleanupSkippedReason: String? = nil,
        cleanupTimedOut: Bool = false,
        guardrailRejection: String? = nil,
        cleanupErrorMessage: String? = nil,
        rulesMs: Double = 0,
        cleanupMs: Double = 0
    ) {
        self.rawTranscript = rawTranscript
        self.rulesText = rulesText
        self.finalText = finalText
        self.dictionaryReplacements = dictionaryReplacements
        self.usedAICleanup = usedAICleanup
        self.cleanerName = cleanerName
        self.cleanupSkippedReason = cleanupSkippedReason
        self.cleanupTimedOut = cleanupTimedOut
        self.guardrailRejection = guardrailRejection
        self.cleanupErrorMessage = cleanupErrorMessage
        self.rulesMs = rulesMs
        self.cleanupMs = cleanupMs
    }
}

/// Deterministic rules first, then an optional AI cleanup pass that can never overwrite safe text with
/// something that fails guardrails or takes longer than the configured timeout.
public struct TextPipeline: Sendable {
    public let cleanupManager: CleanupManager

    public init(cleanupManager: CleanupManager) {
        self.cleanupManager = cleanupManager
    }

    public static func preferredTerms(from dictionary: [DictionaryEntry]) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for entry in dictionary where entry.enabled {
            let replacement = entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            let source = entry.source.trimmingCharacters(in: .whitespacesAndNewlines)
            for candidate in [replacement, source] where candidate.count >= 2 {
                let key = candidate.lowercased()
                if seen.insert(key).inserted { terms.append(candidate) }
            }
        }
        return terms
    }

    public func process(
        rawTranscript: String,
        context: CleanupContext,
        settings: AppSettings,
        dictionary: [DictionaryEntry],
        textModelChoice: TextModelChoice = .default,
        textHandling: ModeTextHandling = ModeTextHandling()
    ) async -> PipelineOutcome {
        let rulesStarted = Date()
        let developerTerms = settings.localOnly ? context.developerTerms : []
        let developerText = DeveloperVocabulary.apply(to: rawTranscript, terms: developerTerms)
        let rules = TextRules.applyAll(
            developerText,
            outputScript: settings.outputScript,
            dictionary: dictionary,
            handling: textHandling
        )
        let rulesMs = Date().timeIntervalSince(rulesStarted) * 1000
        let rulesText = rules.text

        guard !rulesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return PipelineOutcome(
                rawTranscript: rawTranscript,
                rulesText: rulesText,
                finalText: "",
                dictionaryReplacements: rules.dictionaryReplacements,
                cleanupSkippedReason: "empty",
                rulesMs: rulesMs,
                cleanupMs: 0
            )
        }

        var effectiveContext = context
        effectiveContext.languageMode = settings.languageMode
        effectiveContext.outputScript = settings.outputScript
        effectiveContext.developerTerms = developerTerms
        var preferred = effectiveContext.preferredTerms
        var seen = Set(preferred.map { $0.lowercased() })
        for term in Self.preferredTerms(from: dictionary) where seen.insert(term.lowercased()).inserted {
            preferred.append(term)
        }
        effectiveContext.preferredTerms = preferred

        let cleanup = await cleanupManager.clean(
            text: rulesText,
            context: effectiveContext,
            settings: settings,
            textModelChoice: textModelChoice,
            textHandling: textHandling
        )
        let hasCustomInstructions = !(context.customInstructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        // Avoid forcing ScriptConverter onto custom prompt output (e.g. Banglish transliteration).
        let converted = hasCustomInstructions ? cleanup.text : ScriptConverter.apply(settings.outputScript, to: cleanup.text)
        let normalized = TextRules.normalizeRomanizedSpellings(
            converted,
            language: settings.languageMode,
            outputScript: settings.outputScript,
            rules: settings.romanizationRules
        )
        let finalSpelling = DeveloperVocabulary.apply(to: normalized, terms: developerTerms)
        let final = textHandling.smartSpacing.resolved(default: true)
            ? TextRules.tidyWhitespace(finalSpelling)
            : finalSpelling.trimmingCharacters(in: .whitespacesAndNewlines)

        return PipelineOutcome(
            rawTranscript: rawTranscript,
            rulesText: rulesText,
            finalText: final,
            dictionaryReplacements: rules.dictionaryReplacements,
            usedAICleanup: cleanup.usedAI,
            cleanerName: cleanup.cleanerName,
            cleanupSkippedReason: cleanup.skippedReason,
            cleanupTimedOut: cleanup.timedOut,
            guardrailRejection: cleanup.guardrailRejection,
            cleanupErrorMessage: cleanup.errorMessage,
            rulesMs: rulesMs,
            cleanupMs: cleanup.durationMs
        )
    }
}
