import Foundation

/// Accuracy metrics for comparing a transcript against a reference.
/// Normalization lowercases text, folds compatibility forms, drops punctuation/symbols, and
/// collapses whitespace while preserving every script's letters, combining marks, and digits.
enum TextMetrics {
    struct Result: Codable, Equatable {
        var wer: Double
        var cer: Double
        var referenceWords: Int
        var hypothesisWords: Int
        var wordEdits: Int
        var characterEdits: Int
    }

    static func normalize(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
        var cleaned = ""
        cleaned.reserveCapacity(folded.count)
        for character in folded {
            if character.isWhitespace || character.isNewline || character.isPunctuation || character.isSymbol {
                cleaned.append(" ")
            } else {
                cleaned.append(character)
            }
        }
        return cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func words(_ text: String) -> [String] {
        normalize(text).split(separator: " ").map(String.init)
    }

    static func characters(_ text: String) -> [Character] {
        Array(normalize(text).replacingOccurrences(of: " ", with: ""))
    }

    static func editDistance<T: Equatable>(_ first: [T], _ second: [T]) -> Int {
        if first.isEmpty { return second.count }
        if second.isEmpty { return first.count }
        var previous = Array(0...second.count)
        var current = [Int](repeating: 0, count: second.count + 1)
        for i in 1...first.count {
            current[0] = i
            for j in 1...second.count {
                let substitution = first[i - 1] == second[j - 1] ? 0 : 1
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + substitution
                )
            }
            swap(&previous, &current)
        }
        return previous[second.count]
    }

    static func evaluate(reference: String, hypothesis: String) -> Result {
        let referenceWords = words(reference)
        let hypothesisWords = words(hypothesis)
        let wordEdits = editDistance(referenceWords, hypothesisWords)
        let wer: Double
        if referenceWords.isEmpty {
            wer = hypothesisWords.isEmpty ? 0 : 1
        } else {
            wer = Double(wordEdits) / Double(referenceWords.count)
        }

        let referenceCharacters = characters(reference)
        let hypothesisCharacters = characters(hypothesis)
        let characterEdits = editDistance(referenceCharacters, hypothesisCharacters)
        let cer: Double
        if referenceCharacters.isEmpty {
            cer = hypothesisCharacters.isEmpty ? 0 : 1
        } else {
            cer = Double(characterEdits) / Double(referenceCharacters.count)
        }

        return Result(
            wer: wer,
            cer: cer,
            referenceWords: referenceWords.count,
            hypothesisWords: hypothesisWords.count,
            wordEdits: wordEdits,
            characterEdits: characterEdits
        )
    }
}
