import Foundation
import JustSpeakCore

struct CLIError: Error, LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

struct OptionParser {
    var positional: [String] = []
    var values: [String: String] = [:]
    var flags: Set<String> = []

    init(arguments: [String], valueOptions: Set<String>, flagOptions: Set<String>) throws {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" {
                positional.append(contentsOf: arguments[(index + 1)...])
                break
            }
            if argument.hasPrefix("--") {
                var name = String(argument.dropFirst(2))
                var inlineValue: String?
                if let equals = name.firstIndex(of: "=") {
                    inlineValue = String(name[name.index(after: equals)...])
                    name = String(name[..<equals])
                }
                if flagOptions.contains(name) {
                    if inlineValue != nil {
                        throw CLIError("--\(name) does not take a value.")
                    }
                    flags.insert(name)
                    index += 1
                } else if valueOptions.contains(name) {
                    if let inlineValue {
                        values[name] = inlineValue
                        index += 1
                    } else {
                        guard index + 1 < arguments.count else {
                            throw CLIError("--\(name) needs a value.")
                        }
                        values[name] = arguments[index + 1]
                        index += 2
                    }
                } else {
                    throw CLIError("Unknown option --\(name). Run justspeak-bench --help.")
                }
            } else if argument.hasPrefix("-") && argument.count > 1 {
                throw CLIError("Unknown option \(argument). Run justspeak-bench --help.")
            } else {
                positional.append(argument)
                index += 1
            }
        }
    }

    func value(_ name: String) -> String? { values[name] }
    func has(_ name: String) -> Bool { flags.contains(name) }
}

enum BenchCLI {
    static let usage = """
    justspeak-bench — measure JustSpeak speech accuracy and speed

    USAGE
      justspeak-bench run <manifest.json> [options]
      justspeak-bench transcribe <audio-file> --reference <text> [options]
      justspeak-bench wer <reference> <hypothesis>
      justspeak-bench make-fixtures [--out <directory>] [--voice-en <name>] [--voice-hi <name>] [--voice-bn <name>]
      justspeak-bench --help

    RUN / TRANSCRIBE OPTIONS
      --engine, --engines <list>   Comma-separated: auto, parakeet, whisperKit, soniox, sarvam (default: auto)
      --language <mode>            Override clip language: english | hinglish | benglish
      --script <script>            Override output script: native | latin
      --vocab <a,b,c>              Extra vocabulary hints appended to each clip's vocabulary
      --local-only                 Block cloud engines (auto stays local)
      --unpaced                    Feed cloud audio as fast as possible instead of 100 ms real-time chunks
      --limit <n>                  Only run the first n clips
      --json <path>                Also write the full report as JSON
      --verbose                    Print reference and hypothesis text for each clip

    ACCURACY
      WER and CER ignore case, punctuation, and extra whitespace. Hindi/Bengali letters and
      combining marks are preserved. “release→final” measures key-up (the end of audio feeding)
      to the final transcript, the latency that matters for dictation.

    API KEYS
      Cloud engines read SONIOX_API_KEY / SARVAM_API_KEY from the environment, then the login
      Keychain entries saved by the JustSpeak app. Missing keys are reported as failures.

    FIXTURES
      make-fixtures uses macOS `say` voices to synthesize English, Hinglish, and Benglish clips
      and writes a manifest.json next to the WAV files. Hinglish/Benglish clips need Hindi and
      Bengali system voices; otherwise they are skipped with a note.
    """

    static func run(arguments: [String]) async throws -> Int {
        guard let command = arguments.first else {
            print(usage)
            return 2
        }
        let rest = Array(arguments.dropFirst())
        switch command {
        case "-h", "--help", "help":
            print(usage)
            return 0
        case "run":
            return try await runManifest(rest)
        case "transcribe":
            return try await runTranscribe(rest)
        case "wer":
            return try runWER(rest)
        case "make-fixtures":
            return try runFixtures(rest)
        default:
            throw CLIError("Unknown command “\(command)”. Run justspeak-bench --help.")
        }
    }

    // MARK: run

    private static let suiteValueOptions: Set<String> = [
        "engine", "engines", "language", "script", "vocab", "json", "limit",
    ]
    private static let suiteFlagOptions: Set<String> = ["local-only", "unpaced", "verbose"]

    private static func runManifest(_ arguments: [String]) async throws -> Int {
        if arguments.contains("-h") || arguments.contains("--help") {
            print(usage)
            return 0
        }
        let parser = try OptionParser(
            arguments: arguments,
            valueOptions: suiteValueOptions,
            flagOptions: suiteFlagOptions
        )
        guard let path = parser.positional.first else {
            throw CLIError("run needs a manifest.json path. Run justspeak-bench --help.")
        }
        if parser.positional.count > 1 {
            throw CLIError("Unexpected argument “\(parser.positional[1])”.")
        }
        let manifestURL = URL(fileURLWithPath: path).standardizedFileURL
        let manifest: BenchManifest
        do {
            manifest = try BenchManifest.load(from: manifestURL)
        } catch {
            throw CLIError("Couldn't read manifest \(manifestURL.path): \(error.localizedDescription)")
        }
        guard !manifest.clips.isEmpty else {
            throw CLIError("The manifest has no clips.")
        }
        let options = try makeOptions(parser)
        let report = await BenchRunner.run(
            manifest: manifest,
            baseDirectory: manifestURL.deletingLastPathComponent(),
            manifestLabel: manifestURL.path,
            options: options
        )
        return try finish(report: report, options: options)
    }

    private static func makeOptions(_ parser: OptionParser) throws -> BenchOptions {
        var options = BenchOptions()
        if let engines = parser.value("engines") ?? parser.value("engine") {
            options.engines = try parseEngines(engines)
        }
        if let language = parser.value("language") {
            options.languageOverride = try parseLanguage(language)
        }
        if let script = parser.value("script") {
            options.scriptOverride = try parseScript(script)
        }
        if let vocab = parser.value("vocab") {
            options.extraVocabulary = splitList(vocab)
        }
        options.localOnly = parser.has("local-only")
        options.unpaced = parser.has("unpaced")
        options.verbose = parser.has("verbose")
        options.jsonPath = parser.value("json")
        if let limit = parser.value("limit") {
            guard let value = Int(limit), value > 0 else {
                throw CLIError("--limit must be a positive integer.")
            }
            options.limit = value
        }
        return options
    }

    private static func parseEngines(_ value: String) throws -> [SpeechEngineID] {
        var engines: [SpeechEngineID] = []
        for raw in value.split(separator: ",") {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if token.isEmpty { continue }
            let engine: SpeechEngineID
            switch token {
            case "auto": engine = .auto
            case "parakeet", "fluidaudio", "parakeet-v3": engine = .parakeet
            case "whisperkit", "whisper": engine = .whisperKit
            case "soniox": engine = .soniox
            case "sarvam": engine = .sarvam
            default:
                throw CLIError("Unknown engine “\(token)”. Choose auto, parakeet, whisperKit, soniox, or sarvam.")
            }
            if !engines.contains(engine) {
                engines.append(engine)
            }
        }
        guard !engines.isEmpty else {
            throw CLIError("--engines needs at least one engine.")
        }
        return engines
    }

    private static func parseLanguage(_ value: String) throws -> LanguageMode {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "english", "en": return .english
        case "hinglish", "hi", "hindi": return .hinglish
        case "benglish", "bn", "bengali", "banglish": return .benglish
        default:
            throw CLIError("Unknown language “\(value)”. Choose english, hinglish, or benglish.")
        }
    }

    private static func parseScript(_ value: String) throws -> OutputScript {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "native": return .native
        case "latin", "english", "roman", "romanized", "english-letters": return .latin
        default:
            throw CLIError("Unknown script “\(value)”. Choose native or latin.")
        }
    }

    private static func splitList(_ value: String) -> [String] {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    // MARK: transcribe

    private static func runTranscribe(_ arguments: [String]) async throws -> Int {
        if arguments.contains("-h") || arguments.contains("--help") {
            print(usage)
            return 0
        }
        let parser = try OptionParser(
            arguments: arguments,
            valueOptions: suiteValueOptions.union(["reference", "id"]),
            flagOptions: suiteFlagOptions
        )
        guard let path = parser.positional.first else {
            throw CLIError("transcribe needs an audio file path.")
        }
        if parser.positional.count > 1 {
            throw CLIError("Unexpected argument “\(parser.positional[1])”.")
        }
        guard let reference = parser.value("reference"), !reference.isEmpty else {
            throw CLIError("transcribe needs --reference \"the expected text\" to compute accuracy.")
        }
        let audioURL = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            throw CLIError("Audio file not found: \(audioURL.path)")
        }
        let id = parser.value("id") ?? audioURL.deletingPathExtension().lastPathComponent
        let manifest = BenchManifest(
            name: "transcribe",
            defaults: nil,
            clips: [
                ClipSpec(id: id, file: audioURL.path, reference: reference),
            ]
        )
        let options = try makeOptions(parser)
        let report = await BenchRunner.run(
            manifest: manifest,
            baseDirectory: audioURL.deletingLastPathComponent(),
            manifestLabel: audioURL.path,
            options: options
        )
        return try finish(report: report, options: options)
    }

    // MARK: wer

    private static func runWER(_ arguments: [String]) throws -> Int {
        if arguments.contains("-h") || arguments.contains("--help") {
            print("usage: justspeak-bench wer <reference> <hypothesis>")
            return 0
        }
        let parser = try OptionParser(
            arguments: arguments,
            valueOptions: ["reference", "hypothesis"],
            flagOptions: []
        )
        var positional = parser.positional
        let reference = parser.value("reference") ?? (positional.isEmpty ? nil : positional.removeFirst())
        let hypothesis = parser.value("hypothesis") ?? (positional.isEmpty ? nil : positional.removeFirst())
        guard let reference, let hypothesis else {
            throw CLIError("wer needs a reference and a hypothesis. Usage: justspeak-bench wer <reference> <hypothesis>")
        }
        let result = TextMetrics.evaluate(reference: reference, hypothesis: hypothesis)
        print("words \(result.referenceWords) -> \(result.hypothesisWords) (\(result.wordEdits) edits)  WER \(formatPercent(result.wer))  CER \(formatPercent(result.cer))")
        return 0
    }

    // MARK: make-fixtures

    private static func runFixtures(_ arguments: [String]) throws -> Int {
        if arguments.contains("-h") || arguments.contains("--help") {
            print(usage)
            return 0
        }
        let parser = try OptionParser(
            arguments: arguments,
            valueOptions: ["out", "voice-en", "voice-hi", "voice-bn"],
            flagOptions: []
        )
        guard parser.positional.isEmpty else {
            throw CLIError("Unexpected argument “\(parser.positional[0])”.")
        }
        let outPath = parser.value("out") ?? "justspeak-fixtures"
        let outURL = URL(fileURLWithPath: outPath).standardizedFileURL
        var overrides: [String: String] = [:]
        if let voice = parser.value("voice-en") { overrides["en_US"] = voice }
        if let voice = parser.value("voice-hi") { overrides["hi_IN"] = voice }
        if let voice = parser.value("voice-bn") { overrides["bn_IN"] = voice }

        let output = try FixtureGenerator.run(outDirectory: outURL, voiceOverrides: overrides)
        let manifest = BenchManifest(
            name: "justspeak-fixtures",
            defaults: nil,
            clips: output.clips
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        let manifestURL = outURL.appendingPathComponent("manifest.json")
        try data.write(to: manifestURL, options: .atomic)

        for skipped in output.skipped {
            print("skipped: \(skipped)")
        }
        for file in output.generated {
            print("wrote \(outURL.appendingPathComponent(file).path)")
        }
        print("manifest: \(manifestURL.path) (\(output.clips.count) clips from \(output.generated.count) recordings)")
        if output.clips.isEmpty {
            print("No fixtures were generated. Check `say -v '?'` for available voices.")
            return 1
        }
        if !output.skipped.isEmpty {
            print("Some fixtures were skipped; see notes above.")
        }
        return 0
    }

    // MARK: Output

    private static func finish(report: BenchReport, options: BenchOptions) throws -> Int {
        printReport(report, verbose: options.verbose)
        if let jsonPath = options.jsonPath, !jsonPath.isEmpty {
            let url = URL(fileURLWithPath: jsonPath).standardizedFileURL
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(report)
            try data.write(to: url, options: .atomic)
            print("Wrote JSON report: \(url.path)")
        }
        let failures = report.engines.reduce(0) { $0 + $1.summary.failures }
        return failures > 0 ? 1 : 0
    }

    private static func printReport(_ report: BenchReport, verbose: Bool) {
        for engineReport in report.engines {
            print("")
            print("== engine \(engineReport.engineRequested) ==")
            for clip in engineReport.clips {
                if let error = clip.error {
                    print("  FAIL  \(clip.id) [\(clip.language)/\(clip.script)]  \(error)")
                    continue
                }
                let resolved = clip.resolvedEngine ?? "?"
                let placement = clip.isCloud == true ? "cloud" : "local"
                print("  ok    \(clip.id) [\(clip.language)/\(clip.script)]  \(clip.requestedEngine) -> \(resolved) (\(placement))")
                let firstPartial = clip.firstPartialMs.map { String(format: "%.0f ms", $0) } ?? "—"
                print("        WER \(formatPercent(clip.wer))  CER \(formatPercent(clip.cer))  audio \(formatSeconds(clip.audioMs))  release→final \(formatMs(clip.releaseToFinalMs))  first-partial \(firstPartial)  total \(formatSeconds(clip.totalMs))")
                if verbose {
                    print("        ref: \(clip.reference)")
                    print("        hyp: \(clip.hypothesis ?? "")")
                }
            }
            printSummaryRow(label: engineReport.engineRequested, summary: engineReport.summary)
            let resolvedKeys = engineReport.byResolvedEngine.keys.sorted()
            let realResolvedKeys = resolvedKeys.filter { $0 != "unresolved" }
            if !realResolvedKeys.isEmpty {
                for key in resolvedKeys {
                    if let summary = engineReport.byResolvedEngine[key], summary.runs > 0,
                       key != "unresolved" || summary.failures < summary.runs || engineReport.summary.failures > 0 {
                        printSummaryRow(label: "  resolved \(key)", summary: summary)
                    }
                }
            }
        }
        print("")
        print("WER/CER ignore case, punctuation, and extra whitespace. release→final = key-up (end of audio) to final transcript.")
    }

    private static func printSummaryRow(label: String, summary: EngineSummary) {
        let release = "mean \(formatMs(summary.meanReleaseToFinalMs)), p95 \(formatMs(summary.p95ReleaseToFinalMs))"
        print("  \(label): runs \(summary.runs), failed \(summary.failures), WER mean \(formatPercent(summary.meanWER)) median \(formatPercent(summary.medianWER)), CER mean \(formatPercent(summary.meanCER)), release→final \(release)")
    }

    static func formatPercent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f%%", value * 100.0)
    }

    static func formatMs(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.0f ms", value)
    }

    static func formatSeconds(_ valueMs: Double?) -> String {
        guard let valueMs else { return "—" }
        return String(format: "%.2f s", valueMs / 1000.0)
    }
}
