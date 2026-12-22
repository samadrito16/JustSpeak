import Foundation

/// Converts Devanagari / Bengali and other Indic-script words to Latin letters using ICU transliteration.
/// This is a deterministic, offline fallback that is also used to normalize any engine output to Latin.
public enum ScriptConverter {
    private static let indicScalars: [ClosedRange<UInt32>] = [
        0x0900...0x097F, // Devanagari
        0x0980...0x09FF, // Bengali
        0x0A00...0x0A7F, // Gurmukhi
        0x0A80...0x0AFF, // Gujarati
        0x0B00...0x0B7F, // Oriya
        0x0B80...0x0BFF, // Tamil
        0x0C00...0x0C7F, // Telugu
        0x0C80...0x0CFF, // Kannada
        0x0D00...0x0D7F, // Malayalam
        0x0D80...0x0DFF, // Sinhala
    ]

    public static func containsIndicScript(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let value = scalar.value
            for range in indicScalars where range.contains(value) {
                return true
            }
        }
        return false
    }

    public static func containsLatinLetters(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value) {
                return true
            }
        }
        return false
    }

    public static func containsDevanagari(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }
    }

    public static func containsBengali(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0980...0x09FF).contains($0.value) }
    }

    public static func indicCharacterCount(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { count, scalar in
            let value = scalar.value
            return count + (indicScalars.contains { $0.contains(value) } ? 1 : 0)
        }
    }

    /// Applies the chosen output script. `native` leaves text untouched; `latin` transliterates Indic runs only.
    public static func apply(_ script: OutputScript, to text: String) -> String {
        switch script {
        case .native: return text
        case .latin: return latinize(text)
        }
    }

    /// Romanizes Indic-script runs while leaving Latin words, code, URLs, and numbers intact.
    public static func latinize(_ text: String) -> String {
        guard containsIndicScript(text) else { return text }
        var result = ""
        var currentIndicRun = ""

        func flushRun() {
            guard !currentIndicRun.isEmpty else { return }
            result += romanizeRun(currentIndicRun)
            currentIndicRun = ""
        }

        for character in text {
            if isIndicCharacter(character) {
                currentIndicRun.append(character)
            } else if !currentIndicRun.isEmpty && isIndicCombiningMark(character) {
                // Keep combining marks attached to the run (should already be Indic scalars, defensive).
                currentIndicRun.append(character)
            } else {
                flushRun()
                result.append(character)
            }
        }
        flushRun()
        return result
    }

    private static func romanizeRun(_ run: String) -> String {
        guard let latin = run.applyingTransform(.toLatin, reverse: false) else { return run }
        let stripped = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        return stripped
    }

    private static func isIndicCharacter(_ character: Character) -> Bool {
        for scalar in character.unicodeScalars {
            let value = scalar.value
            if indicScalars.contains(where: { $0.contains(value) }) {
                return true
            }
        }
        return false
    }

    private static func isIndicCombiningMark(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { scalar in
            let props = scalar.properties
            return props.generalCategory == .nonspacingMark
                || props.generalCategory == .spacingMark
                || props.generalCategory == .enclosingMark
        }
    }
}
