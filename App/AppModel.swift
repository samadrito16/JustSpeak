import AppKit
import AVFoundation
import ApplicationServices
import Carbon
import CoreGraphics
import EventKit
import Foundation
import JustSpeakCore

enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general
    case modes
    case cloud
    case commands
    case history
    case permissions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .modes: return "Modes"
        case .cloud: return "AI Models"
        case .commands: return "Commands"
        case .history: return "History"
        case .permissions: return "Permissions"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .modes: return "sparkles"
        case .cloud: return "cloud"
        case .commands: return "command"
        case .history: return "clock"
        case .permissions: return "lock.shield"
        }
    }
}

enum AIModelsSectionTab: String, CaseIterable, Identifiable, Hashable {
    case dictation
    case processing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictation: return "Dictation"
        case .processing: return "AI Processing"
        }
    }
}

enum UnifiedTextCleanupChoice: Hashable, Identifiable {
    case off
    case auto
    case onDevice
    case cloud(provider: APIProviderKind, model: String)

    var id: String {
        switch self {
        case .off: return "off"
        case .auto: return "auto"
        case .onDevice: return "onDevice"
        case .cloud(let provider, let model): return "cloud:\(provider.rawValue):\(model)"
        }
    }

    var summaryDescription: String {
        switch self {
        case .off:
            return "Removes filler words, applies word replacements, and tidies spacing without any AI call."
        case .auto:
            return "Uses Apple On-Device AI when available, or your connected cloud AI model if allowed."
        case .onDevice:
            return "Runs strictly on-device with Apple Foundation Models."
        case .cloud(let provider, let model):
            return "Cleans transcripts using \(provider.displayName) (\(model)). Requires Local-only mode off."
        }
    }
}

enum DictationSourceTab: String, CaseIterable, Identifiable, Hashable {
    case api
    case local

    var id: String { rawValue }

    var title: String {
        switch self {
        case .api: return "Your API Keys"
        case .local: return "Local Models"
        }
    }
}

struct PermissionSnapshot: Equatable, Sendable {
    var microphoneStatus: AVAuthorizationStatus
    var accessibilityTrusted: Bool
    var inputMonitoring: Bool
    var postEvents: Bool
    var remindersStatus: EKAuthorizationStatus
    var calendarsStatus: EKAuthorizationStatus
    var pasteAlwaysAllowed: Bool

    static func current() -> PermissionSnapshot {
        PermissionSnapshot(
            microphoneStatus: AVCaptureDevice.authorizationStatus(for: .audio),
            accessibilityTrusted: AXIsProcessTrusted(),
            inputMonitoring: CGPreflightListenEventAccess(),
            postEvents: CGPreflightPostEventAccess(),
            remindersStatus: EKEventStore.authorizationStatus(for: .reminder),
            calendarsStatus: EKEventStore.authorizationStatus(for: .event),
            pasteAlwaysAllowed: NSPasteboard.general.accessBehavior == .alwaysAllow
        )
    }

    var microphoneAuthorized: Bool { microphoneStatus == .authorized }

    var isReadyForDictation: Bool {
        microphoneAuthorized && accessibilityTrusted && postEvents
    }
}

enum RoutingPreview {
    case available(RoutingDecision)
    case blocked(String)

    var text: String {
        switch self {
        case .available(let decision):
            return decision.reason
        case .blocked(let reason):
            return reason
        }
    }

    var isBlocked: Bool {
        if case .blocked = self { return true }
        return false
    }

    var isCloud: Bool {
        if case .available(let decision) = self { return decision.isCloud }
        return false
    }
}

@MainActor
final class AppModel: NSObject, ObservableObject {
    static let shared = AppModel()

    @Published var settings: AppSettings {
        didSet {
            guard oldValue != settings else { return }
            settingsStore.save(settings)
            coordinator.updateSettings(settings)
            if oldValue.dictationHotkey != settings.dictationHotkey
                || oldValue.commandHotkey != settings.commandHotkey
                || oldValue.modes != settings.modes {
                syncHotkeyMonitor()
            }
        }
    }
    @Published var state: CoordinatorState = .idle
    @Published var history: [HistoryRecord] = []
    @Published var dictionary: [DictionaryEntry] = []
    @Published var permissions: PermissionSnapshot
    @Published var secretsPresent: [SecretKey: Bool] = [:]
    @Published var activeEngine: String?
    @Published var settingsTab: SettingsTab = .general
    @Published var playingRecordID: String?
    // View state lives here (rather than in @State properties) so the app builds with the
    // Command Line Tools toolchain alone, which does not ship SwiftUI's macro plugin.
    @Published var copiedHistoryID: String?
    @Published var historySearchText = ""
    @Published var showClearHistoryConfirm = false
    @Published var newDictionarySource = ""
    @Published var newDictionaryReplacement = ""
    @Published var appOutputCandidates: [ModeAppTrigger] = []
    @Published var apiKeyDraft = ""
    @Published var customBaseURLDraft = ""
    @Published var showCustomBaseURL = false
    @Published var isDetectingKey = false
    @Published var keyDetectionError: String?
    @Published var refreshingKeyID: String?

    @Published var cleanupDraftProvider: APIProviderKind?
    @Published var cleanupKeyDraft = ""
    @Published var cleanupCustomURLDraft = ""
    @Published var cleanupKeyError: String?
    @Published var isDetectingCleanupKey = false

    @Published var dictationDraftProvider: APIProviderKind?
    @Published var dictationKeyDraft = ""
    @Published var dictationKeyError: String?
    @Published var isDetectingDictationKey = false

    @Published var aiModelsSection: AIModelsSectionTab = .dictation
    @Published var dictationSourceTab: DictationSourceTab = .local
    @Published var focusedLocalModelID: String?
    @Published var downloadedLocalModelIDs: Set<String> = []
    @Published var partialLocalModelIDs: Set<String> = []
    @Published var localModelProgress: [String: Double] = [:]
    @Published var localModelErrors: [String: String] = [:]
    @Published var liveWhisperSpecs: [LocalModelSpec] = []
    @Published var isRefreshingLocalCatalog = false
    @Published var customWhisperVariantDraft = ""
    @Published var modelCacheBytes: Int64 = 0
    @Published var isClearingModelCache = false
    @Published var modelCacheStatusMessage: String?
    @Published var manualKeyModelDrafts: [String: String] = [:]

    @Published var editingModeDraft: DictationMode?
    @Published var editingModeIsNew = false
    @Published var modeEditorError: String?

    var onMenuBarSymbolChange: ((String) -> Void)?

    private var copiedFlashTask: Task<Void, Never>?

    let settingsStore: SettingsStore
    let secrets: KeychainStore
    let database: AppDatabase
    let coordinator: DictationCoordinator
    let hotkeyMonitor: HotkeyMonitor
    let indicator: IndicatorPanelController
    let fallbackPanel: FallbackPanelController

    private var started = false
    private var permissionTimer: Timer?
    private var transientTask: Task<Void, Never>?
    private var audioPlayer: AVAudioPlayer?
    private var lastPermissions: PermissionSnapshot

    private override init() {
        let store = SettingsStore()
        let loaded = store.load()
        let keychain = KeychainStore()
        let db: AppDatabase
        do {
            db = try AppDatabase(url: AppPaths.databaseURL)
        } catch {
            Log.store.error("Could not open database at \(AppPaths.databaseURL.path, privacy: .public): \(error.localizedDescription, privacy: .public); using an in-memory database")
            db = try! AppDatabase(inMemory: true)
        }
        let snapshot = PermissionSnapshot.current()

        self.settingsStore = store
        self.settings = loaded
        self.secrets = keychain
        self.database = db
        self.permissions = snapshot
        self.lastPermissions = snapshot
        self.indicator = IndicatorPanelController()
        self.fallbackPanel = FallbackPanelController()
        self.hotkeyMonitor = HotkeyMonitor()
        self.coordinator = DictationCoordinator(database: db, secrets: keychain, settings: loaded)
        super.init()

        coordinator.onStateChange = { [weak self] state in
            self?.handleCoordinatorState(state)
        }
        coordinator.onHistoryChanged = { [weak self] in
            self?.refreshHistory()
        }
        coordinator.onFallback = { [weak self] title, text in
            self?.fallbackPanel.show(title: title, text: text)
        }
        coordinator.onEngineResolved = { [weak self] decision in
            guard let self else { return }
            self.activeEngine = decision.engine.displayName
            self.indicator.updateEngine(decision.engine.displayName)
        }
        coordinator.onPartialTranscript = { [weak self] text in
            self?.indicator.updatePartial(text)
        }
        hotkeyMonitor.shouldCancelEscape = { [weak coordinator] in coordinator?.state.isActive == true }
        hotkeyMonitor.onEscape = { [weak coordinator] in coordinator?.handleEscape() }

        hotkeyMonitor.onDown = { [weak self] mode in
            self?.coordinator.handleKeyDown(mode: mode)
        }
        hotkeyMonitor.onUp = { [weak self] mode in
            self?.coordinator.handleKeyUp(mode: mode)
        }
        hotkeyMonitor.onCancel = { [weak self] mode in
            self?.coordinator.handleCancel(mode: mode)
        }
        hotkeyMonitor.onModeDown = { [weak self] modeID in
            self?.coordinator.handleKeyDown(mode: .dictation, modeID: modeID)
        }
        hotkeyMonitor.onModeUp = { [weak self] modeID in
            self?.coordinator.handleKeyUp(modeID: modeID)
        }
        hotkeyMonitor.onModeCancel = { [weak self] modeID in
            self?.coordinator.handleCancel(modeID: modeID)
        }
        syncHotkeyMonitor()

        refreshSecrets()
        refreshDictionary()
        refreshHistory()
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        try? AppPaths.ensureDirectories()
        hotkeyMonitor.start()

        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshPermissions() }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer

        refreshPermissions()
        coordinator.warmUp()
    }

    func shutdown() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        transientTask?.cancel()
        stopPlayback()
        hotkeyMonitor.stop()
        coordinator.shutdown()
        indicator.close()
        fallbackPanel.close()
    }

    func quit() {
        NSApp.terminate(nil)
    }

    // MARK: State

    var isTransientVisible: Bool {
        state.isTransient
    }

    var menuBarSymbol: String {
        switch state {
        case .idle: return "waveform"
        case .starting: return "waveform"
        case .listening(let mode): return mode == .dictation ? "waveform.badge.mic" : "waveform.badge.plus"
        case .processing: return "waveform.badge.ellipsis"
        case .success: return "checkmark.circle"
        case .fallback: return "doc.on.clipboard"
        case .noSpeech: return "questionmark.circle"
        case .error: return "exclamationmark.triangle"
        }
    }

    var statusLine: String {
        switch state {
        case .idle:
            if let cmd = settings.commandHotkey {
                return "Hold \(settings.dictationHotkey.displayName) to dictate. Hold \(cmd.displayName) for commands."
            }
            return "Hold \(settings.dictationHotkey.displayName) to dictate."
        case .starting(let mode):
            return mode == .dictation ? "Starting microphone…" : "Starting command…"
        case .listening(let mode):
            return mode == .dictation
                ? "Listening… release \(settings.dictationHotkey.displayName) to insert."
                : "Listening for a command… release \(settings.commandHotkey?.displayName ?? "key") to run."
        case .processing(let mode):
            return mode == .dictation ? "Finishing your dictation…" : "Running your command…"
        case .success(let message):
            return message
        case .fallback(let message):
            return message
        case .noSpeech:
            return "No speech detected. Nothing was inserted."
        case .error(let message):
            return message
        }
    }

    func setHotkeyMonitorPaused(_ paused: Bool) {
        hotkeyMonitor.isPaused = paused
    }

    private func handleCoordinatorState(_ newState: CoordinatorState) {
        state = newState
        onMenuBarSymbolChange?(menuBarSymbol)
        indicator.update(
            state: newState,
            engine: activeEngine,
            usesAICleanup: coordinator.currentModeUsesAICleanup
        )
        transientTask?.cancel()
        transientTask = nil
        guard newState.isTransient else { return }

        let duration: UInt64
        switch newState {
        case .success: duration = 1_400_000_000
        case .noSpeech: duration = 1_500_000_000
        case .fallback: duration = 2_400_000_000
        case .error: duration = 3_000_000_000
        default: duration = 1_500_000_000
        }
        transientTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled, let self else { return }
            guard self.state == newState else { return }
            self.coordinator.clearTransientState()
        }
    }

    // MARK: Routing preview & manual model selection

    var routingPreview: RoutingPreview {
        let present = secretsPresent
        do {
            let decision = try EngineRouting.resolve(settings, hasKey: { engine in
                switch engine {
                case .soniox: return present[.soniox] ?? false
                case .sarvam: return present[.sarvam] ?? false
                case .openaiWhisper: return present[.openai] ?? false
                case .groqWhisper: return present[.groq] ?? false
                default: return true
                }
            })
            return .available(decision)
        } catch {
            return .blocked((error as? SpeechError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func hasSpeechKey(_ engine: SpeechEngineID) -> Bool {
        switch engine {
        case .soniox: return secretsPresent[.soniox] ?? false
        case .sarvam: return secretsPresent[.sarvam] ?? false
        case .openaiWhisper: return secretsPresent[.openai] ?? false
        case .groqWhisper: return secretsPresent[.groq] ?? false
        default: return true
        }
    }

    var connectedCloudDictationProviders: [DetectedKeyInfo] {
        settings.detectedKeys
            .filter { $0.provider.supportsSpeechRecognition && (secretsPresent[$0.secretKey] ?? false) }
            .sorted { $0.provider.displayName < $1.provider.displayName }
    }

    var connectedCloudTextProviders: [DetectedKeyInfo] {
        settings.detectedKeys
            .filter { $0.provider.supportsTextProcessing && (secretsPresent[$0.secretKey] ?? false) }
            .sorted { $0.provider.displayName < $1.provider.displayName }
    }

    func syncHotkeyMonitor() {
        let triggers: [(id: UUID, trigger: HotkeyTrigger)] = settings.modes.compactMap { mode in
            guard let shortcut = mode.shortcut else { return nil }
            return (mode.id, shortcut)
        }
        hotkeyMonitor.updateTriggers(
            dictation: settings.dictationHotkey,
            command: settings.commandHotkey,
            modeTriggers: triggers
        )
        let primaryLabel = settings.modes.first(where: { $0.isDefault || $0.id == DictationMode.defaultModeID })?.shortcut?.displayName
            ?? settings.dictationHotkey.displayName
        let cmdLabel = settings.commandHotkey?.displayName ?? "Off"
        indicator.updateHotkeys(dictation: primaryLabel, command: cmdLabel)
    }

    // MARK: Secrets & auto-detection

    func refreshSecrets() {
        var present: [SecretKey: Bool] = [:]
        for key in SecretKey.allCases {
            let value = secrets.secret(for: key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            present[key] = !value.isEmpty
        }
        secretsPresent = present
        syncDetectedKeysWithKeychain(present)
    }

    private func provider(for secretKey: SecretKey) -> APIProviderKind {
        switch secretKey {
        case .soniox: return .soniox
        case .sarvam: return .sarvam
        case .openai: return .openai
        case .gemini: return .gemini
        case .groq: return .groq
        case .openrouter: return .openrouter
        case .together: return .together
        case .mistral: return .mistral
        case .custom: return .custom
        case .cloudCleanup:
            let rawKey = secrets.secret(for: .cloudCleanup) ?? ""
            return APIKeyDetector.guessProvider(from: rawKey) ?? .custom
        }
    }

    private func syncDetectedKeysWithKeychain(_ present: [SecretKey: Bool]) {
        var updated = settings.detectedKeys.filter { present[$0.secretKey] == true }
        for key in SecretKey.allCases where present[key] == true {
            guard !updated.contains(where: { $0.secretKey == key }) else { continue }
            let kind = provider(for: key)
            let baseURL = kind == .custom ? settings.cloudCleanupBaseURL : kind.baseURL
            let selectedText: String
            switch key {
            case .soniox: selectedText = settings.sonioxModel
            case .sarvam: selectedText = settings.sarvamModel
            default: selectedText = settings.cloudCleanupModel
            }
            updated.append(DetectedKeyInfo(
                secretKey: key,
                provider: kind,
                baseURL: baseURL,
                selectedModel: selectedText,
                availableModels: [],
                selectedSpeechModel: "",
                availableSpeechModels: [],
                verified: false,
                statusNote: "Saved in Keychain — tap Refresh or enter a model ID"
            ))
        }
        if updated != settings.detectedKeys {
            settings.detectedKeys = updated
        }
        if updated.isEmpty && present[.cloudCleanup] != true {
            if !settings.cloudCleanupModel.isEmpty {
                settings.cloudCleanupModel = ""
            }
            if !settings.cloudCleanupBaseURL.isEmpty {
                settings.cloudCleanupBaseURL = ""
            }
        }
    }

    func beginAddingProvider(_ provider: APIProviderKind, category: ProviderCategory) {
        switch category {
        case .cleanup:
            cleanupDraftProvider = provider
            cleanupKeyDraft = ""
            cleanupCustomURLDraft = ""
            cleanupKeyError = nil
        case .speech:
            dictationDraftProvider = provider
            dictationKeyDraft = ""
            dictationKeyError = nil
        }
    }

    func cancelAddingProvider(category: ProviderCategory) {
        switch category {
        case .cleanup:
            cleanupDraftProvider = nil
            cleanupKeyDraft = ""
            cleanupCustomURLDraft = ""
            cleanupKeyError = nil
        case .speech:
            dictationDraftProvider = nil
            dictationKeyDraft = ""
            dictationKeyError = nil
        }
    }

    func connectProvider(_ provider: APIProviderKind, category: ProviderCategory) {
        let rawKey = category == .cleanup ? cleanupKeyDraft : dictationKeyDraft
        let trimmed = APIKeyDetector.sanitizeKey(rawKey)
        guard !trimmed.isEmpty else {
            if category == .cleanup { cleanupKeyError = "Paste an API key first." }
            else { dictationKeyError = "Paste an API key first." }
            return
        }
        let customURL = (category == .cleanup && provider == .custom)
            ? cleanupCustomURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        if category == .cleanup {
            isDetectingCleanupKey = true
            cleanupKeyError = nil
        } else {
            isDetectingDictationKey = true
            dictationKeyError = nil
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if category == .cleanup { self.isDetectingCleanupKey = false }
                else { self.isDetectingDictationKey = false }
            }
            do {
                let info = try await APIKeyDetector().detect(rawKey: trimmed, provider: provider, customBaseURL: customURL)
                guard self.saveSecret(trimmed, for: info.secretKey) else {
                    if category == .cleanup { self.cleanupKeyError = "Couldn't save the key to Keychain." }
                    else { self.dictationKeyError = "Couldn't save the key to Keychain." }
                    return
                }
                self.upsertDetectedKey(info)
                let selectedName = category == .speech
                    ? (info.selectedSpeechModel.isEmpty ? info.selectedModel : info.selectedSpeechModel)
                    : info.selectedModel
                let shouldAutoSelectSpeech = category == .speech && !self.settings.localOnly && self.settings.globalDictationModel == .auto
                let shouldAutoSelectCleanup = category == .cleanup && self.settings.globalTextModel == .default && self.settings.cleanupBackend != .rulesOnly
                if shouldAutoSelectSpeech || shouldAutoSelectCleanup {
                    self.applySelectedModel(selectedName, for: info, category: category)
                }
                self.cancelAddingProvider(category: category)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if category == .cleanup { self.cleanupKeyError = message }
                else { self.dictationKeyError = message }
            }
        }
    }

    func addAndDetectAPIKey() {
        let trimmed = APIKeyDetector.sanitizeKey(apiKeyDraft)
        guard !trimmed.isEmpty else {
            keyDetectionError = "Paste an API key first."
            return
        }
        let customURL = showCustomBaseURL ? customBaseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        isDetectingKey = true
        keyDetectionError = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isDetectingKey = false }
            do {
                let info = try await APIKeyDetector().detect(rawKey: trimmed, customBaseURL: customURL)
                guard self.saveSecret(trimmed, for: info.secretKey) else {
                    self.keyDetectionError = "Couldn't save the key to Keychain."
                    return
                }
                self.upsertDetectedKey(info)
                self.applySelectedModel(info.selectedModel, for: info)
                self.apiKeyDraft = ""
                self.customBaseURLDraft = ""
                self.showCustomBaseURL = false
            } catch {
                self.keyDetectionError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    func refreshModels(for info: DetectedKeyInfo) {
        guard let rawKey = secrets.secret(for: info.secretKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawKey.isEmpty else {
            keyDetectionError = "Key not found in Keychain."
            return
        }
        refreshingKeyID = info.id
        keyDetectionError = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.refreshingKeyID = nil }
            do {
                let updated = try await APIKeyDetector().refreshModels(for: info, rawKey: rawKey)
                self.upsertDetectedKey(updated)
            } catch {
                self.keyDetectionError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    func selectModel(_ modelName: String, for info: DetectedKeyInfo, category: ProviderCategory) {
        var updated = info
        if category == .speech && info.provider != .soniox && info.provider != .sarvam {
            updated.selectedSpeechModel = modelName
        } else {
            updated.selectedModel = modelName
            if category == .speech {
                updated.selectedSpeechModel = modelName
            }
        }
        upsertDetectedKey(updated)
        applySelectedModel(modelName, for: updated, category: category)
    }

    func selectGlobalDictationChoice(_ choice: DictationModelChoice) {
        settings.globalDictationModel = choice
        switch choice {
        case .auto:
            settings.engineSelection = .auto
        case .local(let modelID):
            settings.selectedLocalModelID = modelID
            settings.engineSelection = LocalModelCatalog.spec(id: modelID)?.backend.speechEngineID ?? .parakeet
        case .cloud(let provider, let model):
            switch provider {
            case .soniox:
                settings.engineSelection = .soniox
                settings.sonioxModel = model
            case .sarvam:
                settings.engineSelection = .sarvam
                settings.sarvamModel = model
            case .openai:
                settings.engineSelection = .openaiWhisper
                settings.openaiSpeechModel = model
            case .groq:
                settings.engineSelection = .groqWhisper
                settings.groqSpeechModel = model
            default:
                break
            }
        }
    }

    var unifiedTextCleanupChoice: UnifiedTextCleanupChoice {
        switch settings.globalTextModel {
        case .off:
            return .off
        case .onDevice:
            return .onDevice
        case .cloud(let provider, let model):
            return .cloud(provider: provider, model: model)
        case .default:
            switch settings.cleanupBackend {
            case .rulesOnly: return .off
            case .onDevice: return .auto
            case .cloud:
                if let first = connectedCloudTextProviders.first {
                    return .cloud(provider: first.provider, model: first.selectedModel)
                }
                return .auto
            }
        }
    }

    func selectUnifiedTextCleanupChoice(_ choice: UnifiedTextCleanupChoice) {
        switch choice {
        case .off:
            settings.cleanupBackend = .rulesOnly
            settings.globalTextModel = .off
        case .auto:
            settings.cleanupBackend = .onDevice
            settings.globalTextModel = .default
        case .onDevice:
            settings.cleanupBackend = .onDevice
            settings.globalTextModel = .onDevice
        case .cloud(let provider, let model):
            settings.cleanupBackend = .cloud
            settings.globalTextModel = .cloud(provider: provider, model: model)
            settings.cloudCleanupBaseURL = provider.baseURL
            settings.cloudCleanupModel = model
        }
    }

    func selectGlobalTextChoice(_ choice: TextModelChoice) {
        settings.globalTextModel = choice
        switch choice {
        case .default:
            break
        case .off:
            settings.cleanupBackend = .rulesOnly
        case .onDevice:
            settings.cleanupBackend = .onDevice
        case .cloud(let provider, let model):
            settings.cleanupBackend = .cloud
            settings.cloudCleanupBaseURL = provider.baseURL
            settings.cloudCleanupModel = model
        }
    }

    func removeDetectedKey(_ info: DetectedKeyInfo) {
        removeSecret(for: info.secretKey)
        settings.detectedKeys.removeAll { $0.secretKey == info.secretKey }
    }

    // MARK: Custom Modes

    func beginNewMode() {
        modeEditorError = nil
        editingModeIsNew = true
        editingModeDraft = DictationMode(
            name: "",
            isDefault: false,
            instructions: ""
        )
    }

    func beginEditingMode(_ mode: DictationMode) {
        modeEditorError = nil
        editingModeIsNew = false
        editingModeDraft = mode
    }

    func cancelEditingMode() {
        modeEditorError = nil
        editingModeDraft = nil
        editingModeIsNew = false
    }

    func saveModeDraft() {
        guard var draft = editingModeDraft else { return }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            modeEditorError = "Enter a name for this mode."
            return
        }
        if let shortcut = draft.shortcut,
           let conflict = hotkeyConflictDescription(for: shortcut, excludingModeID: draft.id, isCommand: false) {
            modeEditorError = conflict
            return
        }
        draft.name = trimmedName
        if let fallback = draft.fallbackDictationModel,
           !isFallbackChoiceEligible(fallback, primaryChoice: draft.dictationModel) {
            draft.fallbackDictationModel = nil
        }
        if editingModeIsNew {
            settings.modes.append(draft)
        } else if let idx = settings.modes.firstIndex(where: { $0.id == draft.id }) {
            settings.modes[idx] = draft
        } else {
            settings.modes.append(draft)
        }
        if draft.isDefault {
            if let shortcut = draft.shortcut {
                settings.dictationHotkey = shortcut
            }
        }
        editingModeDraft = nil
        editingModeIsNew = false
        modeEditorError = nil
    }

    func duplicateMode(_ mode: DictationMode) {
        var copy = mode
        copy.id = UUID()
        copy.isDefault = false
        copy.name = "\(mode.name) Copy"
        copy.shortcut = nil // Avoid shortcut conflict on duplicate
        settings.modes.append(copy)
    }

    func deleteMode(_ mode: DictationMode) {
        guard !mode.isDefault else { return }
        settings.modes.removeAll { $0.id == mode.id }
        if settings.activeModeID == mode.id {
            settings.activeModeID = settings.modes.first?.id ?? DictationMode.defaultModeID
        }
    }

    func setActiveMode(_ mode: DictationMode) {
        settings.activeModeID = mode.id
    }

    func hotkeyConflictDescription(
        for trigger: HotkeyTrigger,
        excludingModeID: UUID?,
        isCommand: Bool
    ) -> String? {
        if !isCommand, let cmd = settings.commandHotkey, cmd == trigger {
            return "\(trigger.displayName) is already assigned to Commands. Reassign or clear Commands first."
        }
        for mode in settings.modes where mode.id != excludingModeID {
            if mode.shortcut == trigger {
                return "\(trigger.displayName) is already assigned to \"\(mode.name)\"."
            }
        }
        return nil
    }

    func installedApplicationsForTriggers() -> [ModeAppTrigger] {
        var byBundle: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier,
                  let name = app.localizedName,
                  !bundleID.isEmpty,
                  !name.isEmpty else { continue }
            byBundle[bundleID] = name
        }
        let appDirs = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ]
        for dir in appDirs {
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in urls where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url),
                      let bundleID = bundle.bundleIdentifier,
                      !bundleID.isEmpty else { continue }
                let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                byBundle[bundleID] = displayName
            }
        }
        return byBundle.map { ModeAppTrigger(bundleID: $0.key, appName: $0.value) }
            .sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }

    // MARK: Local dictation models

    var allLocalCatalogSpecs: [LocalModelSpec] {
        var seenIDs = Set<String>()
        var seenVariants = Set<String>()
        var combined: [LocalModelSpec] = []
        for spec in (LocalModelCatalog.all + LocalModelManager.onDiskWhisperSpecs() + liveWhisperSpecs) {
            if let variant = spec.backend.whisperVariant {
                guard seenVariants.insert(variant).inserted else { continue }
            }
            guard seenIDs.insert(spec.id).inserted else { continue }
            combined.append(spec)
        }
        return combined
    }

    var downloadedDiskModelSpecs: [LocalModelSpec] {
        allLocalCatalogSpecs.filter { !$0.backend.isBuiltIn && downloadedLocalModelIDs.contains($0.id) }
    }

    func isFallbackChoiceEligible(_ fallback: DictationModelChoice, primaryChoice: DictationModelChoice) -> Bool {
        let primaryDecision = (try? coordinator.router.resolve(settings, override: primaryChoice))
            ?? RoutingDecision(
                engine: settings.engineSelection.isLocal ? settings.engineSelection : .parakeet,
                isCloud: false,
                reason: ""
            )
        let downloadedSet = Set(downloadedDiskModelSpecs.map(\.id))
        return EngineRouting.isFallbackEligible(
            fallback,
            primaryDecision: primaryDecision,
            settings: settings,
            downloadedLocalIDs: downloadedSet,
            hasKey: { coordinator.router.hasKey(for: $0) }
        )
    }

    func eligibleFallbackLocalSpecs(for primaryChoice: DictationModelChoice) -> [LocalModelSpec] {
        downloadedDiskModelSpecs.filter {
            isFallbackChoiceEligible(.local(modelID: $0.id), primaryChoice: primaryChoice)
        }
    }

    func eligibleFallbackCloudModels(for primaryChoice: DictationModelChoice) -> [(provider: APIProviderKind, model: String)] {
        var result: [(provider: APIProviderKind, model: String)] = []
        for info in connectedCloudDictationProviders {
            let models = info.availableSpeechModels.isEmpty
                ? (info.selectedSpeechModel.isEmpty ? (info.selectedModel.isEmpty ? [] : [info.selectedModel]) : [info.selectedSpeechModel])
                : info.availableSpeechModels
            for modelID in models {
                if isFallbackChoiceEligible(.cloud(provider: info.provider, model: modelID), primaryChoice: primaryChoice) {
                    result.append((provider: info.provider, model: modelID))
                }
            }
        }
        return result
    }

    func refreshLocalModels() {
        let specs = allLocalCatalogSpecs
        downloadedLocalModelIDs = LocalModelManager.downloadedIDs(among: specs)
        partialLocalModelIDs = LocalModelManager.partialIDs(among: specs)
        refreshModelCacheSize()
    }

    func refreshModelCacheSize() {
        Task.detached(priority: .utility) { [weak self] in
            let bytes = LocalModelManager.modelCacheSizeBytes()
            Task { @MainActor [weak self] in
                self?.modelCacheBytes = bytes
            }
        }
    }

    func clearLocalModelCache() {
        guard !isClearingModelCache else { return }
        isClearingModelCache = true
        modelCacheStatusMessage = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let freed = try LocalModelManager.clearModelCache()
                let formatted = ByteCountFormatter.string(fromByteCount: max(0, freed), countStyle: .file)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isClearingModelCache = false
                    self.refreshLocalModels()
                    self.modelCacheStatusMessage = freed > 0
                        ? "Cleared \(formatted) of cached model & CoreML data."
                        : "Cache is already clean."
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isClearingModelCache = false
                    self.refreshLocalModels()
                    self.modelCacheStatusMessage = "Partial cleanup error: \(message)"
                }
            }
        }
    }

    func refreshLiveLocalCatalog() {
        guard !isRefreshingLocalCatalog else { return }
        isRefreshingLocalCatalog = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRefreshingLocalCatalog = false }
            if let fetched = try? await LocalModelManager.fetchLiveWhisperSpecs() {
                self.liveWhisperSpecs = fetched
                self.refreshLocalModels()
            }
        }
    }

    func addAndDownloadCustomWhisperVariant() {
        let trimmed = customWhisperVariantDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let spec = LocalModelCatalog.customWhisperSpec(variant: trimmed)
        if !liveWhisperSpecs.contains(where: { $0.id == spec.id }) {
            liveWhisperSpecs.insert(spec, at: 0)
        }
        customWhisperVariantDraft = ""
        refreshLocalModels()
        downloadLocalModel(spec)
    }

    var activeLocalModelIDForDisplay: String? {
        guard let decision = try? coordinator.router.resolve(settings),
              !decision.isCloud,
              let id = EngineRouting.resolvedLocalModelID(for: decision, settings: settings),
              downloadedLocalModelIDs.contains(id) || LocalModelCatalog.spec(id: id)?.backend.isBuiltIn == true else {
            return nil
        }
        return id
    }

    func selectLocalModel(_ spec: LocalModelSpec) {
        guard localModelProgress[spec.id] == nil else { return }
        if downloadedLocalModelIDs.contains(spec.id) || spec.backend.isBuiltIn {
            settings.selectedLocalModelID = spec.id
            settings.engineSelection = spec.backend.speechEngineID
            settings.globalDictationModel = .local(modelID: spec.id)
            focusedLocalModelID = nil
        } else {
            focusedLocalModelID = spec.id
        }
    }

    func downloadLocalModel(_ spec: LocalModelSpec) {
        guard localModelProgress[spec.id] == nil else { return }
        localModelErrors.removeValue(forKey: spec.id)
        if focusedLocalModelID == spec.id {
            focusedLocalModelID = nil
        }
        localModelProgress[spec.id] = 0.02

        Task.detached(priority: .userInitiated) { [weak self] in
            let modelID = spec.id
            do {
                try await LocalModelManager.download(spec) { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.localModelProgress[modelID] != nil else { return }
                        let current = self.localModelProgress[modelID] ?? 0.02
                        let next = max(current, min(0.99, fraction))
                        if next > current {
                            self.localModelProgress[modelID] = next
                        }
                    }
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.localModelProgress.removeValue(forKey: modelID)
                    self.refreshLocalModels()
                    if !self.downloadedLocalModelIDs.contains(modelID) && !spec.backend.isBuiltIn {
                        self.localModelErrors[modelID] = "Download did not finish cleanly. Delete and re-download."
                    }
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.localModelProgress.removeValue(forKey: modelID)
                    self?.localModelErrors[modelID] = message
                }
            }
        }
    }

    func removeLocalModel(_ spec: LocalModelSpec) {
        do {
            try LocalModelManager.remove(spec)
            let router = coordinator.router
            Task { await router.evictLocalModel(id: spec.id) }
            refreshLocalModels()
            localModelErrors.removeValue(forKey: spec.id)
            if settings.globalDictationModel == .local(modelID: spec.id) {
                settings.globalDictationModel = .auto
            }
            if settings.selectedLocalModelID == spec.id {
                settings.selectedLocalModelID = LocalModelCatalog.defaultModelID
                settings.engineSelection = .auto
            }
            for idx in settings.modes.indices {
                if let fallback = settings.modes[idx].fallbackDictationModel,
                   !isFallbackChoiceEligible(fallback, primaryChoice: settings.modes[idx].dictationModel) {
                    settings.modes[idx].fallbackDictationModel = nil
                }
            }
            if let draft = editingModeDraft,
               let fallback = draft.fallbackDictationModel,
               !isFallbackChoiceEligible(fallback, primaryChoice: draft.dictationModel) {
                editingModeDraft?.fallbackDictationModel = nil
            }
        } catch {
            localModelErrors[spec.id] = error.localizedDescription
        }
    }

    private func upsertDetectedKey(_ info: DetectedKeyInfo) {
        var list = settings.detectedKeys
        list.removeAll { $0.secretKey == info.secretKey }
        list.append(info)
        settings.detectedKeys = list
    }

    private func applySelectedModel(_ modelName: String, for info: DetectedKeyInfo, category: ProviderCategory = .cleanup) {
        if category == .speech {
            switch info.provider {
            case .soniox:
                settings.sonioxModel = modelName
                settings.preferredCloudEngine = .soniox
                settings.globalDictationModel = .cloud(provider: .soniox, model: modelName)
            case .sarvam:
                settings.sarvamModel = modelName
                settings.preferredCloudEngine = .sarvam
                settings.globalDictationModel = .cloud(provider: .sarvam, model: modelName)
            case .openai:
                settings.openaiSpeechModel = modelName
                settings.globalDictationModel = .cloud(provider: .openai, model: modelName)
            case .groq:
                settings.groqSpeechModel = modelName
                settings.globalDictationModel = .cloud(provider: .groq, model: modelName)
            default:
                break
            }
            return
        }

        settings.cloudCleanupBaseURL = info.baseURL
        settings.cloudCleanupModel = modelName
        settings.globalTextModel = .cloud(provider: info.provider, model: modelName)
    }

    @discardableResult
    func saveSecret(_ value: String, for key: SecretKey) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            try secrets.setSecret(trimmed, for: key)
            refreshSecrets()
            return true
        } catch {
            Log.store.error("Could not save secret: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func removeSecret(for key: SecretKey) {
        do {
            try secrets.setSecret(nil, for: key)
            refreshSecrets()
        } catch {
            Log.store.error("Could not remove secret: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Dictionary

    func refreshDictionary() {
        dictionary = (try? database.fetchDictionary()) ?? []
    }

    func addDictionaryEntryFromDraft() {
        addDictionaryEntry(source: newDictionarySource, replacement: newDictionaryReplacement)
        newDictionarySource = ""
        newDictionaryReplacement = ""
    }

    func flashCopied(_ id: String) {
        copiedHistoryID = id
        copiedFlashTask?.cancel()
        copiedFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            guard !Task.isCancelled, self?.copiedHistoryID == id else { return }
            self?.copiedHistoryID = nil
        }
    }

    func addDictionaryEntry(source: String, replacement: String) {
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty else { return }
        let trimmedReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = DictionaryEntry(
            source: trimmedSource,
            replacement: trimmedReplacement.isEmpty ? trimmedSource : trimmedReplacement
        )
        do {
            try database.saveDictionaryEntry(entry)
            refreshDictionary()
        } catch {
            Log.store.error("Could not save dictionary entry: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setDictionaryEntry(_ entry: DictionaryEntry, enabled: Bool) {
        do {
            try database.setDictionaryEntryEnabled(id: entry.id, enabled: enabled)
            refreshDictionary()
        } catch {
            Log.store.error("Could not update dictionary entry: \(error.localizedDescription, privacy: .public)")
        }
    }

    func deleteDictionaryEntry(_ entry: DictionaryEntry) {
        do {
            try database.deleteDictionaryEntry(id: entry.id)
            refreshDictionary()
        } catch {
            Log.store.error("Could not delete dictionary entry: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: History

    func refreshHistory() {
        history = (try? database.fetchHistory(limit: 500)) ?? []
    }

    func copyHistoryText(_ record: HistoryRecord) {
        let text = record.finalText.isEmpty ? record.rawTranscript : record.finalText
        guard !text.isEmpty else { return }
        TextInserter.copyToClipboard(text)
        flashCopied(record.id)
    }

    func deleteHistory(_ record: HistoryRecord) {
        if playingRecordID == record.id { stopPlayback() }
        var path = record.audioPath
        if let deleted = try? database.deleteHistory(id: record.id) {
            path = deleted
        }
        removeAudioFile(at: path)
        refreshHistory()
    }

    func clearHistory() {
        stopPlayback()
        if let paths = try? database.clearHistory() {
            for path in paths { removeAudioFile(at: path) }
        }
        refreshHistory()
    }

    private func removeAudioFile(at path: String?) {
        guard let path, !path.isEmpty else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Closes the derived copy panel and re-inserts a saved dictation into its original app.
    /// The History window should be dismissed before calling this so the target app can come forward.
    func retryFromHistory(_ record: HistoryRecord) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard record.kind == .dictation else {
                await self.coordinator.retry(recordID: record.id)
                return
            }
            let targetBundle = record.bundleID
            if let targetBundle,
               NSWorkspace.shared.frontmostApplication?.bundleIdentifier != targetBundle,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: targetBundle) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            await self.coordinator.retry(recordID: record.id)
        }
    }

    // MARK: Audio playback

    func togglePlayback(_ record: HistoryRecord) {
        if playingRecordID == record.id {
            stopPlayback()
            return
        }
        guard let path = record.audioPath, FileManager.default.fileExists(atPath: path) else { return }
        stopPlayback()
        do {
            let player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
            player.delegate = self
            player.prepareToPlay()
            player.play()
            audioPlayer = player
            playingRecordID = record.id
        } catch {
            Log.audio.error("Playback failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stopPlayback() {
        audioPlayer?.stop()
        audioPlayer?.delegate = nil
        audioPlayer = nil
        playingRecordID = nil
    }

    func hasAudio(for record: HistoryRecord) -> Bool {
        guard let path = record.audioPath else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    // MARK: Permissions

    private func refreshPermissions() {
        let snapshot = PermissionSnapshot.current()
        if snapshot != permissions {
            permissions = snapshot
        }
        if snapshot.accessibilityTrusted != lastPermissions.accessibilityTrusted
            || snapshot.inputMonitoring != lastPermissions.inputMonitoring {
            // Re-install monitors so a newly granted permission takes effect immediately.
            hotkeyMonitor.stop()
            hotkeyMonitor.start()
        }
        lastPermissions = snapshot
    }

    func requestMicrophone() {
        Task { @MainActor [weak self] in
            _ = await AudioCapture.requestMicrophonePermission()
            self?.refreshPermissions()
        }
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refreshPermissions()
    }

    func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
        refreshPermissions()
    }

    func requestPostEvents() {
        _ = CGRequestPostEventAccess()
        refreshPermissions()
    }

    func requestRemindersAccess() {
        Task { @MainActor [weak self] in
            let store = EKEventStore()
            _ = try? await store.requestFullAccessToReminders()
            self?.refreshPermissions()
        }
    }

    func requestCalendarAccess() {
        Task { @MainActor [weak self] in
            let store = EKEventStore()
            _ = try? await store.requestFullAccessToEvents()
            self?.refreshPermissions()
        }
    }

    func openMicrophoneSettings() { openPrivacyPane("Privacy_Microphone") }
    func openAccessibilitySettings() { openPrivacyPane("Privacy_Accessibility") }
    func openInputMonitoringSettings() { openPrivacyPane("Privacy_ListenEvent") }
    func openRemindersSettings() { openPrivacyPane("Privacy_Reminders") }
    func openCalendarSettings() { openPrivacyPane("Privacy_Calendars") }
    func openPasteboardSettings() { openPrivacyPane("Privacy_Pasteboard") }

    func refreshPermissionsNow() {
        refreshPermissions()
    }

    private func openPrivacyPane(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }
}

extension AppModel: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.stopPlayback()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            self?.stopPlayback()
        }
    }
}
