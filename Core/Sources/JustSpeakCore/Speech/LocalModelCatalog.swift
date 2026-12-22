import FluidAudio
import Foundation
import Speech
import WhisperKit

public enum LocalModelBackend: Equatable, Sendable {
    case parakeetTDT(AsrModelVersion)
    case cohere(CohereAsrConfig.Model)
    case unifiedParakeetEnglish
    case unifiedNemotronMultilingual
    case parakeetEOU(StreamingChunkSize)
    case senseVoice
    case canary
    case nemotronLite
    case whisperKit(variant: String)
    case appleSpeechAnalyzer

    public var isBuiltIn: Bool {
        if case .appleSpeechAnalyzer = self { return true }
        return false
    }

    public var fluidAudioRepo: Repo? {
        switch self {
        case .parakeetTDT(let version):
            switch version {
            case .v2: return .parakeetV2
            case .v3: return .parakeetV3
            case .redux: return .parakeetRedux
            case .ultra: return .parakeetUltra
            case .phonon2: return .phonon2
            case .phonon25: return .phonon25
            case .bark3: return .bark3
            case .bark3Clean: return .bark3Clean
            case .tdtCtc110m: return .parakeetTdtCtc110m
            case .tdtJa: return .parakeetJa
            }
        case .cohere(let model):
            return model.repo
        case .unifiedParakeetEnglish:
            return .parakeetUnified
        case .unifiedNemotronMultilingual:
            return .nemotronUnified
        case .parakeetEOU(let chunk):
            switch chunk {
            case .ms160: return .parakeetEou160
            case .ms320: return .parakeetEou320
            case .ms1280: return .parakeetEou1280
            }
        case .senseVoice:
            return .senseVoiceSmall
        case .canary:
            return .canary1bV2
        case .nemotronLite:
            return .nemotron35TranscribeLite
        case .whisperKit, .appleSpeechAnalyzer:
            return nil
        }
    }

    public var whisperVariant: String? {
        if case .whisperKit(let variant) = self { return variant }
        return nil
    }

    public var requiredFiles: Set<String> {
        switch self {
        case .cohere(let model):
            switch model {
            case .transcribeMarch2026:
                return ModelNames.CohereTranscribe.requiredModels
            case .transcribe2Nano:
                return ModelNames.CohereTranscribe.requiredModelsNanoWithWordTimestamps
            case .transcribe2:
                return ModelNames.CohereTranscribe.requiredModelsWithWordTimestamps
            }
        case .unifiedParakeetEnglish:
            return ModelNames.ParakeetUnified.requiredModels(variant: "offline")
        case .unifiedNemotronMultilingual:
            return ModelNames.NemotronUnified.requiredModels(variant: "offline")
        case .parakeetEOU:
            return ModelNames.ParakeetEOU.requiredModels
        case .nemotronLite:
            return ModelNames.NemotronTranscribeLite.requiredModels
        default:
            return []
        }
    }

    public var speechEngineID: SpeechEngineID {
        switch self {
        case .whisperKit: return .whisperKit
        default: return .parakeet
        }
    }
}

public enum LocalModelLanguageScope: String, Codable, Sendable {
    case english = "English"
    case multilingual = "Multilingual"
    case japanese = "Japanese"
}

public enum LocalModelBrand: String, Codable, Sendable {
    case cohere
    case nvidia
    case conway
    case phonon
    case openai
    case senseVoice
    case apple
}

public struct LocalModelSpec: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let sizeLabel: String
    public let languageScope: LocalModelLanguageScope
    public let supportsIndic: Bool
    public let accuracy: Double
    public let speed: Double
    public let recommended: Bool
    public let brand: LocalModelBrand
    public let backend: LocalModelBackend

    public init(
        id: String,
        name: String,
        description: String,
        sizeLabel: String,
        languageScope: LocalModelLanguageScope,
        supportsIndic: Bool = false,
        accuracy: Double,
        speed: Double,
        recommended: Bool = false,
        brand: LocalModelBrand? = nil,
        backend: LocalModelBackend
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.sizeLabel = sizeLabel
        self.languageScope = languageScope
        self.supportsIndic = supportsIndic
        self.accuracy = accuracy
        self.speed = speed
        self.recommended = recommended
        if let brand {
            self.brand = brand
        } else {
            switch backend {
            case .cohere: self.brand = .cohere
            case .parakeetTDT(let v):
                switch v {
                case .bark3, .bark3Clean: self.brand = .conway
                case .phonon2, .phonon25: self.brand = .phonon
                default: self.brand = .nvidia
                }
            case .unifiedParakeetEnglish, .unifiedNemotronMultilingual, .parakeetEOU, .canary, .nemotronLite:
                self.brand = .nvidia
            case .senseVoice:
                self.brand = .senseVoice
            case .whisperKit:
                self.brand = .openai
            case .appleSpeechAnalyzer:
                self.brand = .apple
            }
        }
        self.backend = backend
    }
}

/// All free, downloadable on-device speech-to-text models supported by JustSpeak.
public enum LocalModelCatalog {
    public static let defaultModelID = "parakeet-v3"
    public static let defaultMultilingualIndicID = "whisper-large-v3-turbo"

    public static let all: [LocalModelSpec] = [
        // Recommended & top accuracy / speed CoreML models (FluidAudio)
        LocalModelSpec(
            id: "cohere-transcribe-2-nano",
            name: "Cohere Transcribe 2 Nano",
            description: "Fast, compact local model for 14 languages with auto-detect.",
            sizeLabel: "457 MB",
            languageScope: .multilingual,
            accuracy: 4.5,
            speed: 5.0,
            recommended: true,
            backend: .cohere(.transcribe2Nano)
        ),
        LocalModelSpec(
            id: "parakeet-ultra",
            name: "Parakeet Ultra",
            description: "Moondream's upgrade of Parakeet V3: more accurate in 25 languages at the same speed.",
            sizeLabel: "632 MB",
            languageScope: .multilingual,
            accuracy: 4.5,
            speed: 4.5,
            backend: .parakeetTDT(.ultra)
        ),
        LocalModelSpec(
            id: "cohere-transcribe-2",
            name: "Cohere Transcribe 2",
            description: "Highest-accuracy local model for 14 languages with auto-detect.",
            sizeLabel: "3.7 GB",
            languageScope: .multilingual,
            accuracy: 5.0,
            speed: 4.0,
            backend: .cohere(.transcribe2)
        ),
        LocalModelSpec(
            id: "parakeet-v3",
            name: "Parakeet TDT 0.6B v3",
            description: "Ultra-fast NVIDIA FastConformer model for 25 languages with vocabulary boosting.",
            sizeLabel: "496 MB",
            languageScope: .multilingual,
            accuracy: 4.0,
            speed: 4.5,
            backend: .parakeetTDT(.v3)
        ),
        LocalModelSpec(
            id: "bark-3",
            name: "Bark 3.0",
            description: "English-only Parakeet by Conway Research, tuned for verbatim accuracy.",
            sizeLabel: "436 MB",
            languageScope: .english,
            accuracy: 4.5,
            speed: 4.5,
            backend: .parakeetTDT(.bark3)
        ),
        LocalModelSpec(
            id: "bark-3-clean",
            name: "Bark 3.0 Clean",
            description: "English-only Bark 3.0 trained to drop fillers, false starts, and repeats.",
            sizeLabel: "410 MB",
            languageScope: .english,
            accuracy: 4.5,
            speed: 4.5,
            backend: .parakeetTDT(.bark3Clean)
        ),
        LocalModelSpec(
            id: "parakeet-unified-0.6b",
            name: "Parakeet Unified 0.6B",
            description: "Unified English FastConformer-RNNT on the Neural Engine.",
            sizeLabel: "1.2 GB",
            languageScope: .english,
            accuracy: 4.5,
            speed: 4.5,
            backend: .unifiedParakeetEnglish
        ),
        LocalModelSpec(
            id: "parakeet-redux",
            name: "Parakeet Redux",
            description: "Compact 2-bit ternary Parakeet by Moondream: 25 languages at a third of Ultra's size.",
            sizeLabel: "220 MB",
            languageScope: .multilingual,
            accuracy: 4.0,
            speed: 4.5,
            backend: .parakeetTDT(.redux)
        ),
        LocalModelSpec(
            id: "phonon-2",
            name: "Phonon-2",
            description: "Compact English-only Parakeet by Fermion Research.",
            sizeLabel: "358 MB",
            languageScope: .english,
            accuracy: 4.0,
            speed: 4.5,
            backend: .parakeetTDT(.phonon2)
        ),
        LocalModelSpec(
            id: "phonon-2.5",
            name: "Phonon-2.5",
            description: "Multilingual sparse Parakeet optimized for the Neural Engine.",
            sizeLabel: "360 MB",
            languageScope: .multilingual,
            accuracy: 4.2,
            speed: 4.5,
            backend: .parakeetTDT(.phonon25)
        ),
        LocalModelSpec(
            id: "parakeet-v2",
            name: "Parakeet TDT 0.6B v2",
            description: "Fast English-only transcription on NVIDIA FastConformer v2.",
            sizeLabel: "496 MB",
            languageScope: .english,
            accuracy: 4.5,
            speed: 4.5,
            backend: .parakeetTDT(.v2)
        ),
        LocalModelSpec(
            id: "nemotron-unified-0.6b",
            name: "Nemotron Unified 0.6B",
            description: "Multilingual FastConformer-RNNT for 25 European languages with auto-detect.",
            sizeLabel: "665 MB",
            languageScope: .multilingual,
            accuracy: 4.0,
            speed: 4.5,
            backend: .unifiedNemotronMultilingual
        ),
        LocalModelSpec(
            id: "nemotron-3.5-transcribe-lite",
            name: "Nemotron 3.5 Transcribe Lite",
            description: "NVIDIA encoder + CTC timestamp head for fast local transcription.",
            sizeLabel: "1.3 GB",
            languageScope: .english,
            accuracy: 4.3,
            speed: 4.0,
            backend: .nemotronLite
        ),
        LocalModelSpec(
            id: "canary-1b-v2",
            name: "Canary 1B v2",
            description: "NVIDIA 1B encoder-decoder model for 25 European languages.",
            sizeLabel: "900 MB",
            languageScope: .multilingual,
            accuracy: 4.5,
            speed: 3.5,
            backend: .canary
        ),
        LocalModelSpec(
            id: "sensevoice-small",
            name: "SenseVoice Small",
            description: "Fast non-autoregressive multilingual model (50+ languages, incl. CJK & English).",
            sizeLabel: "230 MB",
            languageScope: .multilingual,
            accuracy: 4.0,
            speed: 5.0,
            backend: .senseVoice
        ),
        LocalModelSpec(
            id: "parakeet-eou-120m",
            name: "Parakeet EOU 120M",
            description: "Ultra-light streaming English model with end-of-utterance detection.",
            sizeLabel: "85 MB",
            languageScope: .english,
            accuracy: 3.5,
            speed: 5.0,
            backend: .parakeetEOU(.ms320)
        ),
        LocalModelSpec(
            id: "parakeet-tdt-ctc-110m",
            name: "Parakeet TDT-CTC 110M",
            description: "Lightweight hybrid English model with fused preprocessor and encoder.",
            sizeLabel: "110 MB",
            languageScope: .english,
            accuracy: 3.5,
            speed: 5.0,
            backend: .parakeetTDT(.tdtCtc110m)
        ),
        LocalModelSpec(
            id: "parakeet-ja",
            name: "Parakeet 0.6B Japanese",
            description: "Dedicated Japanese TDT model optimized for Apple Silicon.",
            sizeLabel: "490 MB",
            languageScope: .japanese,
            accuracy: 4.2,
            speed: 4.5,
            backend: .parakeetTDT(.tdtJa)
        ),

        // WhisperKit models (multilingual variants support Hindi & Bengali offline!)
        LocalModelSpec(
            id: "whisper-large-v3-turbo",
            name: "Whisper Large v3 Turbo",
            description: "Offline multilingual model with Hindi & Bengali support for Hinglish/Benglish.",
            sizeLabel: "1.5 GB",
            languageScope: .multilingual,
            supportsIndic: true,
            accuracy: 4.0,
            speed: 3.5,
            backend: .whisperKit(variant: "openai_whisper-large-v3-v20240930_turbo")
        ),
        LocalModelSpec(
            id: "whisper-large-v3-turbo-q",
            name: "Whisper Large v3 Turbo (Quantized)",
            description: "Compact quantized Whisper Turbo with Hindi & Bengali support and low memory use.",
            sizeLabel: "632 MB",
            languageScope: .multilingual,
            supportsIndic: true,
            accuracy: 3.5,
            speed: 4.0,
            backend: .whisperKit(variant: "openai_whisper-large-v3-v20240930_turbo_632MB")
        ),
        LocalModelSpec(
            id: "distil-whisper-large-v3-turbo",
            name: "Distil-Whisper Large v3 Turbo",
            description: "Distilled English-only Whisper: faster than Turbo with strong accuracy.",
            sizeLabel: "600 MB",
            languageScope: .english,
            accuracy: 3.5,
            speed: 4.0,
            backend: .whisperKit(variant: "distil-whisper_distil-large-v3_turbo_600MB")
        ),
        LocalModelSpec(
            id: "distil-whisper-large-v3",
            name: "Distil-Whisper Large v3",
            description: "Full distilled English-only Whisper model.",
            sizeLabel: "1.5 GB",
            languageScope: .english,
            accuracy: 3.8,
            speed: 3.5,
            backend: .whisperKit(variant: "distil-whisper_distil-large-v3")
        ),
        LocalModelSpec(
            id: "whisper-large-v3",
            name: "Whisper Large v3",
            description: "Maximum offline Whisper accuracy across 99 languages incl. Hindi & Bengali.",
            sizeLabel: "2.9 GB",
            languageScope: .multilingual,
            supportsIndic: true,
            accuracy: 4.5,
            speed: 2.5,
            backend: .whisperKit(variant: "openai_whisper-large-v3")
        ),
        LocalModelSpec(
            id: "whisper-large-v3-q",
            name: "Whisper Large v3 (Quantized)",
            description: "Quantized Large v3 for lower RAM and faster loads.",
            sizeLabel: "947 MB",
            languageScope: .multilingual,
            supportsIndic: true,
            accuracy: 4.0,
            speed: 3.0,
            backend: .whisperKit(variant: "openai_whisper-large-v3_947MB")
        ),
        LocalModelSpec(
            id: "whisper-large-v2",
            name: "Whisper Large v2",
            description: "High offline accuracy across 99 languages; captures fine details well.",
            sizeLabel: "2.9 GB",
            languageScope: .multilingual,
            supportsIndic: true,
            accuracy: 3.8,
            speed: 2.5,
            backend: .whisperKit(variant: "openai_whisper-large-v2")
        ),
        LocalModelSpec(
            id: "whisper-small",
            name: "Whisper Small",
            description: "Balanced on-device multilingual model for everyday dictation.",
            sizeLabel: "465 MB",
            languageScope: .multilingual,
            supportsIndic: true,
            accuracy: 3.0,
            speed: 4.0,
            backend: .whisperKit(variant: "openai_whisper-small")
        ),
        LocalModelSpec(
            id: "whisper-small-en",
            name: "Whisper Small (English)",
            description: "Fast balanced English-only Whisper model.",
            sizeLabel: "465 MB",
            languageScope: .english,
            accuracy: 3.2,
            speed: 4.0,
            backend: .whisperKit(variant: "openai_whisper-small.en")
        ),
        LocalModelSpec(
            id: "whisper-base",
            name: "Whisper Base",
            description: "Quick offline multilingual model for short memos.",
            sizeLabel: "141 MB",
            languageScope: .multilingual,
            supportsIndic: true,
            accuracy: 2.0,
            speed: 4.5,
            backend: .whisperKit(variant: "openai_whisper-base")
        ),
        LocalModelSpec(
            id: "whisper-tiny",
            name: "Whisper Tiny",
            description: "Tiniest multilingual model for instant notes; limited accuracy.",
            sizeLabel: "75 MB",
            languageScope: .multilingual,
            supportsIndic: true,
            accuracy: 1.0,
            speed: 5.0,
            backend: .whisperKit(variant: "openai_whisper-tiny")
        ),
        LocalModelSpec(
            id: "whisper-tiny-en",
            name: "Whisper Tiny (English)",
            description: "Tiniest English-only Whisper model for instant voice notes.",
            sizeLabel: "75 MB",
            languageScope: .english,
            accuracy: 1.2,
            speed: 5.0,
            backend: .whisperKit(variant: "openai_whisper-tiny.en")
        ),

        // Built-in macOS 26 engine
        LocalModelSpec(
            id: "apple-speech-analyzer",
            name: "Apple Speech Analyzer",
            description: "Built-in on-device speech recognition in macOS 26+ (single language per session).",
            sizeLabel: "Built-in",
            languageScope: .multilingual,
            accuracy: 4.0,
            speed: 5.0,
            backend: .appleSpeechAnalyzer
        ),
    ]

    public static func spec(id: String) -> LocalModelSpec? {
        if let builtIn = all.first(where: { $0.id == id || $0.backend.whisperVariant == id }) {
            return builtIn
        }
        if id.hasPrefix("whisper-live:") {
            let variant = String(id.dropFirst("whisper-live:".count))
            return customWhisperSpec(variant: variant)
        }
        return nil
    }

    public static func customWhisperSpec(variant: String) -> LocalModelSpec {
        let clean = variant.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = all.first(where: { $0.backend.whisperVariant == clean }) {
            return existing
        }
        let isEnglishOnly = clean.lowercased().hasSuffix(".en") || clean.lowercased().contains("english")
        let readable = clean
            .replacingOccurrences(of: "openai_whisper-", with: "Whisper ")
            .replacingOccurrences(of: "distil-whisper_distil-", with: "Distil-Whisper ")
            .replacingOccurrences(of: "_", with: " ")
        return LocalModelSpec(
            id: "whisper-live:\(clean)",
            name: readable,
            description: "Hugging Face WhisperKit Core ML variant (\(clean)).",
            sizeLabel: "Remote",
            languageScope: isEnglishOnly ? .english : .multilingual,
            supportsIndic: !isEnglishOnly,
            accuracy: 3.5,
            speed: 3.5,
            backend: .whisperKit(variant: clean)
        )
    }
}

/// Manages checking, downloading (with progress), and removing local speech models on disk.
public enum LocalModelManager {
    public static var fluidAudioModelsRoot: URL {
        MLModelConfigurationUtils.defaultModelsDirectory(for: nil)
    }

    public static var whisperKitDownloadBase: URL {
        AppPaths.supportDirectory
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("WhisperKit", isDirectory: true)
    }

    public static var appCachesDirectory: URL {
        let cachesBase = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
        let bundleID = Bundle.main.bundleIdentifier ?? "com.justspeak.app"
        return cachesBase.appendingPathComponent(bundleID, isDirectory: true)
    }

    public static var defaultCacheDirectoriesToClear: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cachesBase = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Caches", isDirectory: true)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Documents", isDirectory: true)
        var dirs: [URL] = [
            cachesBase.appendingPathComponent("com.justspeak.app", isDirectory: true),
            docs.appendingPathComponent("huggingface", isDirectory: true),
            home.appendingPathComponent(".cache/fluidaudio", isDirectory: true),
        ]
        let currentAppCache = appCachesDirectory.standardizedFileURL
        if !dirs.contains(where: { $0.standardizedFileURL.path == currentAppCache.path }) {
            dirs.append(currentAppCache)
        }
        return dirs
    }

    public static func localDirectory(for spec: LocalModelSpec) -> URL? {
        switch spec.backend {
        case .appleSpeechAnalyzer:
            return nil
        case .whisperKit(let variant):
            let repoDir = whisperKitDownloadBase
                .appendingPathComponent("models", isDirectory: true)
                .appendingPathComponent("argmaxinc", isDirectory: true)
                .appendingPathComponent("whisperkit-coreml", isDirectory: true)
                .appendingPathComponent(variant, isDirectory: true)
            return repoDir
        default:
            guard let repo = spec.backend.fluidAudioRepo else { return nil }
            return fluidAudioModelsRoot.appendingPathComponent(repo.folderName, isDirectory: true)
        }
    }

    public static func isDownloaded(_ spec: LocalModelSpec) -> Bool {
        if spec.backend.isBuiltIn { return true }
        switch spec.backend {
        case .parakeetTDT(let version):
            return AsrModels.modelsExist(
                at: AsrModels.defaultCacheDirectory(for: version),
                version: version,
                encoderPrecision: .int8
            )
        case .senseVoice:
            guard let dir = localDirectory(for: spec) else { return false }
            return SenseVoiceModels.modelsExist(at: dir, precision: .fp16)
        case .canary:
            guard let dir = localDirectory(for: spec) else { return false }
            return CanaryModels.modelsExist(at: dir, precision: .int4)
        case .whisperKit:
            guard let dir = localDirectory(for: spec) else { return false }
            let required = ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"]
            return required.allSatisfy { isValidCompiledBundle(dir.appendingPathComponent($0)) }
        case .unifiedParakeetEnglish, .unifiedNemotronMultilingual, .cohere, .parakeetEOU, .nemotronLite:
            guard let dir = localDirectory(for: spec) else { return false }
            return verifyFluidAudioRequiredFiles(spec.backend.requiredFiles, in: dir)
        case .appleSpeechAnalyzer:
            return true
        }
    }

    public static func hasPartialFiles(_ spec: LocalModelSpec) -> Bool {
        guard !spec.backend.isBuiltIn, !isDownloaded(spec),
              let dir = localDirectory(for: spec) else {
            return false
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return false
        }
        return !contents.isEmpty
    }

    static func isValidCompiledBundle(_ url: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        return fm.fileExists(atPath: url.appendingPathComponent("coremldata.bin").path)
    }

    private static func verifyFluidAudioRequiredFiles(_ required: Set<String>, in dir: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        for item in required {
            let target = dir.appendingPathComponent(item)
            if item.hasSuffix(".mlmodelc") {
                guard isValidCompiledBundle(target) else { return false }
            } else {
                guard fm.fileExists(atPath: target.path) else { return false }
            }
        }
        return true
    }

    public static func downloadedIDs(among specs: [LocalModelSpec] = LocalModelCatalog.all) -> Set<String> {
        Set(specs.filter { isDownloaded($0) }.map(\.id))
    }

    /// IDs of local models that are actually downloaded on disk (excluding built-in system models).
    public static func downloadedDiskModelIDs(among specs: [LocalModelSpec] = LocalModelCatalog.all) -> Set<String> {
        Set(specs.filter { !$0.backend.isBuiltIn && isDownloaded($0) }.map(\.id))
    }

    public static func partialIDs(among specs: [LocalModelSpec] = LocalModelCatalog.all) -> Set<String> {
        Set(specs.filter { hasPartialFiles($0) }.map(\.id))
    }

    /// Scans locally cached WhisperKit variant directories not in the static catalog.
    public static func onDiskWhisperSpecs() -> [LocalModelSpec] {
        let repoRoot = whisperKitDownloadBase
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent("argmaxinc", isDirectory: true)
            .appendingPathComponent("whisperkit-coreml", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: repoRoot.path) else {
            return []
        }
        let known = Set(LocalModelCatalog.all.compactMap(\.backend.whisperVariant))
        return entries
            .filter { !$0.hasPrefix(".") && !known.contains($0) }
            .sorted()
            .map { LocalModelCatalog.customWhisperSpec(variant: $0) }
    }

    /// Queries Hugging Face (`argmaxinc/whisperkit-coreml`) live via WhisperKit for all available variants.
    public static func fetchLiveWhisperSpecs() async throws -> [LocalModelSpec] {
        let variants = try await WhisperKit.fetchAvailableModels(downloadBase: whisperKitDownloadBase)
        let known = Set(LocalModelCatalog.all.compactMap(\.backend.whisperVariant))
        return variants
            .filter { !known.contains($0) }
            .sorted()
            .map { LocalModelCatalog.customWhisperSpec(variant: $0) }
    }

    public static func download(
        _ spec: LocalModelSpec,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let fm = FileManager.default
        onProgress(0.02)

        if hasPartialFiles(spec) {
            try? remove(spec)
        }

        switch spec.backend {
        case .appleSpeechAnalyzer:
            let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US")) ?? Locale(identifier: "en_US")
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
            onProgress(1.0)

        case .parakeetTDT(let version):
            let tracker = LocalDownloadProgressTracker(totalSteps: version.hasFusedEncoder ? 3 : 4)
            _ = try await AsrModels.download(version: version) { progress in
                onProgress(tracker.update(progress))
            }
            onProgress(1.0)

        case .cohere(let model):
            try fm.createDirectory(at: fluidAudioModelsRoot, withIntermediateDirectories: true)
            let tracker = LocalDownloadProgressTracker(totalSteps: 1, maxReportedPhaseWeight: 0.5)
            try await ModelHub.download(model.repo, to: fluidAudioModelsRoot) { progress in
                onProgress(tracker.update(progress))
            }
            onProgress(1.0)

        case .unifiedParakeetEnglish:
            try fm.createDirectory(at: fluidAudioModelsRoot, withIntermediateDirectories: true)
            let tracker = LocalDownloadProgressTracker(totalSteps: 1, maxReportedPhaseWeight: 0.5)
            try await ModelHub.download(.parakeetUnified, to: fluidAudioModelsRoot, variant: "offline") { progress in
                onProgress(tracker.update(progress))
            }
            onProgress(1.0)

        case .unifiedNemotronMultilingual:
            try fm.createDirectory(at: fluidAudioModelsRoot, withIntermediateDirectories: true)
            let tracker = LocalDownloadProgressTracker(totalSteps: 1, maxReportedPhaseWeight: 0.5)
            try await ModelHub.download(.nemotronUnified, to: fluidAudioModelsRoot, variant: "offline") { progress in
                onProgress(tracker.update(progress))
            }
            onProgress(1.0)

        case .parakeetEOU(let chunk):
            try fm.createDirectory(at: fluidAudioModelsRoot, withIntermediateDirectories: true)
            let repo: Repo
            switch chunk {
            case .ms160: repo = .parakeetEou160
            case .ms320: repo = .parakeetEou320
            case .ms1280: repo = .parakeetEou1280
            }
            let tracker = LocalDownloadProgressTracker(totalSteps: 1, maxReportedPhaseWeight: 0.5)
            try await ModelHub.download(repo, to: fluidAudioModelsRoot) { progress in
                onProgress(tracker.update(progress))
            }
            onProgress(1.0)

        case .senseVoice:
            let tracker = LocalDownloadProgressTracker(totalSteps: 1, maxReportedPhaseWeight: 0.5)
            _ = try await SenseVoiceModels.download(precision: .fp16) { progress in
                onProgress(tracker.update(progress))
            }
            onProgress(1.0)

        case .canary:
            let tracker = LocalDownloadProgressTracker(totalSteps: 1, maxReportedPhaseWeight: 0.5)
            _ = try await CanaryModels.download(precision: .int4) { progress in
                onProgress(tracker.update(progress))
            }
            onProgress(1.0)

        case .nemotronLite:
            try fm.createDirectory(at: fluidAudioModelsRoot, withIntermediateDirectories: true)
            let tracker = LocalDownloadProgressTracker(totalSteps: 1, maxReportedPhaseWeight: 0.5)
            try await ModelHub.download(.nemotron35TranscribeLite, to: fluidAudioModelsRoot) { progress in
                onProgress(tracker.update(progress))
            }
            onProgress(1.0)

        case .whisperKit(let variant):
            try fm.createDirectory(at: whisperKitDownloadBase, withIntermediateDirectories: true)
            let tracker = LocalDownloadProgressTracker()
            _ = try await WhisperKit.download(
                variant: variant,
                downloadBase: whisperKitDownloadBase
            ) { progress in
                onProgress(tracker.updateMonotonic(progress.fractionCompleted))
            }
            onProgress(1.0)
        }
    }

    public static func remove(_ spec: LocalModelSpec) throws {
        guard !spec.backend.isBuiltIn, let dir = localDirectory(for: spec) else { return }
        try removeDirectoryAndEmptyParents(dir, stopAt: [fluidAudioModelsRoot, whisperKitDownloadBase])
        clearCompiledEngineCaches(
            pruneWhisperLeftovers: spec.backend.whisperVariant != nil
        )
    }

    /// Removes compiled CoreML/E5RT graph caches so deleting a model also frees its multi-GB compiled cache.
    public static func clearCompiledEngineCaches(
        cacheRoots: [URL]? = nil,
        pruneWhisperLeftovers: Bool = false
    ) {
        let fm = FileManager.default
        let roots = cacheRoots ?? [
            appCachesDirectory,
            (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true))
                .appendingPathComponent("com.justspeak.app", isDirectory: true),
        ]
        var seen = Set<String>()
        for root in roots where seen.insert(root.standardizedFileURL.path).inserted {
            let e5Cache = root.appendingPathComponent("com.apple.e5rt.e5bundlecache", isDirectory: true)
            if fm.fileExists(atPath: e5Cache.path) {
                try? fm.removeItem(at: e5Cache)
            }
        }
        if pruneWhisperLeftovers {
            let anyWhisperDownloaded = LocalModelCatalog.all.contains { $0.backend.whisperVariant != nil && isDownloaded($0) }
                || onDiskWhisperSpecs().contains { isDownloaded($0) }
            if !anyWhisperDownloaded {
                try? fm.removeItem(at: whisperKitDownloadBase)
                let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
                    ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
                let hf = docs.appendingPathComponent("huggingface", isDirectory: true)
                if fm.fileExists(atPath: hf.path) {
                    try? fm.removeItem(at: hf)
                }
            }
        }
    }

    /// Total bytes used by Clear Cache targets (CoreML E5RT cache, URL cache, HuggingFace/FluidAudio leftovers, and partial downloads).
    public static func modelCacheSizeBytes(
        cacheDirectories: [URL]? = nil,
        partialSpecs: [LocalModelSpec]? = nil
    ) -> Int64 {
        let fm = FileManager.default
        let dirs = cacheDirectories ?? defaultCacheDirectoriesToClear
        var total: Int64 = 0
        var seen = Set<String>()
        for dir in dirs {
            let std = dir.standardizedFileURL.path
            guard seen.insert(std).inserted, fm.fileExists(atPath: std) else { continue }
            total += directorySizeBytes(dir)
        }
        let specs = partialSpecs ?? (LocalModelCatalog.all + onDiskWhisperSpecs()).filter { hasPartialFiles($0) }
        for spec in specs {
            if let dir = localDirectory(for: spec), fm.fileExists(atPath: dir.path) {
                let std = dir.standardizedFileURL.path
                if seen.insert(std).inserted {
                    total += directorySizeBytes(dir)
                }
            }
        }
        return total
    }

    /// Clears all leftover model & CoreML caches (E5RT compiled graphs, HTTP caches, HuggingFace cache,
    /// FluidAudio ~/.cache, WhisperKit leftovers when unused, and incomplete downloads). Never deletes
    /// complete downloaded active models in `fluidAudioModelsRoot` or `WhisperKit` variants still installed.
    @discardableResult
    public static func clearModelCache(
        cacheDirectories: [URL]? = nil,
        partialSpecs: [LocalModelSpec]? = nil,
        includeSharedCleanup: Bool = true
    ) throws -> Int64 {
        let fm = FileManager.default
        let dirs = cacheDirectories ?? defaultCacheDirectoriesToClear
        let partials = partialSpecs ?? (LocalModelCatalog.all + onDiskWhisperSpecs()).filter { hasPartialFiles($0) }

        if includeSharedCleanup {
            URLCache.shared.removeAllCachedResponses()
        }

        var freedBytes: Int64 = 0
        var firstError: Error?

        for spec in partials {
            guard !spec.backend.isBuiltIn, let dir = localDirectory(for: spec), fm.fileExists(atPath: dir.path) else {
                continue
            }
            freedBytes += directorySizeBytes(dir)
            do {
                try removeDirectoryAndEmptyParents(dir, stopAt: [fluidAudioModelsRoot, whisperKitDownloadBase])
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        if includeSharedCleanup {
            let anyWhisperDownloaded = LocalModelCatalog.all.contains { $0.backend.whisperVariant != nil && isDownloaded($0) }
                || onDiskWhisperSpecs().contains { isDownloaded($0) }
            if !anyWhisperDownloaded, fm.fileExists(atPath: whisperKitDownloadBase.path) {
                freedBytes += directorySizeBytes(whisperKitDownloadBase)
                try? fm.removeItem(at: whisperKitDownloadBase)
            }
        }

        var seen = Set<String>()
        for dir in dirs {
            let std = dir.standardizedFileURL.path
            guard seen.insert(std).inserted, fm.fileExists(atPath: std) else { continue }
            // Delete every item inside the directory (and the directory itself if non-system Caches dir).
            if dir.lastPathComponent == "huggingface" || dir.lastPathComponent == "fluidaudio" {
                freedBytes += directorySizeBytes(dir)
                do {
                    try fm.removeItem(at: dir)
                } catch {
                    if firstError == nil { firstError = error }
                }
            } else if let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for child in children {
                    freedBytes += directorySizeBytes(child)
                    do {
                        try fm.removeItem(at: child)
                    } catch {
                        if firstError == nil { firstError = error }
                    }
                }
            }
        }

        if let firstError {
            throw firstError
        }
        return freedBytes
    }

    private static func directorySizeBytes(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        if !isDir.boolValue {
            let values = try? url.resourceValues(forKeys: keys)
            return Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: nil
        ) else {
            return 0
        }
        var sum: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }
            sum += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return sum
    }

    /// Removes `dir` and prunes empty parent directories up to `stopAt`.
    public static func removeDirectoryAndEmptyParents(_ dir: URL, stopAt roots: [URL]) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.path) {
            try fm.removeItem(at: dir)
        }
        let stopPaths = Set(roots.map { $0.standardizedFileURL.path })
        var current = dir.deletingLastPathComponent().standardizedFileURL
        while !stopPaths.contains(current.path), current.path != "/" {
            guard let siblings = try? fm.contentsOfDirectory(atPath: current.path),
                  siblings.filter({ !$0.hasPrefix(".") }).isEmpty else {
                break
            }
            try? fm.removeItem(at: current)
            current = current.deletingLastPathComponent().standardizedFileURL
        }
    }
}

/// Normalizes multi-component and download-weighted FluidAudio / WhisperKit callbacks into a single
/// strictly monotonic `[0.02, 1.0]` progress stream so the UI never resets to `0%` or ends early at `50%`.
public final class LocalDownloadProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let totalSteps: Int
    private let maxReportedPhaseWeight: Double
    private var stepIndex = 0
    private var stepHighWater = 0.0
    private var overallHighWater = 0.02
    private var sawProgressInCurrentStep = false

    public init(totalSteps: Int = 1, maxReportedPhaseWeight: Double = 1.0) {
        self.totalSteps = max(1, totalSteps)
        self.maxReportedPhaseWeight = max(0.05, min(1.0, maxReportedPhaseWeight))
    }

    public func update(_ progress: DownloadProgress) -> Double {
        let isListing: Bool
        if case .listing = progress.phase {
            isListing = true
        } else {
            isListing = false
        }
        return update(fractionCompleted: progress.fractionCompleted, isListing: isListing)
    }

    public func update(fractionCompleted: Double, isListing: Bool = false) -> Double {
        lock.withLock {
            let normalizedStepFraction = min(1.0, max(0.0, fractionCompleted / maxReportedPhaseWeight))
            if totalSteps > 1 {
                let regressed = sawProgressInCurrentStep && (isListing || normalizedStepFraction + 0.15 < stepHighWater)
                if regressed && stepIndex + 1 < totalSteps {
                    stepIndex += 1
                    stepHighWater = 0.0
                    sawProgressInCurrentStep = false
                }
            }
            if normalizedStepFraction > 0.01 {
                sawProgressInCurrentStep = true
            }
            stepHighWater = max(stepHighWater, normalizedStepFraction)
            let combined = (Double(stepIndex) + stepHighWater) / Double(totalSteps)
            overallHighWater = max(overallHighWater, min(0.99, combined))
            return overallHighWater
        }
    }

    public func updateMonotonic(_ fractionCompleted: Double) -> Double {
        lock.withLock {
            let clamped = min(0.99, max(0.02, fractionCompleted))
            overallHighWater = max(overallHighWater, clamped)
            return overallHighWater
        }
    }
}
