import Foundation

/// Tunable rules for validating model output against the transcript it was asked to edit.
public struct GuardrailOptions: Equatable, Sendable {
    public var minLengthRatio: Double
    public var maxLengthRatio: Double
    public var checkNumbers: Bool
    public var checkNegations: Bool
    public var checkProtectedTokens: Bool
    public var enforceLanguageScript: Bool
    public var allowSpokenRepairs: Bool

    public init(
        minLengthRatio: Double = 0.55,
        maxLengthRatio: Double = 1.65,
        checkNumbers: Bool = true,
        checkNegations: Bool = true,
        checkProtectedTokens: Bool = true,
        enforceLanguageScript: Bool = true,
        allowSpokenRepairs: Bool = false
    ) {
        self.minLengthRatio = minLengthRatio
        self.maxLengthRatio = maxLengthRatio
        self.checkNumbers = checkNumbers
        self.checkNegations = checkNegations
        self.checkProtectedTokens = checkProtectedTokens
        self.enforceLanguageScript = enforceLanguageScript
        self.allowSpokenRepairs = allowSpokenRepairs
    }

    public static let cleanup = GuardrailOptions(allowSpokenRepairs: true)
    public static let transform = GuardrailOptions(minLengthRatio: 0.35, maxLengthRatio: 2.0)
    public static let translate = GuardrailOptions(
        minLengthRatio: 0.3,
        maxLengthRatio: 3.0,
        checkNumbers: true,
        checkNegations: false,
        checkProtectedTokens: false,
        enforceLanguageScript: false
    )
    /// Custom Mode instructions (e.g. phonetic Banglish transliteration, bullet formatting, email rewrites)
    /// deliberately transform length, script, and phrasing while keeping non-empty valid text.
    public static let customMode = GuardrailOptions(
        minLengthRatio: 0.0,
        maxLengthRatio: 25.0,
        checkNumbers: false,
        checkNegations: false,
        checkProtectedTokens: false,
        enforceLanguageScript: false
    )
}

public enum GuardrailResult: Equatable, Sendable {
    case accepted(String)
    case rejected(String)
}

/// Deterministic checks that protect meaning when a model edits a transcript.
public enum CleanupGuardrails {
    public static func validate(
        raw: String,
        cleaned: String,
        languageMode: LanguageMode,
        outputScript: OutputScript,
        preferredTerms: [String] = [],
        options: GuardrailOptions = .cleanup
    ) -> GuardrailResult {
        let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCleaned.isEmpty else { return .rejected("empty") }
        if trimmedRaw == trimmedCleaned { return .accepted(trimmedCleaned) }
        guard !trimmedRaw.isEmpty else { return .accepted(trimmedCleaned) }

        let rejection = rejectionReason(
            raw: trimmedRaw, cleaned: trimmedCleaned, languageMode: languageMode,
            outputScript: outputScript, preferredTerms: preferredTerms, options: options
        )
        guard let rejection else { return .accepted(trimmedCleaned) }

        // Only relax checks for words explicitly superseded in the transcript. A repaired
        // candidate must still contain the surviving words in order, not a paraphrase or guess.
        if options.allowSpokenRepairs,
           let repaired = spokenRepairBaseline(trimmedRaw),
           repairSignature(repaired) == repairSignature(trimmedCleaned) {
            let retainedTerms = preferredTerms.filter {
                contains(term: $0, in: repaired) || !contains(term: $0, in: trimmedRaw)
            }
            if rejectionReason(
                raw: repaired, cleaned: trimmedCleaned, languageMode: languageMode,
                outputScript: outputScript, preferredTerms: retainedTerms, options: options
            ) == nil {
                return .accepted(trimmedCleaned)
            }
        }
        return .rejected(rejection)
    }

    private static func rejectionReason(
        raw trimmedRaw: String,
        cleaned trimmedCleaned: String,
        languageMode: LanguageMode,
        outputScript: OutputScript,
        preferredTerms: [String],
        options: GuardrailOptions
    ) -> String? {
        let rawLength = nonWhitespaceCount(trimmedRaw)
        let cleanedLength = nonWhitespaceCount(trimmedCleaned)
        guard cleanedLength > 0 else { return "empty" }

        // Very short transcripts get a little extra room so a one-word answer can gain punctuation.
        let shortAllowance = Double(min(rawLength, 16))
        let minLength = max(1.0, Double(rawLength) * options.minLengthRatio)
        let maxLength = max(Double(rawLength) * options.maxLengthRatio, Double(rawLength) + shortAllowance * 0.5)
        if Double(cleanedLength) < minLength || Double(cleanedLength) > maxLength {
            return "length-ratio"
        }

        if options.checkNumbers {
            let rawNumbers = extractNumbers(trimmedRaw)
            let cleanedNumbers = extractNumbers(trimmedCleaned)
            if rawNumbers != cleanedNumbers {
                return "numbers-changed"
            }
        }

        if options.checkNegations {
            if negationCounts(trimmedRaw) != negationCounts(trimmedCleaned) {
                return "negations-changed"
            }
        }

        if options.checkProtectedTokens {
            let terms = protectedTerms(raw: trimmedRaw, preferredTerms: preferredTerms)
            if terms.contains(where: { !contains(term: $0, in: trimmedCleaned) }) {
                return "protected-terms-changed"
            }
        }

        if options.enforceLanguageScript {
            let rawHasIndic = ScriptConverter.containsIndicScript(trimmedRaw)
            let cleanedHasIndic = ScriptConverter.containsIndicScript(trimmedCleaned)
            switch outputScript {
            case .latin:
                if cleanedHasIndic { return "script-changed" }
            case .native:
                if rawHasIndic != cleanedHasIndic { return "script-changed" }
            }
            if languageMode == .english {
                // English mode must not drift into another language, but allow editing text that
                // already contains non-Latin letters as long as the model doesn't increase them much.
                let rawForeign = foreignLetterRatio(trimmedRaw)
                let cleanedForeign = foreignLetterRatio(trimmedCleaned)
                if cleanedForeign > 0.35 && cleanedForeign > rawForeign + 0.25 {
                    return "language-changed"
                }
            }
            if languageMode == .hinglish {
                // Hinglish may be written in either script, but Bengali script is a different language.
                if rawHasIndic && ScriptConverter.containsBengali(trimmedCleaned) && !ScriptConverter.containsDevanagari(trimmedCleaned) && ScriptConverter.containsDevanagari(trimmedRaw) {
                    return "language-changed"
                }
            }
        }

        return nil
    }

    // MARK: Explicit spoken repairs

    private static let repairNumber = #"[-+−]?\d+(?:[.,:/-]\d+)*"#
    private static let repairName = #"\p{Lu}[\p{L}\p{M}]+"#
    private static let repairCue = #"[ \t]*(?:[,;—–][ \t]*)?(?<![\p{L}\p{N}_])(?:actually(?:[, \t]+make[ \t]+it)?|wait[, \t—–]+no(?:[, \t]+make[ \t]+it)?|scratch[ \t]+that|sorry[, \t]+make[ \t]+it)[, \t:—–]+"#
    // Case-insensitivity is limited to spoken cues, not the proper-name slots.
    private static let repairPatterns: [(regex: NSRegularExpression, template: String)] = {
        let slotRepairs = [repairNumber, repairName].flatMap { atom in
            let start = #"(?<![\p{L}\p{M}\p{N}_@#.+−:/-])"#
            let end = #"(?![\p{L}\p{M}\p{N}_@#/'’]|[.,:/-]\d)"#
            let cue = "(?>(?i:" + repairCue + "))"
            let clause = #"(?<![\p{L}\p{M}\p{N}_])([\p{L}\p{M}]+(?:[ \t]+[\p{L}\p{M}]+){0,3})[ \t]+"#
            return [
                // "meet at 5, actually meet at 6:30"
                (try! NSRegularExpression(pattern: clause + atom + cue + #"(?i:\1)[ \t]+("# + atom + ")" + end), "$1 $2"),
                // "meet at 5, actually make it 6:30"; "invite Rohan, wait no, Priya"
                (try! NSRegularExpression(pattern: start + atom + cue + "(" + atom + ")" + end), "$1"),
            ]
        }
        // "Keep the note. Email Rohan. Scratch that, text Priya." Drop only
        // the immediately preceding sentence, and require a spoken replacement.
        let sentenceRestart = try! NSRegularExpression(
            pattern: #"(\A|[.!?;][ \t]+|\n+)[^.!?;\n]+[.!?;][ \t\n]+(?i:scratch[ \t]+that)[,.!: \t—–]+(?=[\p{L}]+[ \t]+[\p{L}\p{N}])"#
        )
        return slotRepairs + [(sentenceRestart, "$1")]
    }()

    /// Build a comparison baseline from the transcript alone. Keep the repair local:
    /// only an adjacent value or an explicitly scratched sentence can be superseded.
    static func spokenRepairBaseline(_ text: String) -> String? {
        var current = text
        while true {
            let range = NSRange(current.startIndex..., in: current)
            // Apply the earliest repair first; each edit removes its cue, so chained
            // repairs are handled in spoken order without treating a later cue as global.
            let first = repairPatterns.compactMap { rule in
                rule.regex.firstMatch(in: current, range: range).map { (rule, $0) }
            }.min { $0.1.range.location < $1.1.range.location }
            guard let (rule, match) = first, let edit = Range(match.range, in: current) else { break }
            let replacement = rule.regex.replacementString(for: match, in: current, offset: 0, template: rule.template)
            current.replaceSubrange(edit, with: replacement)
        }
        return current == text ? nil : current
    }

    private static let repairTokens = try! NSRegularExpression(
        pattern: repairNumber + #"|[\p{L}\p{M}\p{N}_]+(?:['’][\p{L}\p{M}]+)*|[@#$%+=<>/&−-]"#
    )

    private static func repairSignature(_ text: String) -> [String] {
        let normalized = expandNegationContractions(TextRules.removeFillers(text).lowercased())
        let ns = normalized as NSString
        return repairTokens.matches(in: normalized, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range).replacingOccurrences(of: ",", with: "")
        }
    }

    // MARK: Metrics

    public static func nonWhitespaceCount(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { count, scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar) ? count : count + 1
        }
    }

    /// Digit runs, with thousands separators removed, in order. "1,000" and "1000" compare equal.
    public static func extractNumbers(_ text: String) -> [String] {
        let pattern = #"\d+(?:[.,:/-]\d+)*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.map { match in
            ns.substring(with: match.range).replacingOccurrences(of: ",", with: "")
        }
    }

    /// Counts negation words after expanding English contractions so "don't" and "do not" compare equal.
    public static func negationCounts(_ text: String) -> Int {
        let normalized = expandNegationContractions(text.lowercased())
        // Include combining marks so Devanagari/Bengali words such as "नहीं" survive as one token.
        let pattern = #"[\p{L}\p{M}']+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return 0 }
        let ns = normalized as NSString
        let matches = regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length))
        var count = 0
        for match in matches {
            let token = ns.substring(with: match.range).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            if negationWords.contains(token) { count += 1 }
        }
        return count
    }

    private static let negationWords: Set<String> = [
        "not", "no", "never", "none", "nobody", "nothing", "nowhere", "neither", "nor", "without", "cannot",
        "dont", "doesnt", "didnt", "isnt", "arent", "wasnt", "werent", "wont", "cant", "couldnt",
        "shouldnt", "wouldnt", "havent", "hasnt", "hadnt", "mustnt", "neednt",
        // Hindi / Hinglish
        "नहीं", "नहि", "मत", "बिना", "बिन", "nahi", "nahin", "mat", "bina",
        // Bengali / Benglish
        "না", "নেই", "নয়", "নি", "ছাড়া", "noy", "nei", "chhara",
    ]

    private static func expandNegationContractions(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "’", with: "'")
        let irregulars: [(String, String)] = [
            ("can't", "can not"), ("won't", "will not"), ("shan't", "shall not"), ("ain't", "is not"),
            ("dont", "do not"), ("doesnt", "does not"), ("didnt", "did not"), ("isnt", "is not"),
            ("arent", "are not"), ("wasnt", "was not"), ("werent", "were not"), ("wont", "will not"),
            ("cant", "can not"), ("couldnt", "could not"), ("shouldnt", "should not"), ("wouldnt", "would not"),
            ("havent", "have not"), ("hasnt", "has not"), ("hadnt", "had not"), ("mustnt", "must not"),
            ("neednt", "need not"),
        ]
        for (from, to) in irregulars {
            result = result.replacingOccurrences(of: from, with: to, options: [.caseInsensitive])
        }
        // Regular "-n't" contractions: don't -> do not, isn't -> is not.
        result = replace(result, pattern: #"(?i)\b([\p{L}]+)n't\b"#, template: "$1 not")
        return result
    }

    // MARK: Protected terms

    /// Names, acronyms, camelCase words, codes, URLs/emails, and preferred dictionary spellings.
    public static func protectedTerms(raw: String, preferredTerms: [String] = []) -> [String] {
        var terms: [String] = []
        var seen = Set<String>()

        func add(_ term: String) {
            let key = term.lowercased()
            guard !key.isEmpty, seen.insert(key).inserted else { return }
            terms.append(term)
        }

        for preferred in preferredTerms {
            let trimmed = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 { add(trimmed) }
        }

        let chunks = raw.components(separatedBy: .whitespacesAndNewlines)
        for chunk in chunks {
            var token = chunk.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            // Keep tokens such as @handle, C#, or leading dots in file extensions.
            while token.hasPrefix("'") || token.hasPrefix("\"") || token.hasPrefix("“") {
                token.removeFirst()
            }
            while token.hasSuffix("'") || token.hasSuffix("\"") || token.hasSuffix("”") {
                token.removeLast()
            }
            guard token.count >= 2 else { continue }

            let lowered = token.lowercased()
            if token.contains("@") || lowered.contains("://") || token.contains("_") || isDottedIdentifier(token) {
                add(token)
                continue
            }

            var letters = ""
            var hasInternalUppercase = false
            var hasDigit = false
            var hasLowercase = false
            var index = 0
            for character in token {
                if character.isLetter {
                    if character.isUppercase {
                        if index > 0 && hasLowercase { hasInternalUppercase = true }
                        letters.append(character)
                    } else {
                        hasLowercase = true
                    }
                } else if character.isNumber {
                    hasDigit = true
                }
                index += 1
            }
            guard !letters.isEmpty else { continue }

            if hasInternalUppercase || (hasDigit && !letters.isEmpty) {
                add(token)
                continue
            }
            if letters.count >= 2 && letters == letters.uppercased() && letters != letters.lowercased() {
                add(token)
                continue
            }
            if let first = token.first, first.isUppercase, !stopwords.contains(lowered) {
                // Negations are validated separately (and "Don't" -> "Do not" is a valid cleanup),
                // so sentence-initial contractions such as "Don't" must not be treated as names.
                let compact = lowered
                    .replacingOccurrences(of: "'", with: "")
                    .replacingOccurrences(of: "’", with: "")
                if !negationWords.contains(compact) {
                    add(token)
                }
            }
        }
        return terms
    }

    private static func isDottedIdentifier(_ token: String) -> Bool {
        guard token.contains("."), !token.hasPrefix("."), !token.hasSuffix(".") else { return false }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        return parts.allSatisfy { part in
            part.count >= 1 && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }

    private static func contains(term: String, in cleaned: String) -> Bool {
        let loweredTerm = term.lowercased()
        let isPlainWord = term.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
        if isPlainWord {
            let cleanedTokens = cleaned.components(separatedBy: .whitespacesAndNewlines).map { chunk -> String in
                chunk.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)).lowercased()
            }
            return cleanedTokens.contains(loweredTerm)
        }
        return cleaned.lowercased().contains(loweredTerm)
    }

    private static let stopwords: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those", "it", "its", "i", "i'm", "i'll", "i've", "i'd",
        "we", "we're", "we'll", "you", "you're", "they", "they're", "he", "she", "there", "here",
        "yes", "no", "ok", "okay", "well", "so", "and", "but", "or", "if", "when", "what", "how", "why",
        "who", "where", "which", "please", "let", "let's", "can", "could", "would", "should", "do", "does",
        "did", "is", "are", "was", "were", "have", "has", "had", "my", "our", "your", "their", "his", "her",
        "then", "than", "also", "just", "like", "um", "uh", "okay", "thanks", "thank", "hi", "hello", "hey",
        "today", "tomorrow", "yesterday", "maybe", "actually", "basically", "first", "second", "next", "last",
    ]

    // MARK: Language / script

    public static func foreignLetterRatio(_ text: String) -> Double {
        var total = 0
        var foreign = 0
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            total += 1
            let value = scalar.value
            let isASCIILatin = (0x41...0x5A).contains(value) || (0x61...0x7A).contains(value)
            if !isASCIILatin && !(0x00C0...0x024F).contains(value) {
                foreign += 1
            }
        }
        guard total > 0 else { return 0 }
        return Double(foreign) / Double(total)
    }

    private static func replace(_ text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
