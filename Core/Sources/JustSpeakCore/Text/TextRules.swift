import Foundation

public struct TextRulesResult: Equatable, Sendable {
    public let text: String
    public let dictionaryReplacements: Int
}

public struct RomanizationRule: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var language: LanguageMode
    public var variants: String
    public var preferredSpelling: String

    public init(language: LanguageMode, variants: String = "", preferredSpelling: String = "") {
        self.id = UUID()
        self.language = language
        self.variants = variants
        self.preferredSpelling = preferredSpelling
    }
}

public enum TextRules {
    // MARK: Spoken line breaks

    /// Expands spoken formatting words such as "new line" and "new paragraph".
    public static func expandSpokenLineBreaks(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = text
        result = replace(result, pattern: #"(?i)\bnew\s+paragraph\b"#, template: "\n\n")
        result = replace(result, pattern: #"(?i)\bnew\s+line\b"#, template: "\n")
        result = replace(result, pattern: #"(?i)\bnewline\b"#, template: "\n")
        return result
    }

    // MARK: Filler removal

    /// Removes common hesitation sounds without touching words that merely contain those letters.
    public static func removeFillers(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let filler = #"(?:um+|uh+|erm+|hmm+|uhh+|mmm+|mhm+)"#
        var result = text

        // ", um," -> ","
        result = replace(result, pattern: #"(?i)(?<![\w-]),\s*"# + filler + #"\s*,(?![\w-])"#, template: ",")
        // "I think um we" -> "I think we"
        result = replace(result, pattern: #"(?i)\s+"# + filler + #"\s+"#, template: " ")
        // "um, hello" / "hello, um" -> "hello"
        result = replace(result, pattern: #"(?i)(?:^|(?<=[\s\n]))"# + filler + #"\s*,\s*"#, template: "")
        result = replace(result, pattern: #"(?i)\s*,\s*"# + filler + #"(?=$|[\s\n])"#, template: "")
        // Standalone filler at the start or end of a line.
        result = replace(result, pattern: #"(?i)(?:^|(?<=\n))\s*"# + filler + #"(?=\s|$)"#, template: "")
        result = replace(result, pattern: #"(?i)(?<=\s)"# + filler + #"\s*$"#, template: "")
        // Remaining standalone fillers.
        result = replace(result, pattern: #"(?i)(?<![\w-])"# + filler + #"(?![\w-])"#, template: "")
        // Removing a filler at the start or end of the text can leave a stray space.
        return replace(result, pattern: #"^[ \t]+|[ \t]+$"#, template: "")
    }

    // MARK: Dictionary

    /// Applies enabled dictionary replacements, case-insensitively, longest source first.
    public static func applyDictionary(_ text: String, entries: [DictionaryEntry]) -> TextRulesResult {
        guard !text.isEmpty else { return TextRulesResult(text: text, dictionaryReplacements: 0) }
        let active = entries
            .filter { $0.enabled }
            .map { entry -> (source: String, replacement: String) in
                let source = entry.source.trimmingCharacters(in: .whitespacesAndNewlines)
                let replacement = entry.replacement
                return (source, replacement)
            }
            .filter { !$0.source.isEmpty }
            .sorted { $0.source.count > $1.source.count }

        guard !active.isEmpty else { return TextRulesResult(text: text, dictionaryReplacements: 0) }

        var result = text
        var replacements = 0
        for rule in active {
            let escapedSource = NSRegularExpression.escapedPattern(for: rule.source)
            // Word-like boundaries that also work for Indic scripts and phrases.
            let pattern = #"(?<![\p{L}\p{N}_])"# + escapedSource + #"(?![\p{L}\p{N}_])"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let template = NSRegularExpression.escapedTemplate(for: rule.replacement)
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            let matches = regex.numberOfMatches(in: result, options: [], range: range)
            if matches > 0 {
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: template)
                replacements += matches
            }
        }
        return TextRulesResult(text: result, dictionaryReplacements: replacements)
    }

    // MARK: Romanized spelling preferences

    // Include internal apostrophes: ICU can emit "bha'i" for भाई and ভাই.
    private static let latinWord = #"\p{Latin}[\p{Latin}\p{M}]*(?:['’]\p{Latin}[\p{Latin}\p{M}]*)*"#
    private static let wholeLatinWord = try! NSRegularExpression(pattern: #"\A"# + latinWord + #"\z"#)
    private static let romanizedTokens = try! NSRegularExpression(pattern: [
        #"\x60+[^\x60]*\x60+"#,
        #"(?i:[a-z][a-z0-9+.-]*://|www\.)[^\s<>]+"#,
        #"[\w.+-]+@[\w.-]+\.[\p{L}]{2,}"#,
        #"(?<![\p{L}\p{M}\p{N}_@#])((?>"# + latinWord + #"))(?![\p{L}\p{M}\p{N}_])"#,
    ].joined(separator: "|"))

    /// Applies user-selected spellings once to whole Romanized words, leaving other scripts, URLs,
    /// email addresses, and inline code alone. Later rows win when a variant appears twice.
    public static func normalizeRomanizedSpellings(
        _ text: String,
        language: LanguageMode,
        outputScript: OutputScript,
        rules: [RomanizationRule]
    ) -> String {
        guard outputScript == .latin, !language.isEnglishOnly, !text.isEmpty else { return text }

        var spellings: [String: String] = [:]
        for rule in rules where rule.language == language {
            let preferred = rule.preferredSpelling.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isLatinWord(preferred) else { continue }
            for variant in rule.variants.split(separator: ",") {
                let word = variant.trimmingCharacters(in: .whitespacesAndNewlines)
                if isLatinWord(word) {
                    spellings[spellingKey(word)] = preferred
                }
            }
        }
        guard !spellings.isEmpty else { return text }

        let matches = romanizedTokens.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var result = ""
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range(match.range(at: 1), in: text),
                  let preferred = spellings[spellingKey(String(text[range]))] else { continue }
            result += text[cursor..<range.lowerBound]
            result += preferred
            cursor = range.upperBound
        }
        return result + text[cursor...]
    }

    private static func isLatinWord(_ word: String) -> Bool {
        wholeLatinWord.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) != nil
    }

    private static func spellingKey(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    // MARK: Whitespace

    /// Keeps the speaker's words intact while repairing spacing created by filler removal and line breaks.
    public static func tidyWhitespace(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        result = replace(result, pattern: #"[ \t]{2,}"#, template: " ")
        result = replace(result, pattern: #"[ \t]+\n"#, template: "\n")
        result = replace(result, pattern: #"\n[ \t]+"#, template: "\n")
        result = replace(result, pattern: #"[ \t]+([,.;:!?])"#, template: "$1")
        result = replace(result, pattern: #"\n{3,}"#, template: "\n\n")
        // Remove spaces before a closing bracket/quote if it directly follows a word.
        result = replace(result, pattern: #"[ \t]+([)\]}])"#, template: "$1")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Capitalizes sentence boundaries when `smartCapitalization` is explicitly turned on.
    public static func smartCapitalize(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var chars = Array(text)
        var capitalizeNext = true
        for index in chars.indices {
            let scalar = chars[index]
            if capitalizeNext, scalar.isLetter {
                if let upper = String(scalar).uppercased().first {
                    chars[index] = upper
                }
                capitalizeNext = false
            } else if scalar == "." || scalar == "!" || scalar == "?" || scalar == "\n" {
                capitalizeNext = true
            } else if !scalar.isWhitespace && !scalar.isPunctuation {
                capitalizeNext = false
            }
        }
        return String(chars)
    }

    /// Applies all rule-based cleanup in the order used by the dictation pipeline.
    public static func applyAll(
        _ text: String,
        outputScript: OutputScript,
        dictionary: [DictionaryEntry],
        handling: ModeTextHandling = ModeTextHandling()
    ) -> TextRulesResult {
        var current = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if handling.smartParagraphs.resolved(default: true) {
            current = expandSpokenLineBreaks(current)
        }
        if handling.cleanupMode.resolved(default: true) {
            current = removeFillers(current)
        }
        let firstPass = applyDictionary(current, entries: dictionary)
        current = firstPass.text
        var totalReplacements = firstPass.dictionaryReplacements
        if outputScript == .latin {
            current = ScriptConverter.latinize(current)
            // Dictionary entries written in Latin letters can now match Romanized speech too.
            let secondPass = applyDictionary(current, entries: dictionary)
            current = secondPass.text
            totalReplacements += secondPass.dictionaryReplacements
        }
        if handling.smartCapitalization.resolved(default: false) {
            current = smartCapitalize(current)
        }
        if handling.smartSpacing.resolved(default: true) {
            current = tidyWhitespace(current)
        } else {
            current = current.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return TextRulesResult(text: current, dictionaryReplacements: totalReplacements)
    }

    // MARK: Internal helpers

    static func replace(_ text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}

/// Decides when the cheap rules are not enough and an AI cleanup pass is worth its latency.
public enum CleanupDecider {
    public static let fillerWords: Set<String> = ["um", "uh", "erm", "uhh", "hmm", "mmm", "mhm"]

    public static func needsAICleanup(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let words = trimmed.split(whereSeparator: { $0.isWhitespace }).map { String($0) }
        guard !words.isEmpty else { return false }

        // A remaining hesitation means rules missed something.
        if words.contains(where: { fillerWords.contains(normalizeWord($0)) }) { return true }
        if CleanupGuardrails.spokenRepairBaseline(trimmed) != nil { return true }

        // Immediate repeated words are a reliable disfluency signal.
        let normalized = words.map(normalizeWord)
        for index in 1..<max(1, normalized.count) where index < normalized.count {
            if !normalized[index].isEmpty && normalized[index] == normalized[index - 1] {
                return true
            }
        }

        // Long run-on speech with no sentence punctuation benefits from punctuation repair.
        let hasTerminalPunctuation = trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?।")) != nil
        if words.count >= 14 && !hasTerminalPunctuation { return true }

        return false
    }

    /// True when cleanup can be skipped because the sentence is short and already clean.
    public static func isShortAndClean(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard words.count <= 10 else { return false }
        if needsAICleanup(trimmed) { return false }
        if trimmed.contains("\n") { return false }
        // Multi-word unpunctuated clauses benefit from punctuation and capitalization cleanup.
        let hasTerminalPunctuation = trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?।")) != nil
        if words.count >= 5 && !hasTerminalPunctuation { return false }
        return true
    }

    private static func normalizeWord(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
    }
}
