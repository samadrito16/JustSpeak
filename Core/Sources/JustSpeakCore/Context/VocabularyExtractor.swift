import Foundation

/// Builds the term list used for decode-time vocabulary boosting and keyterms.
/// Dictionary entries always come first; context words are untrusted data and are reduced to
/// short, name-like tokens (capitalized, acronyms, camelCase, or containing digits).
public enum VocabularyExtractor {
    public static let defaultLimit = 60
    public static let maxTermLength = 48

    public static func extract(
        dictionary: [DictionaryEntry],
        selectedText: String? = nil,
        surroundingText: String? = nil,
        extras: [String] = [],
        limit: Int = defaultLimit
    ) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []

        func add(_ raw: String) {
            guard terms.count < limit else { return }
            guard let cleaned = sanitize(raw) else { return }
            let key = cleaned.lowercased()
            guard seen.insert(key).inserted else { return }
            terms.append(cleaned)
        }

        for term in extras { add(term) }
        for entry in dictionary where entry.enabled {
            for term in entry.boostTerms { add(term) }
        }
        for source in [selectedText, surroundingText].compactMap({ $0 }) {
            for token in nameLikeTokens(in: source) { add(token) }
        }
        return terms
    }

    /// Removes control characters and limits length; returns nil when nothing useful remains.
    public static func sanitize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var result = ""
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) {
                if scalar == " " || scalar == "\t" || scalar == "\n" { result.append(" ") }
                continue
            }
            result.unicodeScalars.append(scalar)
        }
        result = result.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        guard result.count >= 2, result.count <= maxTermLength else { return nil }
        guard result.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return nil }
        // Reject emails, URLs, and paths: they make poor hotword terms.
        if result.contains("@") || result.contains("://") || result.contains("/") || result.contains("\\") { return nil }
        return result
    }

    public static func nameLikeTokens(in text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var tokens: [String] = []
        let pattern = #"[\p{L}\p{N}][\p{L}\p{N}'’._-]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            var token = ns.substring(with: match.range)
            token = token.trimmingCharacters(in: CharacterSet(charactersIn: "._-'’"))
            guard token.count >= 2, token.count <= maxTermLength else { continue }
            let letters = token.filter { $0.isLetter }
            guard letters.count >= 2 else { continue }
            if looksNameLike(token) {
                tokens.append(token)
            }
        }
        return tokens
    }

    static func looksNameLike(_ token: String) -> Bool {
        let characters = Array(token)
        // Contains an uppercase letter after the first character (camelCase, OpenAI, iPhone).
        if characters.dropFirst().contains(where: { $0.isUppercase }) { return true }
        // Acronym or all-caps word of at least two letters (API, AWS, NYC).
        let letters = characters.filter { $0.isLetter }
        if letters.count >= 2, letters.allSatisfy({ $0.isUppercase }) { return true }
        // Starts with a capital and is not a common sentence starter.
        if let first = characters.first, first.isUppercase, !commonWords.contains(token.lowercased()) {
            return !letters.allSatisfy { $0.isLowercase } && token.count >= 3
        }
        // Product-style token with digits and letters (GPT4, v2, S23).
        if token.contains(where: { $0.isNumber }) && letters.count >= 1 { return true }
        return false
    }

    private static let commonWords: Set<String> = [
        "the", "this", "that", "these", "those", "there", "here", "what", "when", "where", "which", "who",
        "why", "how", "and", "but", "for", "with", "from", "have", "has", "had", "was", "were", "are", "is",
        "you", "your", "our", "their", "his", "her", "its", "they", "them", "then", "than", "she", "him",
        "can", "could", "would", "should", "will", "shall", "may", "might", "must", "not", "yes", "okay",
        "please", "thanks", "thank", "hello", "hi", "hey", "just", "like", "also", "very", "really", "some",
        "any", "all", "each", "every", "more", "most", "other", "into", "onto", "about", "after", "before",
        "because", "while", "though", "although", "however", "today", "tomorrow", "yesterday", "now", "new",
    ]
}
