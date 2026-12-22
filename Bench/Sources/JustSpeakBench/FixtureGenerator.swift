import Foundation
import JustSpeakCore

/// Builds a small recorded fixture set with macOS `say` voices. For mixed-language clips, a single
/// native-script recording is listed twice (native script and English-letter references), because
/// the script is an output choice, not different audio.
enum FixtureGenerator {
    struct Fixture {
        var audioFile: String
        var locale: String
        var ttsText: String
        var vocabulary: [String]
        var entries: [Entry]
    }

    struct Entry {
        var id: String
        var language: String
        var script: String
        var reference: String
    }

    struct Output {
        var clips: [ClipSpec]
        var generated: [String]
        var skipped: [String]
    }

    static let fixtures: [Fixture] = [
        Fixture(
            audioFile: "english_names.wav",
            locale: "en_US",
            ttsText: "Hey Ananya, can you send the quarterly report to Rohan by Friday? Don't forget the 2,500 rupee budget and the GitHub pull request.",
            vocabulary: ["Ananya", "Rohan", "GitHub"],
            entries: [
                Entry(
                    id: "english_names",
                    language: "english",
                    script: "latin",
                    reference: "Hey Ananya, can you send the quarterly report to Rohan by Friday? Don't forget the 2,500 rupee budget and the GitHub pull request."
                ),
            ]
        ),
        Fixture(
            audioFile: "english_code.wav",
            locale: "en_US",
            ttsText: "Run kubectl get pods in the terminal, then check whether the staging API is healthy. No, don't restart the database yet.",
            vocabulary: ["kubectl", "staging", "API"],
            entries: [
                Entry(
                    id: "english_code",
                    language: "english",
                    script: "latin",
                    reference: "Run kubectl get pods in the terminal, then check whether the staging API is healthy. No, don't restart the database yet."
                ),
            ]
        ),
        Fixture(
            audioFile: "hinglish.wav",
            locale: "hi_IN",
            ttsText: "मेरा नाम अनन्या है और मुझे कल सुबह दस बजे बेंगलुरु जाना है। प्लीज़ बुक नहीं करना, बस रिमाइंडर सेट करना।",
            vocabulary: ["Ananya", "Bengaluru"],
            entries: [
                Entry(
                    id: "hinglish_native",
                    language: "hinglish",
                    script: "native",
                    reference: "मेरा नाम अनन्या है और मुझे कल सुबह दस बजे बेंगलुरु जाना है। प्लीज़ बुक नहीं करना, बस रिमाइंडर सेट करना।"
                ),
                Entry(
                    id: "hinglish_latin",
                    language: "hinglish",
                    script: "latin",
                    reference: "mera naam Ananya hai aur mujhe kal subah das baje Bengaluru jaana hai. Please book nahi karna, bas reminder set karna."
                ),
            ]
        ),
        Fixture(
            audioFile: "benglish.wav",
            locale: "bn_IN",
            ttsText: "আমার নাম অনন্যা এবং আমাকে কাল সকাল দশটায় বেঙ্গালুরু যেতে হবে। দয়া করে বুক করবেন না, শুধু একটা রিমাইন্ডার সেট করুন।",
            vocabulary: ["Ananya", "Bengaluru"],
            entries: [
                Entry(
                    id: "benglish_native",
                    language: "benglish",
                    script: "native",
                    reference: "আমার নাম অনন্যা এবং আমাকে কাল সকাল দশটায় বেঙ্গালুরু যেতে হবে। দয়া করে বুক করবেন না, শুধু একটা রিমাইন্ডার সেট করুন।"
                ),
                Entry(
                    id: "benglish_latin",
                    language: "benglish",
                    script: "latin",
                    reference: "amar naam Ananya ebong amake kal shokale doshtay Bengaluru jete hobe. Doya kore book korben na, shudhu ekta reminder set korun."
                ),
            ]
        ),
    ]

    static func run(outDirectory: URL, voiceOverrides: [String: String] = [:]) throws -> Output {
        try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
        let voices = availableVoices()
        var clips: [ClipSpec] = []
        var generated: [String] = []
        var skipped: [String] = []

        for fixture in fixtures {
            let voice: String?
            if let override = voiceOverrides[fixture.locale], !override.isEmpty {
                voice = override
            } else {
                voice = pickVoice(for: fixture.locale, from: voices)
            }
            guard let voice else {
                skipped.append("\(fixture.audioFile): no \(fixture.locale) voice found (install it in Spoken Content settings or pass a voice override)")
                continue
            }

            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent("justspeak-bench-\(UUID().uuidString).aiff")
            let output = outDirectory.appendingPathComponent(fixture.audioFile)
            do {
                try synthesize(text: fixture.ttsText, voice: voice, to: temporary)
                let samples = try WAVFile.readSamples(from: temporary)
                try? FileManager.default.removeItem(at: temporary)
                guard !samples.isEmpty else {
                    skipped.append("\(fixture.audioFile): `say` produced no audio")
                    continue
                }
                try WAVFile.write(samples: samples, to: output)
                generated.append(output.lastPathComponent)

                let seconds = String(format: "%.1f", Double(samples.count) / 16_000.0)
                for entry in fixture.entries {
                    clips.append(
                        ClipSpec(
                            id: entry.id,
                            file: fixture.audioFile,
                            reference: entry.reference,
                            language: entry.language,
                            script: entry.script,
                            vocabulary: fixture.vocabulary,
                            speaker: voice,
                            notes: "Generated with macOS say voice “\(voice)” (\(fixture.locale), \(seconds)s). Point a \(fixture.locale) voice at this text to compare engines fairly."
                        )
                    )
                }
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                skipped.append("\(fixture.audioFile): \(error.localizedDescription)")
            }
        }

        return Output(clips: clips, generated: generated, skipped: skipped)
    }

    // MARK: Voice discovery

    struct Voice {
        var name: String
        var locale: String
    }

    static func availableVoices() -> [Voice] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", "?"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        var voices: [Voice] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let prefix: Substring
            if let hash = line.firstIndex(of: "#") {
                prefix = line[..<hash]
            } else {
                prefix = line
            }
            let tokens = prefix.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 2, let locale = tokens.last, looksLikeLocale(locale) else {
                continue
            }
            let name = tokens.dropLast().joined(separator: " ")
            if !name.isEmpty {
                voices.append(Voice(name: name, locale: locale))
            }
        }
        return voices
    }

    static func looksLikeLocale(_ token: String) -> Bool {
        let parts = token.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let language = parts[0]
        let region = parts[1]
        guard (2...3).contains(language.count), region.count == 2 else { return false }
        return language.allSatisfy { $0.isLowercase && $0.isLetter }
            && region.allSatisfy { $0.isUppercase && $0.isLetter }
    }

    static func pickVoice(for locale: String, from voices: [Voice]) -> String? {
        let matches = voices.filter { $0.locale.caseInsensitiveCompare(locale) == .orderedSame }
        if let plain = matches.first(where: { !$0.name.contains("(") }) {
            return plain.name
        }
        return matches.first?.name
    }

    private static func synthesize(text: String, voice: String, to url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-o", url.path, text]
        let pipe = Pipe()
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw FixtureError.sayFailed(message.isEmpty ? "exit status \(process.terminationStatus)" : message)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw FixtureError.sayFailed("no audio file was written")
        }
    }

    enum FixtureError: Error, LocalizedError {
        case sayFailed(String)

        var errorDescription: String? {
            switch self {
            case .sayFailed(let message): return "`say` failed: \(message)"
            }
        }
    }
}
