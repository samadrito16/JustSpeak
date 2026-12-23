import Foundation

/// Bounded, utterance-local vocabulary from editor and terminal Accessibility text.
public enum DeveloperVocabulary {
    public static let limit = 24

    private static let supportedApps: Set<String> = [
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.visualstudio.code.oss",
        "com.todesktop.230313mzl4w4u92", "com.cursor.cursor", "com.apple.dt.xcode",
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.warp-stable", "com.exafunction.warp", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm",
    ]

    private static let filenameExtensions: Set<String> = [
        "swift", "m", "mm", "h", "hpp", "c", "cc", "cpp", "cs", "go", "rs", "py", "rb", "php",
        "java", "kt", "kts", "scala", "js", "mjs", "cjs", "ts", "jsx", "tsx", "vue", "svelte",
        "html", "css", "scss", "sql", "sh", "zsh", "fish", "lua", "dart", "ex", "exs",
        "json", "yaml", "yml", "toml", "xml", "plist", "md", "txt", "lock", "pbxproj", "xcconfig",
    ]

    private static let extensionlessFiles: Set<String> = [
        "Dockerfile", "Containerfile", "Makefile", "Gemfile", "Podfile", "Fastfile",
    ]

    private static let tokens = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_@.])[\p{L}_][\p{L}\p{M}\p{N}_]*(?:[.-][\p{L}\p{M}\p{N}_]+)*(?![\p{L}\p{M}\p{N}_@])"#
    )

    public static func supports(bundleID: String?) -> Bool {
        bundleID.map { supportedApps.contains($0.lowercased()) } ?? false
    }

    static func extract(from snippets: [String]) -> [String] {
        var files: [String] = []
        var identifiers: [String] = []
        var seen = Set<String>()

        for snippet in snippets {
            let range = NSRange(snippet.startIndex..., in: snippet)
            for match in tokens.matches(in: snippet, range: range) {
                guard let span = Range(match.range, in: snippet) else { continue }
                let token = String(snippet[span])
                guard token.count <= VocabularyExtractor.maxTermLength, !seen.contains(token) else { continue }
                let ext = (token as NSString).pathExtension.lowercased()
                if filenameExtensions.contains(ext) || extensionlessFiles.contains(token) {
                    files.append(token)
                } else if !token.contains("."), !token.contains("-"), !token.hasPrefix("_"),
                          !token.hasSuffix("_"), token.contains(where: \.isLowercase),
                          token.contains("_") || token.dropFirst().contains(where: \.isUppercase) {
                    identifiers.append(token)
                } else {
                    continue
                }
                seen.insert(token)
            }
        }
        return Array((files + identifiers).prefix(limit))
    }

    /// Resolve explicit filename dictation and identifier spellings from the visible vocabulary
    /// before model cleanup. Never infer a filename or identifier that wasn't in the snapshot.
    static func apply(to text: String, terms: [String]) -> String {
        guard !terms.isEmpty, !text.isEmpty else { return text }
        var aliases: [String: Set<String>] = [:]
        for term in terms {
            let exact = NSRegularExpression.escapedPattern(for: term.lowercased())
            aliases[exact, default: []].insert(term)

            // Only expand unambiguous spoken spellings, not common prose such as "on change".
            if term.contains(".") || term.contains("_") {
                let spoken = spokenPattern(for: term)
                aliases[spoken, default: []].insert(term)
            }
        }
        let patterns = aliases.keys.sorted {
            $0.count == $1.count ? $0 < $1 : $0.count > $1.count
        }
        // Keep ambiguous matches in the expression so a shorter alias can't rewrite part of one.
        let alternatives = patterns.map { "(" + $0 + ")" }.joined(separator: "|")
        let boundary = #"[\p{L}\p{M}\p{N}_@/\\-]"#
        guard let regex = try? NSRegularExpression(
            pattern: "(?<![.])(?<!" + boundary + ")(?:" + alternatives + ")(?!" + boundary + #"|\.[\p{L}\p{N}_])"#,
            options: .caseInsensitive
        ) else { return text }

        var result = text
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            guard let index = patterns.indices.first(where: { match.range(at: $0 + 1).location != NSNotFound }),
                  let candidates = aliases[patterns[index]], candidates.count == 1,
                  let term = candidates.first, let span = Range(match.range, in: result) else { continue }
            result.replaceSubrange(span, with: term)
        }
        return result
    }

    private static func spokenPattern(for term: String) -> String {
        let splitWords = term
            .replacingOccurrences(of: #"([A-Z])([A-Z][a-z])"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
        let pieces = splitWords.split(omittingEmptySubsequences: false, whereSeparator: { ". _-".contains($0) })
        var gram = ""
        var offset = pieces.startIndex
        for character in splitWords {
            guard ". _-".contains(character) else { continue }
            gram += NSRegularExpression.escapedPattern(for: pieces[offset].lowercased())
            offset += 1
            switch character {
            case ".": gram += #"(?:[ \t]+dot[ \t]+|[ \t]*\.[ \t]*)"#
            case "_": gram += #"(?:[ \t]+underscore[ \t]+|_)"#
            case "-": gram += #"(?:[ \t]+(?:dash|hyphen)[ \t]+|-)"#
            default: gram += #"[ \t]*"#
            }
        }
        gram += NSRegularExpression.escapedPattern(for: pieces[offset].lowercased())
        return gram
    }
}
