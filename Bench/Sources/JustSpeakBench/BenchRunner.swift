import Foundation
import JustSpeakCore

// MARK: - Manifest

struct ClipSpec: Codable {
    var id: String?
    var file: String
    var reference: String
    var language: String?
    var script: String?
    var vocabulary: [String]?
    var speaker: String?
    var notes: String?

    init(
        id: String? = nil,
        file: String,
        reference: String,
        language: String? = nil,
        script: String? = nil,
        vocabulary: [String]? = nil,
        speaker: String? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.file = file
        self.reference = reference
        self.language = language
        self.script = script
        self.vocabulary = vocabulary
        self.speaker = speaker
        self.notes = notes
    }
}

struct ManifestDefaults: Codable {
    var language: String?
    var script: String?
    var vocabulary: [String]?

    init(language: String? = nil, script: String? = nil, vocabulary: [String]? = nil) {
        self.language = language
        self.script = script
        self.vocabulary = vocabulary
    }
}

struct BenchManifest: Codable {
    var name: String?
    var defaults: ManifestDefaults?
    var clips: [ClipSpec]

    init(name: String? = nil, defaults: ManifestDefaults? = nil, clips: [ClipSpec]) {
        self.name = name
        self.defaults = defaults
        self.clips = clips
    }

    static func load(from url: URL) throws -> BenchManifest {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        if let manifest = try? decoder.decode(BenchManifest.self, from: data) {
            return manifest
        }
        let clips = try decoder.decode([ClipSpec].self, from: data)
        return BenchManifest(name: url.deletingPathExtension().lastPathComponent, defaults: nil, clips: clips)
    }
}

// MARK: - Options & secrets

struct BenchOptions {
    var engines: [SpeechEngineID] = [.auto]
    var languageOverride: LanguageMode?
    var scriptOverride: OutputScript?
    var extraVocabulary: [String] = []
    var localOnly = false
    var unpaced = false
    var limit: Int?
    var verbose = false
    var jsonPath: String?
}

/// Reads cloud keys from environment variables first (handy for CI), then falls back to the same
/// login Keychain entries the app uses. Keys are never printed.
final class BenchSecrets: SecretStore, @unchecked Sendable {
    private let fallback: KeychainStore

    init(fallback: KeychainStore = KeychainStore()) {
        self.fallback = fallback
    }

    func secret(for key: SecretKey) -> String? {
        let variable: String
        switch key {
        case .soniox: variable = "SONIOX_API_KEY"
        case .sarvam: variable = "SARVAM_API_KEY"
        case .cloudCleanup: variable = "JUSTSPEAK_CLOUD_CLEANUP_API_KEY"
        case .openai: variable = "OPENAI_API_KEY"
        case .gemini: variable = "GEMINI_API_KEY"
        case .groq: variable = "GROQ_API_KEY"
        case .openrouter: variable = "OPENROUTER_API_KEY"
        case .together: variable = "TOGETHER_API_KEY"
        case .mistral: variable = "MISTRAL_API_KEY"
        case .custom: variable = "JUSTSPEAK_CUSTOM_API_KEY"
        }
        if let value = ProcessInfo.processInfo.environment[variable]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            return value
        }
        return fallback.secret(for: key)
    }

    func setSecret(_ value: String?, for key: SecretKey) throws {
        try fallback.setSecret(value, for: key)
    }
}

// MARK: - Results

struct EngineSummary: Codable {
    var runs: Int
    var failures: Int
    var meanWER: Double?
    var medianWER: Double?
    var meanCER: Double?
    var meanReleaseToFinalMs: Double?
    var p95ReleaseToFinalMs: Double?
    var meanFirstPartialMs: Double?
    var meanTotalMs: Double?
}

struct ClipResult: Codable {
    var id: String
    var file: String
    var requestedEngine: String
    var resolvedEngine: String?
    var isCloud: Bool?
    var routingReason: String?
    var language: String
    var script: String
    var reference: String
    var hypothesis: String?
    var wer: Double?
    var cer: Double?
    var referenceWords: Int?
    var hypothesisWords: Int?
    var wordEdits: Int?
    var characterEdits: Int?
    var audioMs: Double?
    var firstPartialMs: Double?
    var releaseToFinalMs: Double?
    var totalMs: Double?
    var partialCount: Int?
    var prepareMs: Double?
    var error: String?
}

struct EngineReport: Codable {
    var engineRequested: String
    var clips: [ClipResult]
    var summary: EngineSummary
    var byResolvedEngine: [String: EngineSummary]
}

struct BenchReport: Codable {
    var manifest: String
    var generatedAt: Date
    var engines: [EngineReport]
}

// MARK: - Partial tracking

private final class PartialRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var firstAt: ContinuousClock.Instant?
    private var latest: String?
    private var count = 0

    func record(_ text: String, at instant: ContinuousClock.Instant) {
        lock.lock()
        defer { lock.unlock() }
        if firstAt == nil { firstAt = instant }
        latest = text
        count += 1
    }

    func snapshot() -> (first: ContinuousClock.Instant?, latest: String?, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (firstAt, latest, count)
    }
}

// MARK: - Runner

enum BenchRunner {
    static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }

    static func friendlyError(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }

    static func run(
        manifest: BenchManifest,
        baseDirectory: URL,
        manifestLabel: String,
        options: BenchOptions
    ) async -> BenchReport {
        let secrets = BenchSecrets()
        let clock = ContinuousClock()
        let clips: [ClipSpec] = {
            if let limit = options.limit, limit > 0 {
                return Array(manifest.clips.prefix(limit))
            }
            return manifest.clips
        }()

        var engineReports: [EngineReport] = []
        for requested in options.engines {
            let router = EngineRouter(secrets: secrets)
            var results: [ClipResult] = []

            for clip in clips {
                let audioURL: URL
                if clip.file.hasPrefix("/") {
                    audioURL = URL(fileURLWithPath: clip.file)
                } else {
                    audioURL = baseDirectory.appendingPathComponent(clip.file)
                }
                let id = clip.id ?? audioURL.deletingPathExtension().lastPathComponent
                let rawLanguage = options.languageOverride?.rawValue
                    ?? clip.language
                    ?? manifest.defaults?.language
                    ?? LanguageMode.english.rawValue
                let rawScript = options.scriptOverride?.rawValue
                    ?? clip.script
                    ?? manifest.defaults?.script
                    ?? OutputScript.native.rawValue

                var result = ClipResult(
                    id: id,
                    file: audioURL.path,
                    requestedEngine: requested.rawValue,
                    resolvedEngine: nil,
                    isCloud: nil,
                    routingReason: nil,
                    language: rawLanguage,
                    script: rawScript,
                    reference: clip.reference,
                    hypothesis: nil,
                    wer: nil,
                    cer: nil,
                    referenceWords: nil,
                    hypothesisWords: nil,
                    wordEdits: nil,
                    characterEdits: nil,
                    audioMs: nil,
                    firstPartialMs: nil,
                    releaseToFinalMs: nil,
                    totalMs: nil,
                    partialCount: nil,
                    prepareMs: nil,
                    error: nil
                )

                let language = options.languageOverride ?? parseLanguage(rawLanguage)
                let script = options.scriptOverride ?? parseScript(rawScript)
                guard let language, let script else {
                    result.error = "Unknown language/script “\(rawLanguage)”/“\(rawScript)”. Use english|hinglish|benglish and native|latin."
                    results.append(result)
                    continue
                }
                result.language = language.rawValue
                result.script = script.rawValue

                var settings = AppSettings()
                settings.engineSelection = requested
                settings.languageMode = language
                settings.outputScript = script
                settings.localOnly = options.localOnly

                var seen = Set<String>()
                var vocabulary: [String] = []
                for term in (manifest.defaults?.vocabulary ?? []) + (clip.vocabulary ?? []) + options.extraVocabulary {
                    let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted {
                        vocabulary.append(trimmed)
                    }
                }

                let prepareStart = clock.now
                do {
                    let decision = try await router.prepare(settings: settings)
                    result.prepareMs = milliseconds(prepareStart.duration(to: clock.now))
                    result.resolvedEngine = decision.engine.rawValue
                    result.isCloud = decision.isCloud
                    result.routingReason = decision.reason
                } catch {
                    result.prepareMs = milliseconds(prepareStart.duration(to: clock.now))
                    result.error = friendlyError(error)
                    results.append(result)
                    continue
                }

                do {
                    let samples = try WAVFile.readSamples(from: audioURL)
                    guard !samples.isEmpty else {
                        throw AudioFileError.emptyFile
                    }
                    result.audioMs = Double(samples.count) / 16_000.0 * 1000.0

                    let runStart = clock.now
                    let routed = try await router.makeSession(settings: settings, vocabulary: vocabulary)
                    result.resolvedEngine = routed.decision.engine.rawValue
                    result.isCloud = routed.decision.isCloud
                    result.routingReason = routed.decision.reason

                    let recorder = PartialRecorder()
                    let partialTask = Task {
                        for await partial in routed.session.partials {
                            if Task.isCancelled { break }
                            recorder.record(partial, at: clock.now)
                        }
                    }

                    let paced = routed.decision.isCloud && !options.unpaced
                    let chunkSize = 1600
                    let feedStart = clock.now
                    var offset = 0
                    var chunkIndex = 0
                    while offset < samples.count {
                        let end = min(offset + chunkSize, samples.count)
                        await routed.session.feed(Array(samples[offset..<end]))
                        offset = end
                        chunkIndex += 1
                        if paced {
                            let targetMs = Double(chunkIndex) * 100.0
                            let elapsedMs = milliseconds(feedStart.duration(to: clock.now))
                            if targetMs > elapsedMs {
                                let nanos = UInt64((targetMs - elapsedMs) * 1_000_000.0)
                                try? await Task.sleep(nanoseconds: nanos)
                            }
                        }
                    }
                    let feedEnd = clock.now
                    let transcript = try await routed.session.finish()
                    let doneAt = clock.now
                    partialTask.cancel()

                    let partials = recorder.snapshot()
                    let hypothesis = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let metrics = TextMetrics.evaluate(reference: clip.reference, hypothesis: hypothesis)

                    result.hypothesis = hypothesis
                    result.wer = metrics.wer
                    result.cer = metrics.cer
                    result.referenceWords = metrics.referenceWords
                    result.hypothesisWords = metrics.hypothesisWords
                    result.wordEdits = metrics.wordEdits
                    result.characterEdits = metrics.characterEdits
                    result.firstPartialMs = partials.first.map { milliseconds(feedStart.duration(to: $0)) }
                    result.releaseToFinalMs = milliseconds(feedEnd.duration(to: doneAt))
                    result.totalMs = milliseconds(runStart.duration(to: doneAt))
                    result.partialCount = partials.count
                } catch {
                    result.error = friendlyError(error)
                }
                results.append(result)
            }

            var byResolved: [String: [ClipResult]] = [:]
            for result in results {
                let key = result.resolvedEngine ?? "unresolved"
                byResolved[key, default: []].append(result)
            }
            let resolvedSummaries = byResolved.mapValues { summarize($0) }
            engineReports.append(
                EngineReport(
                    engineRequested: requested.rawValue,
                    clips: results,
                    summary: summarize(results),
                    byResolvedEngine: resolvedSummaries
                )
            )
        }

        return BenchReport(manifest: manifestLabel, generatedAt: Date(), engines: engineReports)
    }

    private static func parseLanguage(_ raw: String) -> LanguageMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "english", "en": return .english
        case "hinglish", "hi", "hindi": return .hinglish
        case "benglish", "bn", "bengali", "banglish": return .benglish
        default: return nil
        }
    }

    private static func parseScript(_ raw: String) -> OutputScript? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "native": return .native
        case "latin", "english", "roman", "romanized", "english-letters": return .latin
        default: return nil
        }
    }

    static func summarize(_ clips: [ClipResult]) -> EngineSummary {
        let ok = clips.filter { $0.error == nil }
        let failures = clips.count - ok.count
        func mean(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            return values.reduce(0, +) / Double(values.count)
        }
        func median(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            let sorted = values.sorted()
            let middle = sorted.count / 2
            if sorted.count % 2 == 0 {
                return (sorted[middle - 1] + sorted[middle]) / 2
            }
            return sorted[middle]
        }
        func p95(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            let sorted = values.sorted()
            let index = min(sorted.count - 1, max(0, Int(ceil(0.95 * Double(sorted.count))) - 1))
            return sorted[index]
        }
        let wers = ok.compactMap(\.wer)
        let cers = ok.compactMap(\.cer)
        let latencies = ok.compactMap(\.releaseToFinalMs)
        let totals = ok.compactMap(\.totalMs)
        let firstPartials = ok.compactMap(\.firstPartialMs)
        return EngineSummary(
            runs: clips.count,
            failures: failures,
            meanWER: mean(wers),
            medianWER: median(wers),
            meanCER: mean(cers),
            meanReleaseToFinalMs: mean(latencies),
            p95ReleaseToFinalMs: p95(latencies),
            meanFirstPartialMs: mean(firstPartials),
            meanTotalMs: mean(totals)
        )
    }
}
