import EventKit
import JustSpeakCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    private var tabSelection: Binding<SettingsTab?> {
        Binding(
            get: { model.settingsTab },
            set: { if let tab = $0 { model.settingsTab = tab } }
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: tabSelection) {
                    ForEach(SettingsTab.allCases) { tab in
                        Text(tab.title)
                            .tag(tab)
                    }
                }
                .listStyle(.sidebar)

                Divider()

                HStack {
                    Button("Quit") {
                        model.quit()
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .keyboardShortcut("q")
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .frame(width: 164)

            Divider()

            Group {
                switch model.settingsTab {
                case .general: GeneralSettingsTab()
                case .modes: ModesTabView()
                case .cloud: CloudSettingsTab()
                case .commands: CommandsSettingsTab()
                case .history: HistoryView()
                case .permissions: PermissionsSettingsTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 820, height: 620)
    }
}

private func subtitle(_ text: String) -> some View {
    Text(text)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
}

// MARK: - General

private struct GeneralSettingsTab: View {
    @EnvironmentObject var model: AppModel

    private func engineLabel(_ engine: SpeechEngineID) -> String {
        switch engine {
        case .auto: return "Auto (recommended)"
        case .parakeet: return "Parakeet (local, English)"
        case .whisperKit: return "WhisperKit (local, multilingual)"
        case .soniox: return "Soniox (cloud)"
        case .sarvam: return "Sarvam (cloud)"
        case .openaiWhisper: return "OpenAI (cloud)"
        case .groqWhisper: return "Groq Whisper (cloud)"
        }
    }

    private var canAddWordReplacement: Bool {
        !model.newDictionarySource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            Section("Speech") {
                Picker("Active Mode", selection: $model.settings.activeModeID) {
                    ForEach(model.settings.modes) { mode in
                        Text(mode.name).tag(mode.id)
                    }
                }
                Picker("Dictation Model", selection: Binding<DictationModelChoice>(
                    get: { model.settings.globalDictationModel },
                    set: { model.selectGlobalDictationChoice($0) }
                )) {
                    Text("Auto (recommended)").tag(DictationModelChoice.auto)
                    let readyLocal = model.allLocalCatalogSpecs.filter {
                        model.downloadedLocalModelIDs.contains($0.id)
                            || $0.backend.isBuiltIn
                            || model.settings.globalDictationModel == .local(modelID: $0.id)
                    }
                    Section("Local Models") {
                        ForEach(readyLocal) { spec in
                            let ready = model.downloadedLocalModelIDs.contains(spec.id) || spec.backend.isBuiltIn
                            Text(ready ? spec.name : "\(spec.name) (Not downloaded)")
                                .tag(DictationModelChoice.local(modelID: spec.id))
                        }
                    }
                    let cloudProviders = model.connectedCloudDictationProviders
                    if !cloudProviders.isEmpty {
                        Section("Connected Cloud Models") {
                            ForEach(cloudProviders) { info in
                                let models = info.availableSpeechModels.isEmpty
                                    ? (info.selectedSpeechModel.isEmpty ? (info.selectedModel.isEmpty ? [] : [info.selectedModel]) : [info.selectedSpeechModel])
                                    : info.availableSpeechModels
                                ForEach(models, id: \.self) { modelID in
                                    Text("\(info.provider.displayName) · \(modelID)")
                                        .tag(DictationModelChoice.cloud(provider: info.provider, model: modelID))
                                }
                            }
                        }
                    }
                }
                routingStatus
                Picker("Default language", selection: $model.settings.languageMode) {
                    ForEach(LanguageMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                if model.settings.languageMode != .english {
                    Picker("Default output script", selection: $model.settings.outputScript) {
                        ForEach(OutputScript.allCases) { script in
                            Text(script.displayName).tag(script)
                        }
                    }
                }
                Toggle("Local-only mode", isOn: $model.settings.localOnly)
                subtitle(model.settings.localOnly
                    ? "On-device only. Cloud speech and cloud cleanup are disabled."
                    : "Allows configured cloud engines and cloud AI cleanup.")
                Toggle("Local IDE Developer Mode", isOn: $model.settings.localDeveloperMode)
                    .disabled(!model.settings.localOnly)
                subtitle("With Local-only mode on, use filenames and identifiers from supported editors and terminals to improve dictation.")
            }

            Section("Audio & Insertion") {
                Picker("Microphone", selection: $model.settings.microphonePreference) {
                    ForEach(MicrophonePreference.allCases) { preference in
                        Text(preference.displayName).tag(preference)
                    }
                }
                Toggle("Lower other audio while recording", isOn: $model.settings.duckOtherAudio)
                if model.settings.duckOtherAudio {
                    subtitle("Playback volume returns when recording ends. The microphone doesn't stay warm in this mode.")
                } else {
                    Picker("Keep mic warm", selection: $model.settings.keepMicWarmSeconds) {
                        Text("Off").tag(0.0)
                        Text("2 seconds").tag(2.0)
                        Text("4 seconds").tag(4.0)
                        Text("8 seconds").tag(8.0)
                    }
                }
                Picker("Insert text via", selection: $model.settings.insertionMethod) {
                    ForEach(InsertionMethod.allCases) { method in
                        Text(method.displayName).tag(method)
                    }
                }
            }

            AppDictationOutputSettings()
            RomanizedSpellingSettings()

            Section("Word Replacements") {
                HStack(spacing: 8) {
                    TextField("Spoken as", text: $model.newDictionarySource, prompt: Text("kubectl, Ananya…"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            if canAddWordReplacement {
                                model.addDictionaryEntryFromDraft()
                            }
                        }
                    TextField("Write as", text: $model.newDictionaryReplacement, prompt: Text("Optional"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            if canAddWordReplacement {
                                model.addDictionaryEntryFromDraft()
                            }
                        }
                    Button("Add") {
                        model.addDictionaryEntryFromDraft()
                    }
                    .disabled(!canAddWordReplacement)
                }
                subtitle("Boosts recognition and fixes spelling after transcription.")

                if model.dictionary.isEmpty {
                    subtitle("No word replacements yet.")
                } else {
                    ForEach(model.dictionary) { entry in
                        WordReplacementRow(
                            entry: entry,
                            onToggle: { model.setDictionaryEntry(entry, enabled: $0) },
                            onDelete: { model.deleteDictionaryEntry(entry) }
                        )
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            model.refreshDictionary()
        }
    }

    private var routingStatus: some View {
        Text(model.routingPreview.text)
            .font(.caption)
            .foregroundStyle(model.routingPreview.isBlocked ? Color.red : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AppDictationOutputSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Section("Output by App") {
            subtitle("JustSpeak uses the saved language and script when you start dictating in that app.")

            let saved = model.settings.appDictationPreferences
            let bundleIDs = saved.keys.sorted {
                let lhs = saved[$0]?.appName ?? $0
                let rhs = saved[$1]?.appName ?? $1
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
            ForEach(bundleIDs, id: \.self) { bundleID in
                if let preference = saved[bundleID] {
                    HStack {
                        Picker(preference.appName, selection: Binding(
                            get: { model.settings.appDictationOutput(for: bundleID) ?? preference.output },
                            set: { setOutput($0, bundleID: bundleID, name: preference.appName) }
                        )) {
                            ForEach(AppDictationOutput.allCases) { output in
                                Text(output.displayName).tag(output)
                            }
                        }
                        .help(bundleID)
                        Button("Remove", role: .destructive) {
                            setOutput(nil, bundleID: bundleID, name: preference.appName)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Use default output for \(preference.appName)")
                    }
                }
            }

            Menu("Add App", systemImage: "plus") {
                let available = model.appOutputCandidates.filter {
                    model.settings.appDictationOutput(for: $0.bundleID) == nil
                }
                if available.isEmpty {
                    Text("No other apps found")
                }
                ForEach(available) { app in
                    Menu(app.appName) {
                        ForEach(AppDictationOutput.allCases) { output in
                            Button(output.displayName) {
                                setOutput(output, bundleID: app.bundleID, name: app.appName)
                            }
                        }
                    }
                }
            }
            .fixedSize()
        }
        .onAppear { model.appOutputCandidates = model.installedApplicationsForTriggers() }
    }

    private func setOutput(_ output: AppDictationOutput?, bundleID: String, name: String) {
        model.settings.setAppDictationOutput(output, bundleID: bundleID, appName: name)
    }
}

private struct RomanizedSpellingSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Section("Romanized Spellings") {
            subtitle("For Hinglish and Benglish with English letters. Enter comma-separated spellings of one word, then choose how to write it.")
            ForEach($model.settings.romanizationRules) { $rule in
                HStack(spacing: 8) {
                    Picker("Rule language", selection: $rule.language) {
                        Text("Hinglish").tag(LanguageMode.hinglish)
                        Text("Benglish").tag(LanguageMode.benglish)
                    }
                    .labelsHidden()
                    .fixedSize()

                    TextField("Spelling variants", text: $rule.variants,
                              prompt: Text(rule.language == .benglish ? "bhalo, valo" : "bhai, bha'i"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    TextField("Preferred spelling", text: $rule.preferredSpelling, prompt: Text("Write as"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    Button("Remove", role: .destructive) {
                        let id = rule.id
                        model.settings.romanizationRules.removeAll { $0.id == id }
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button("Add Spelling Rule", systemImage: "plus") {
                let language: LanguageMode = model.settings.languageMode == .benglish ? .benglish : .hinglish
                model.settings.romanizationRules.append(.init(language: language))
            }
        }
    }
}

private struct WordReplacementRow: View {
    let entry: DictionaryEntry
    let onToggle: (Bool) -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { entry.enabled }, set: { onToggle($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            Text(entry.source)
                .font(.system(size: 13, weight: .medium))
            if entry.source.caseInsensitiveCompare(entry.replacement) != .orderedSame {
                Text("→")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text(entry.replacement)
                    .font(.system(size: 13))
            }
            Spacer()
            Button("Remove", role: .destructive, action: onDelete)
                .font(.caption)
                .foregroundStyle(.secondary)
                .buttonStyle(.borderless)
        }
        .opacity(entry.enabled ? 1 : 0.55)
    }
}

// MARK: - AI Models

private struct CloudSettingsTab: View {
    @EnvironmentObject var model: AppModel

    private var cleanupKeys: [DetectedKeyInfo] {
        model.settings.detectedKeys.filter { $0.provider.supportsTextProcessing }
    }

    private var dictationKeys: [DetectedKeyInfo] {
        model.settings.detectedKeys.filter { $0.provider.supportsSpeechRecognition }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top underlined tabs: Dictation | AI Processing
            HStack(spacing: 22) {
                ForEach(AIModelsSectionTab.allCases) { tab in
                    UnderlinedTabButton(
                        title: tab.title,
                        isSelected: model.aiModelsSection == tab,
                        fontSize: 18,
                        underlineHeight: 2
                    ) {
                        model.aiModelsSection = tab
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 8)

            if model.aiModelsSection == .dictation {
                dictationSection
            } else {
                processingSection
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            model.refreshSecrets()
            model.refreshLocalModels()
            if model.liveWhisperSpecs.isEmpty {
                model.refreshLiveLocalCatalog()
            }
        }
    }

    private var dictationSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Subtitle + sub-tabs: Your API Keys | Local Models
            HStack(alignment: .bottom, spacing: 12) {
                Text("Pick the model that turns your voice into text.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)

                Spacer()

                HStack(spacing: 18) {
                    ForEach(DictationSourceTab.allCases) { tab in
                        UnderlinedTabButton(
                            title: tab.title,
                            isSelected: model.dictationSourceTab == tab,
                            fontSize: 13,
                            underlineHeight: 2
                        ) {
                            model.dictationSourceTab = tab
                        }
                    }
                }
            }
            .padding(.horizontal, 24)

            Divider()
                .padding(.horizontal, 24)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if model.dictationSourceTab == .local {
                        HStack(spacing: 10) {
                            TextField("Custom WhisperKit variant ID…", text: $model.customWhisperVariantDraft)
                                .textFieldStyle(.roundedBorder)
                            Button("Download") {
                                model.addAndDownloadCustomWhisperVariant()
                            }
                            .disabled(model.customWhisperVariantDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            Spacer()

                            Button {
                                model.refreshLiveLocalCatalog()
                            } label: {
                                if model.isRefreshingLocalCatalog {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Refresh Online")
                                }
                            }
                            .disabled(model.isRefreshingLocalCatalog)

                            Button(role: .destructive) {
                                model.clearLocalModelCache()
                            } label: {
                                if model.isClearingModelCache {
                                    ProgressView().controlSize(.small)
                                } else if model.modelCacheBytes > 0 {
                                    Text("Clear Cache (\(ByteCountFormatter.string(fromByteCount: model.modelCacheBytes, countStyle: .file)))")
                                } else {
                                    Text("Clear Cache")
                                }
                            }
                            .disabled(model.isClearingModelCache || (model.modelCacheBytes == 0 && model.partialLocalModelIDs.isEmpty))
                        }

                        if let status = model.modelCacheStatusMessage, !status.isEmpty {
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        LocalModelsTable(
                            specs: model.allLocalCatalogSpecs,
                            selectedID: model.activeLocalModelIDForDisplay ?? "",
                            focusedID: model.focusedLocalModelID,
                            downloadedIDs: model.downloadedLocalModelIDs,
                            partialIDs: model.partialLocalModelIDs,
                            progressMap: model.localModelProgress,
                            errorMap: model.localModelErrors,
                            onSelect: { model.selectLocalModel($0) },
                            onDownload: { model.downloadLocalModel($0) },
                            onRemove: { model.removeLocalModel($0) }
                        )
                    } else {
                        SettingsSectionCard(title: "Dictation Model") {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("Active Dictation Model")
                                        .font(.system(size: 13, weight: .medium))
                                    Spacer()
                                    Picker("Active Dictation Model", selection: Binding<DictationModelChoice>(
                                        get: { model.settings.globalDictationModel },
                                        set: { model.selectGlobalDictationChoice($0) }
                                    )) {
                                        Text("Auto (recommended)").tag(DictationModelChoice.auto)
                                        let cloudProviders = model.connectedCloudDictationProviders
                                        if !cloudProviders.isEmpty {
                                            Section("Connected Cloud Models") {
                                                ForEach(cloudProviders) { info in
                                                    let models = info.availableSpeechModels.isEmpty
                                                        ? (info.selectedSpeechModel.isEmpty ? (info.selectedModel.isEmpty ? [] : [info.selectedModel]) : [info.selectedSpeechModel])
                                                        : info.availableSpeechModels
                                                    ForEach(models, id: \.self) { modelID in
                                                        Text("\(info.provider.displayName) · \(modelID)")
                                                            .tag(DictationModelChoice.cloud(provider: info.provider, model: modelID))
                                                    }
                                                }
                                            }
                                        }
                                        let readyLocal = model.allLocalCatalogSpecs.filter {
                                            model.downloadedLocalModelIDs.contains($0.id)
                                                || $0.backend.isBuiltIn
                                                || model.settings.globalDictationModel == .local(modelID: $0.id)
                                        }
                                        Section("Local Models") {
                                            ForEach(readyLocal) { spec in
                                                let ready = model.downloadedLocalModelIDs.contains(spec.id) || spec.backend.isBuiltIn
                                                Text(ready ? spec.name : "\(spec.name) (Not downloaded)")
                                                    .tag(DictationModelChoice.local(modelID: spec.id))
                                            }
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 240)
                                }

                                Text(model.routingPreview.text)
                                    .font(.caption)
                                    .foregroundStyle(model.routingPreview.isBlocked ? Color.red : Color.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        ProviderKeysCard(
                            category: .speech,
                            emptyTitle: "No API keys for Dictation",
                            emptySubtitle: "Connect OpenAI, Groq, Soniox, or Sarvam AI, or switch to Local Models.",
                            featuredProviders: [.openai, .groq, .soniox, .sarvam],
                            allProviders: APIProviderKind.speechProviders,
                            keys: dictationKeys,
                            draftProvider: model.dictationDraftProvider,
                            keyDraft: $model.dictationKeyDraft,
                            customURLDraft: .constant(""),
                            isConnecting: model.isDetectingDictationKey,
                            errorMessage: model.dictationKeyError,
                            refreshingKeyID: model.refreshingKeyID,
                            onPickProvider: { model.beginAddingProvider($0, category: .speech) },
                            onCancelDraft: { model.cancelAddingProvider(category: .speech) },
                            onConnect: { model.connectProvider($0, category: .speech) },
                            onSelectModel: { modelName, info in model.selectModel(modelName, for: info, category: .speech) },
                            onRefresh: { model.refreshModels(for: $0) },
                            onRemove: { model.removeDetectedKey($0) }
                        )
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
        }
    }

    private var processingSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Optionally clean up, format, or rewrite your dictated transcript.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)
                Spacer()
            }
            .padding(.horizontal, 24)

            Divider()
                .padding(.horizontal, 24)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    SettingsSectionCard(title: "AI Text Cleanup") {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Cleanup Model")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                Picker("Cleanup Model", selection: Binding<UnifiedTextCleanupChoice>(
                                    get: { model.unifiedTextCleanupChoice },
                                    set: { model.selectUnifiedTextCleanupChoice($0) }
                                )) {
                                    Text("Off — Basic rules only").tag(UnifiedTextCleanupChoice.off)
                                    Text("Auto — On-Device, else Cloud").tag(UnifiedTextCleanupChoice.auto)
                                    Text(FoundationModelsChatClient.isAvailable ? "Apple On-Device AI" : "Apple On-Device AI (Unavailable)")
                                        .tag(UnifiedTextCleanupChoice.onDevice)
                                    let cloudProviders = model.connectedCloudTextProviders
                                    if !cloudProviders.isEmpty {
                                        ForEach(cloudProviders) { info in
                                            let models = info.availableModels.isEmpty
                                                ? (info.selectedModel.isEmpty ? [] : [info.selectedModel])
                                                : info.availableModels
                                            if !models.isEmpty {
                                                Section(info.provider.displayName) {
                                                    ForEach(models, id: \.self) { modelID in
                                                        Text("\(info.provider.displayName) · \(modelID)")
                                                            .tag(UnifiedTextCleanupChoice.cloud(provider: info.provider, model: modelID))
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 250)
                            }

                            Text(model.unifiedTextCleanupChoice.summaryDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Divider()

                            VStack(alignment: .leading, spacing: 3) {
                                Text("Apple Foundation Models: \(FoundationModelsChatClient.availabilityDescription)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !FoundationModelsChatClient.isAvailable {
                                    Text("Requires macOS 26+ on Apple Silicon with Apple Intelligence enabled in System Settings.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary.opacity(0.85))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            Divider()

                            HStack {
                                Text("Timeout")
                                    .font(.system(size: 13))
                                Spacer()
                                Text(String(format: "%.2f s", model.settings.cleanupTimeoutSeconds))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Slider(value: $model.settings.cleanupTimeoutSeconds, in: 0.5...3.0, step: 0.25)
                                    .frame(width: 170)
                            }

                            Divider()

                            Toggle("Skip AI for short, clean sentences", isOn: $model.settings.skipCleanupForShortSentences)
                                .font(.system(size: 13))
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Your API Keys")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 2)

                        ProviderKeysCard(
                            category: .cleanup,
                            emptyTitle: "No API keys for AI Processing",
                            emptySubtitle: "Use your own account with OpenAI, Google Gemini, Groq and more.",
                            featuredProviders: [.openai, .gemini, .groq],
                            allProviders: APIProviderKind.cleanupProviders,
                            keys: cleanupKeys,
                            draftProvider: model.cleanupDraftProvider,
                            keyDraft: $model.cleanupKeyDraft,
                            customURLDraft: $model.cleanupCustomURLDraft,
                            isConnecting: model.isDetectingCleanupKey,
                            errorMessage: model.cleanupKeyError,
                            refreshingKeyID: model.refreshingKeyID,
                            onPickProvider: { model.beginAddingProvider($0, category: .cleanup) },
                            onCancelDraft: { model.cancelAddingProvider(category: .cleanup) },
                            onConnect: { model.connectProvider($0, category: .cleanup) },
                            onSelectModel: { modelName, info in model.selectModel(modelName, for: info, category: .cleanup) },
                            onRefresh: { model.refreshModels(for: $0) },
                            onRemove: { model.removeDetectedKey($0) }
                        )
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
        }
    }
}

private struct UnderlinedTabButton: View {
    let title: String
    let isSelected: Bool
    let fontSize: CGFloat
    let underlineHeight: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: fontSize, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                Rectangle()
                    .fill(isSelected ? Color.accentColor : Color.clear)
                    .frame(height: underlineHeight)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsSectionCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)

            content()
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                )
        }
    }
}

private struct LocalModelsTable: View {
    let specs: [LocalModelSpec]
    let selectedID: String
    let focusedID: String?
    let downloadedIDs: Set<String>
    let partialIDs: Set<String>
    let progressMap: [String: Double]
    let errorMap: [String: String]
    let onSelect: (LocalModelSpec) -> Void
    let onDownload: (LocalModelSpec) -> Void
    let onRemove: (LocalModelSpec) -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Text("MODEL")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 26)
                Text("ACCURACY")
                    .frame(width: 68, alignment: .leading)
                Text("SPEED")
                    .frame(width: 60, alignment: .leading)
                Text("FEATURES")
                    .frame(width: 112, alignment: .leading)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            ForEach(specs) { spec in
                LocalModelRow(
                    spec: spec,
                    isSelected: selectedID == spec.id,
                    isFocused: focusedID == spec.id,
                    isDownloaded: downloadedIDs.contains(spec.id) || spec.backend.isBuiltIn,
                    hasPartial: partialIDs.contains(spec.id),
                    progress: progressMap[spec.id],
                    errorMessage: errorMap[spec.id],
                    onSelect: { onSelect(spec) },
                    onDownload: { onDownload(spec) },
                    onRemove: { onRemove(spec) }
                )
                if spec.id != specs.last?.id {
                    Divider()
                        .padding(.leading, 38)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
        )
    }
}

private struct LocalModelRow: View {
    let spec: LocalModelSpec
    let isSelected: Bool
    let isFocused: Bool
    let isDownloaded: Bool
    let hasPartial: Bool
    let progress: Double?
    let errorMessage: String?
    let onSelect: () -> Void
    let onDownload: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // Radio selector
            Button(action: onSelect) {
                ZStack {
                    Circle()
                        .strokeBorder(
                            isSelected ? Color.accentColor : (isFocused ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.5)),
                            lineWidth: 1.5
                        )
                        .frame(width: 14, height: 14)
                    if isSelected {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 7, height: 7)
                    }
                }
            }
            .buttonStyle(.plain)

            // Brand logo
            LocalModelLogoView(brand: spec.brand)

            // Model info + explicit Download / one-click Delete
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(spec.name)
                        .font(.system(size: 13, weight: .semibold))
                    if spec.recommended {
                        Text("Recommended")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentColor))
                    }
                }
                Text(spec.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let progress {
                    HStack(spacing: 8) {
                        ProgressView(value: progress)
                            .frame(width: 130)
                            .controlSize(.small)
                        Text("Downloading \(Int((progress * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 3)
                } else if spec.backend.isBuiltIn {
                    Text("Built-in")
                        .font(.caption2)
                        .foregroundStyle(.green)
                        .padding(.top, 1)
                } else if isDownloaded {
                    HStack(spacing: 12) {
                        Text(isSelected ? "Active on-device" : "Downloaded")
                            .font(.caption2)
                            .foregroundStyle(.green)
                        Button("Delete", role: .destructive, action: onRemove)
                            .buttonStyle(.borderless)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.red)
                    }
                    .padding(.top, 2)
                } else if hasPartial {
                    HStack(spacing: 10) {
                        Text("Incomplete download")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Button("Re-download (\(spec.sizeLabel))", action: onDownload)
                            .buttonStyle(.borderless)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Button("Delete", role: .destructive, action: onRemove)
                            .buttonStyle(.borderless)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.red)
                    }
                    .padding(.top, 2)
                } else if isFocused {
                    HStack(spacing: 8) {
                        Button(action: onDownload) {
                            Text("Download (\(spec.sizeLabel))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule()
                                        .fill(Color.accentColor)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 3)
                } else {
                    Text("Not downloaded — click to view Download option")
                        .font(.caption2)
                        .foregroundStyle(.secondary.opacity(0.8))
                        .padding(.top, 1)
                }

                if let errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Accuracy
            MetricRatingView(value: spec.accuracy)
                .frame(width: 68, alignment: .leading)

            // Speed
            MetricRatingView(value: spec.speed)
                .frame(width: 60, alignment: .leading)

            // Features
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 5, height: 5)
                    Text(spec.sizeLabel)
                }
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 5, height: 5)
                    Text(spec.supportsIndic ? "Hindi/Bengali+" : spec.languageScope.rawValue)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(width: 112, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isFocused && !isDownloaded ? Color.accentColor.opacity(0.08) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect()
        }
    }
}

private struct MetricRatingView: View {
    let value: Double

    var body: some View {
        HStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 1.5) {
                ForEach(1...5, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Double(index) <= value.rounded(.toNearestOrAwayFromZero) ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.25))
                        .frame(width: 2.5, height: CGFloat(3.0 + Double(index) * 1.6))
                }
            }
            Text(String(format: "%.1f", value))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

private struct ProviderKeysCard: View {
    let category: ProviderCategory
    let emptyTitle: String
    let emptySubtitle: String
    let featuredProviders: [APIProviderKind]
    let allProviders: [APIProviderKind]
    let keys: [DetectedKeyInfo]
    let draftProvider: APIProviderKind?
    @Binding var keyDraft: String
    @Binding var customURLDraft: String
    let isConnecting: Bool
    let errorMessage: String?
    let refreshingKeyID: String?
    let onPickProvider: (APIProviderKind) -> Void
    let onCancelDraft: () -> Void
    let onConnect: (APIProviderKind) -> Void
    let onSelectModel: (String, DetectedKeyInfo) -> Void
    let onRefresh: (DetectedKeyInfo) -> Void
    let onRemove: (DetectedKeyInfo) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let draftProvider {
                draftEntryView(for: draftProvider)
            } else if keys.isEmpty {
                emptyStateView
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(keys) { info in
                        DetectedKeyCard(
                            info: info,
                            category: category,
                            isRefreshing: refreshingKeyID == info.id,
                            manualDraft: Binding(
                                get: { AppModel.shared.manualKeyModelDrafts["\(info.id):\(category.rawValue)"] ?? "" },
                                set: { AppModel.shared.manualKeyModelDrafts["\(info.id):\(category.rawValue)"] = $0 }
                            ),
                            onSelectModel: { modelName in
                                onSelectModel(modelName, info)
                            },
                            onRefresh: {
                                onRefresh(info)
                            },
                            onRemove: {
                                onRemove(info)
                            }
                        )
                        if info.id != keys.last?.id {
                            Divider()
                        }
                    }
                }
                .padding(14)
            }

            Divider()

            HStack {
                Menu {
                    ForEach(allProviders) { provider in
                        Button(provider.displayName) {
                            onPickProvider(provider)
                        }
                    }
                } label: {
                    Text("+ Add Provider")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
        )
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Text(emptyTitle)
                .font(.system(size: 13, weight: .semibold))
            Text(emptySubtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                ForEach(featuredProviders) { provider in
                    Button {
                        onPickProvider(provider)
                    } label: {
                        HStack(spacing: 6) {
                            ProviderLogoView(provider: provider)
                            Text(provider.displayName)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.06))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                    )
                }

                if allProviders.count > featuredProviders.count {
                    Menu {
                        ForEach(allProviders) { provider in
                            Button(provider.displayName) {
                                onPickProvider(provider)
                            }
                        }
                    } label: {
                        Text("All Providers…")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(Color.primary.opacity(0.06))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                            )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.vertical, 22)
    }

    private func draftEntryView(for provider: APIProviderKind) -> some View {
        let canSubmit = !keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isConnecting
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProviderLogoView(provider: provider)
                Text("Add \(provider.displayName)")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Cancel") {
                    onCancelDraft()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if provider == .custom {
                TextField("Base URL", text: $customURLDraft, prompt: Text("https://api.example.com/v1"))
                    .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 8) {
                SecureField("Paste \(provider.displayName) API key", text: $keyDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if canSubmit { onConnect(provider) }
                    }
                Button {
                    onConnect(provider)
                } label: {
                    if isConnecting {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 58)
                    } else {
                        Text("Connect")
                            .frame(minWidth: 58)
                    }
                }
                .disabled(!canSubmit)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
    }
}

private struct DetectedKeyCard: View {
    let info: DetectedKeyInfo
    let category: ProviderCategory
    let isRefreshing: Bool
    @Binding var manualDraft: String
    let onSelectModel: (String) -> Void
    let onRefresh: () -> Void
    let onRemove: () -> Void

    private var currentModel: String {
        if category == .speech && info.provider != .soniox && info.provider != .sarvam {
            return info.selectedSpeechModel
        }
        return info.selectedModel
    }

    private var modelSelection: Binding<String> {
        Binding(
            get: { currentModel },
            set: { onSelectModel($0) }
        )
    }

    private var modelChoices: [String] {
        let baseList = (category == .speech && info.provider != .soniox && info.provider != .sarvam)
            ? info.availableSpeechModels
            : info.availableModels
        if baseList.contains(currentModel) || currentModel.isEmpty {
            return baseList
        }
        return [currentModel] + baseList
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProviderLogoView(provider: info.provider)
                Circle()
                    .fill(info.verified ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(info.provider.displayName)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: onRefresh) {
                    if isRefreshing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("Refresh")
                            .font(.caption)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(isRefreshing)

                Button("Remove", role: .destructive, action: onRemove)
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }

            if !modelChoices.isEmpty {
                Picker("Model", selection: modelSelection) {
                    ForEach(modelChoices, id: \.self) { modelID in
                        Text(modelID).tag(modelID)
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(
                    currentModel.isEmpty ? "Enter model ID (e.g. provider model)…" : "Or enter custom model ID…",
                    text: $manualDraft
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let trimmed = manualDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onSelectModel(trimmed)
                    manualDraft = ""
                }
                Button("Set") {
                    let trimmed = manualDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onSelectModel(trimmed)
                    manualDraft = ""
                }
                .disabled(manualDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(.caption)

            if let note = info.statusNote, !note.isEmpty {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Commands

@MainActor
private final class HotkeyRecorderModel: ObservableObject {
    @Published var recordingTarget: HotkeyMode?
    @Published var errorMessage: String?
    private var monitor: Any?
    private var onPauseChange: ((Bool) -> Void)?

    func startRecording(for mode: HotkeyMode, onPauseChange: @escaping (Bool) -> Void, onCaptured: @escaping (HotkeyTrigger) -> Void) {
        stopRecording()
        self.onPauseChange = onPauseChange
        errorMessage = nil
        recordingTarget = mode
        onPauseChange(true)

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                self.stopRecording()
                return nil
            }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !modifiers.isEmpty else {
                self.errorMessage = "Include a modifier (⌘, ⌥, ⌃, or ⇧), or pick a modifier preset."
                return nil
            }
            let label = HotkeyTrigger.keyLabel(for: event.keyCode, charactersIgnoringModifiers: event.charactersIgnoringModifiers)
            let trigger = HotkeyTrigger.keyCombo(keyCode: event.keyCode, modifiers: modifiers, keyLabel: label)
            self.stopRecording()
            onCaptured(trigger)
            return nil
        }
    }

    func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if recordingTarget != nil {
            recordingTarget = nil
            onPauseChange?(false)
        }
    }
}

private struct HotkeyConfigRow: View {
    let title: String
    let subtitleText: String
    let trigger: HotkeyTrigger?
    let otherTrigger: HotkeyTrigger?
    let allowClear: Bool
    let isRecording: Bool
    let onSelect: (HotkeyTrigger) -> Void
    let onClear: (() -> Void)?
    let onToggleRecord: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(subtitleText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                if allowClear, let onClear {
                    Button("Off") {
                        onClear()
                    }
                    Divider()
                }
                ForEach(HotkeyTrigger.presets, id: \.self) { preset in
                    Button {
                        onSelect(preset)
                    } label: {
                        if preset == trigger {
                            Label(preset.displayName, systemImage: "checkmark")
                        } else {
                            Text(preset.displayName)
                        }
                    }
                    .disabled(preset == otherTrigger)
                }
            } label: {
                Text(trigger?.displayName ?? "Off")
                    .frame(minWidth: 105)
            }
            .fixedSize()

            Button(isRecording ? "Press combo…" : "Record") {
                onToggleRecord()
            }
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}

private struct CommandsSettingsTab: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var recorder = HotkeyRecorderModel()

    private func assign(_ trigger: HotkeyTrigger, for mode: HotkeyMode) {
        recorder.errorMessage = nil
        switch mode {
        case .dictation:
            if let conflict = model.hotkeyConflictDescription(for: trigger, excludingModeID: DictationMode.defaultModeID, isCommand: false) {
                recorder.errorMessage = conflict
                return
            }
            model.settings.dictationHotkey = trigger
            if let idx = model.settings.modes.firstIndex(where: { $0.isDefault || $0.id == DictationMode.defaultModeID }) {
                model.settings.modes[idx].shortcut = trigger
            }
        case .command:
            if let conflict = model.hotkeyConflictDescription(for: trigger, excludingModeID: nil, isCommand: true) {
                recorder.errorMessage = conflict
                return
            }
            model.settings.commandHotkey = trigger
        }
    }

    var body: some View {
        Form {
            Section("Hold-to-talk keys") {
                HotkeyConfigRow(
                    title: "Default Dictation",
                    subtitleText: "Hold to speak in your active Mode, release to insert.",
                    trigger: model.settings.dictationHotkey,
                    otherTrigger: model.settings.commandHotkey,
                    allowClear: false,
                    isRecording: recorder.recordingTarget == .dictation,
                    onSelect: { assign($0, for: .dictation) },
                    onClear: nil,
                    onToggleRecord: {
                        if recorder.recordingTarget == .dictation {
                            recorder.stopRecording()
                        } else {
                            recorder.startRecording(
                                for: .dictation,
                                onPauseChange: { model.setHotkeyMonitorPaused($0) },
                                onCaptured: { assign($0, for: .dictation) }
                            )
                        }
                    }
                )
                HotkeyConfigRow(
                    title: "Commands",
                    subtitleText: "Hold to transform selection or run an action. Set to Off to free Right Command for a Mode.",
                    trigger: model.settings.commandHotkey,
                    otherTrigger: model.settings.dictationHotkey,
                    allowClear: true,
                    isRecording: recorder.recordingTarget == .command,
                    onSelect: { assign($0, for: .command) },
                    onClear: {
                        recorder.stopRecording()
                        recorder.errorMessage = nil
                        model.settings.commandHotkey = nil
                    },
                    onToggleRecord: {
                        if recorder.recordingTarget == .command {
                            recorder.stopRecording()
                        } else {
                            recorder.startRecording(
                                for: .command,
                                onPauseChange: { model.setHotkeyMonitorPaused($0) },
                                onCaptured: { assign($0, for: .command) }
                            )
                        }
                    }
                )
                if let error = recorder.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                if model.settings.dictationHotkey != .rightOption || model.settings.commandHotkey != .rightCommand {
                    HStack {
                        Spacer()
                        Button("Reset Defaults") {
                            recorder.stopRecording()
                            recorder.errorMessage = nil
                            model.settings.dictationHotkey = .rightOption
                            model.settings.commandHotkey = .rightCommand
                            if let idx = model.settings.modes.firstIndex(where: { $0.isDefault || $0.id == DictationMode.defaultModeID }) {
                                model.settings.modes[idx].shortcut = .rightOption
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Supported voice commands") {
                CommandExample(phrase: "“shorten this”", result: "Shorten selected text")
                CommandExample(phrase: "“fix grammar”", result: "Fix grammar and punctuation")
                CommandExample(phrase: "“translate to Hindi”", result: "Translate selection")
                CommandExample(phrase: "“make bullets”", result: "Convert selection to bullets")
                CommandExample(phrase: "“open Notes”", result: "Launch an installed app")
                CommandExample(phrase: "“search for …”", result: "Web search in DuckDuckGo")
                CommandExample(phrase: "“remind me to …”", result: "Create a Reminder")
                CommandExample(phrase: "“schedule … tomorrow at 3 pm”", result: "Create a Calendar event")
                CommandExample(phrase: "“run shortcut …”", result: "Confirm and run Shortcut")
                subtitle("Voice-only triggers; send, delete, and payment actions are refused.")
            }
        }
        .formStyle(.grouped)
        .onDisappear {
            recorder.stopRecording()
        }
    }
}

private struct CommandExample: View {
    let phrase: String
    let result: String

    var body: some View {
        HStack {
            Text(phrase)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .frame(width: 220, alignment: .leading)
            Text(result)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }
}

// MARK: - Permissions

private struct PermissionsSettingsTab: View {
    @EnvironmentObject var model: AppModel

    private var micStatusText: String {
        switch model.permissions.microphoneStatus {
        case .authorized: return "Allowed"
        case .notDetermined: return "Not requested"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        @unknown default: return "Unknown"
        }
    }

    private var accessibilityGranted: Bool {
        model.permissions.accessibilityTrusted && model.permissions.postEvents
    }

    private var remindersGranted: Bool {
        switch model.permissions.remindersStatus {
        case .fullAccess, .authorized: return true
        default: return false
        }
    }

    private var calendarsGranted: Bool {
        switch model.permissions.calendarsStatus {
        case .fullAccess, .authorized: return true
        default: return false
        }
    }

    private func eventKitStatus(_ status: EKAuthorizationStatus) -> String {
        switch status {
        case .fullAccess, .authorized: return "Allowed"
        case .writeOnly: return "Write only"
        case .notDetermined: return "On demand"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        @unknown default: return "Unknown"
        }
    }

    var body: some View {
        Form {
            Section("Required") {
                PermissionLine(
                    title: "Microphone",
                    detail: "Records only while holding your Mode or Command shortcut (\(model.settings.dictationHotkey.displayName)\(model.settings.commandHotkey.map { " / \($0.displayName)" } ?? "")).",
                    granted: model.permissions.microphoneAuthorized,
                    status: micStatusText
                ) {
                    switch model.permissions.microphoneStatus {
                    case .notDetermined: Button("Request") { model.requestMicrophone() }
                    case .authorized: EmptyView()
                    default: Button("Open Settings") { model.openMicrophoneSettings() }
                    }
                }

                PermissionLine(
                    title: "Accessibility",
                    detail: "Reads app context and inserts text at your cursor.",
                    granted: accessibilityGranted,
                    status: accessibilityGranted ? "Allowed" : "Not allowed"
                ) {
                    if !model.permissions.accessibilityTrusted {
                        Button("Request") { model.requestAccessibility() }
                    } else if !model.permissions.postEvents {
                        Button("Request") { model.requestPostEvents() }
                    }
                    Button("Open Settings") { model.openAccessibilitySettings() }
                }

                PermissionLine(
                    title: "Input Monitoring",
                    detail: "Detects hold-to-talk keys while other apps are focused.",
                    granted: model.permissions.inputMonitoring,
                    status: model.permissions.inputMonitoring ? "Allowed" : "Not allowed"
                ) {
                    if !model.permissions.inputMonitoring {
                        Button("Request") { model.requestInputMonitoring() }
                    }
                    Button("Open Settings") { model.openInputMonitoringSettings() }
                }
            }

            Section("Optional") {
                PermissionLine(
                    title: "Reminders",
                    detail: "Used by “remind me to …” commands.",
                    granted: remindersGranted,
                    status: eventKitStatus(model.permissions.remindersStatus)
                ) {
                    if model.permissions.remindersStatus == .notDetermined {
                        Button("Allow") { model.requestRemindersAccess() }
                    } else if !remindersGranted {
                        Button("Open Settings") { model.openRemindersSettings() }
                    }
                }

                PermissionLine(
                    title: "Calendars",
                    detail: "Used by “schedule …” commands.",
                    granted: calendarsGranted,
                    status: eventKitStatus(model.permissions.calendarsStatus)
                ) {
                    if model.permissions.calendarsStatus == .notDetermined {
                        Button("Allow") { model.requestCalendarAccess() }
                    } else if !calendarsGranted {
                        Button("Open Settings") { model.openCalendarSettings() }
                    }
                }

                PermissionLine(
                    title: "Paste from Other Apps",
                    detail: "Set to Always Allow to restore your clipboard after pasting.",
                    granted: model.permissions.pasteAlwaysAllowed,
                    status: model.permissions.pasteAlwaysAllowed ? "Always Allow" : "Ask / Deny"
                ) {
                    Button("Open Settings") { model.openPasteboardSettings() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            model.refreshPermissionsNow()
        }
    }
}

private struct PermissionLine<Actions: View>: View {
    let title: String
    let detail: String
    let granted: Bool
    let status: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(granted ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(granted ? Color.green : Color.secondary)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                actions()
            }
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}
