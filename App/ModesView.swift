import AppKit
import JustSpeakCore
import SwiftUI

struct ModesTabView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Modes")
                        .font(.system(size: 22, weight: .bold))
                    Text("Build custom dictation workflows with shortcuts, app triggers, and AI processing.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 0) {
                    ForEach(model.settings.modes) { mode in
                        ModeListRow(
                            mode: mode,
                            isActive: model.settings.activeModeID == mode.id,
                            onEdit: { model.beginEditingMode(mode) },
                            onSetActive: { model.setActiveMode(mode) },
                            onDuplicate: { model.duplicateMode(mode) },
                            onDelete: { model.deleteMode(mode) }
                        )
                        if mode.id != model.settings.modes.last?.id {
                            Divider()
                                .padding(.horizontal, 14)
                        }
                    }

                    Divider()

                    HStack(spacing: 14) {
                        Button {
                            model.beginNewMode()
                        } label: {
                            Text("+ New Mode")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.borderless)

                        Spacer()

                        Button {
                            model.settingsTab = .cloud
                        } label: {
                            Text("AI Models")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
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
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: Binding(
            get: { model.editingModeDraft != nil },
            set: { if !$0 { model.cancelEditingMode() } }
        )) {
            ModeEditorSheet()
                .environmentObject(model)
        }
        .onAppear {
            model.refreshSecrets()
            model.refreshLocalModels()
        }
    }
}

private struct ModeListRow: View {
    let mode: DictationMode
    let isActive: Bool
    let onEdit: () -> Void
    let onSetActive: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(mode.name)
                        .font(.system(size: 13.5, weight: .semibold))
                    if isActive {
                        Text("Active")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentColor))
                    }
                    if !mode.appTriggers.isEmpty {
                        Text("\(mode.appTriggers.count) app\(mode.appTriggers.count == 1 ? "" : "s")")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                }
                Text(mode.summarySubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let shortcut = mode.shortcut {
                Text(shortcut.displayName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                    )
            }

            Menu {
                Button("Edit…", action: onEdit)
                if !isActive {
                    Button("Set as Active Mode", action: onSetActive)
                }
                Button("Duplicate", action: onDuplicate)
                if !mode.isDefault {
                    Divider()
                    Button("Delete", role: .destructive, action: onDelete)
                }
            } label: {
                Text("•••")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            onEdit()
        }
    }
}

@MainActor
private final class ModeEditorHelper: ObservableObject {
    @Published var isRecordingShortcut = false
    @Published var shortcutError: String?
    @Published var installedApps: [ModeAppTrigger] = []
    @Published var customTextModelInput = ""

    private var monitor: Any?
    private var onPauseChange: ((Bool) -> Void)?

    func loadApps(from model: AppModel) {
        installedApps = model.installedApplicationsForTriggers()
    }

    func startRecording(
        onPauseChange: @escaping (Bool) -> Void,
        onCaptured: @escaping (HotkeyTrigger) -> Void
    ) {
        stopRecording()
        self.onPauseChange = onPauseChange
        shortcutError = nil
        isRecordingShortcut = true
        onPauseChange(true)

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                self.stopRecording()
                return nil
            }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !modifiers.isEmpty else {
                self.shortcutError = "Include a modifier (⌘, ⌥, ⌃, or ⇧), or pick a preset."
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
        if isRecordingShortcut {
            isRecordingShortcut = false
            onPauseChange?(false)
        }
    }
}

private struct ModeEditorSheet: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var helper = ModeEditorHelper()

    private var draftBinding: Binding<DictationMode> {
        Binding(
            get: { model.editingModeDraft ?? DictationMode.makeDefault() },
            set: { model.editingModeDraft = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text(model.editingModeIsNew ? "New Mode" : (model.editingModeDraft?.name.isEmpty == false ? model.editingModeDraft!.name : "Mode Settings"))
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                Button {
                    helper.stopRecording()
                    model.cancelEditingMode()
                } label: {
                    Text("×")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Identity & Custom Instructions
                    modeCard("Workflow") {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Name")
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(width: 120, alignment: .leading)
                                TextField("e.g., Banglish Transcription", text: draftBinding.name)
                                    .textFieldStyle(.roundedBorder)
                            }

                            Divider()

                            VStack(alignment: .leading, spacing: 6) {
                                Text("Custom Instructions")
                                    .font(.system(size: 13, weight: .medium))
                                Text("Leave empty for standard cleanup/dictation, or describe how the AI should transform or translate your speech.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextEditor(text: draftBinding.instructions)
                                    .font(.system(size: 12.5))
                                    .frame(minHeight: 84, maxHeight: 120)
                                    .padding(6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(Color.primary.opacity(0.04))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                                    )
                            }
                        }
                    }

                    // Shortcut & App Triggers
                    modeCard("Triggers") {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 8) {
                                Text("Shortcut")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                Menu {
                                    Button("None") {
                                        helper.shortcutError = nil
                                        model.editingModeDraft?.shortcut = nil
                                    }
                                    Divider()
                                    ForEach(HotkeyTrigger.presets, id: \.self) { preset in
                                        Button(preset.displayName) {
                                            assignShortcut(preset)
                                        }
                                    }
                                } label: {
                                    Text(model.editingModeDraft?.shortcut?.displayName ?? "None")
                                        .frame(minWidth: 110)
                                }
                                .fixedSize()

                                Button(helper.isRecordingShortcut ? "Press combo…" : "Record") {
                                    if helper.isRecordingShortcut {
                                        helper.stopRecording()
                                    } else {
                                        helper.startRecording(
                                            onPauseChange: { model.setHotkeyMonitorPaused($0) },
                                            onCaptured: { assignShortcut($0) }
                                        )
                                    }
                                }
                                .controlSize(.small)
                            }

                            if let shortcutError = helper.shortcutError {
                                Text(shortcutError)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }

                            Divider()

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("App Triggers")
                                        .font(.system(size: 13, weight: .medium))
                                    Spacer()
                                    Menu {
                                        if helper.installedApps.isEmpty {
                                            Text("No apps found")
                                        } else {
                                            ForEach(helper.installedApps) { app in
                                                let alreadyAdded = model.editingModeDraft?.appTriggers.contains(where: { $0.bundleID == app.bundleID }) ?? false
                                                Button(app.appName) {
                                                    if !alreadyAdded {
                                                        model.editingModeDraft?.appTriggers.append(app)
                                                    }
                                                }
                                                .disabled(alreadyAdded)
                                            }
                                        }
                                    } label: {
                                        Text("+ Add App")
                                            .font(.caption.weight(.medium))
                                    }
                                    .fixedSize()
                                }

                                let triggers = model.editingModeDraft?.appTriggers ?? []
                                if triggers.isEmpty {
                                    Text("Automatically activates this mode when a selected app is in focus.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    FlowAppTagsView(triggers: triggers) { removed in
                                        model.editingModeDraft?.appTriggers.removeAll { $0.bundleID == removed.bundleID }
                                    }
                                }
                            }
                        }
                    }

                    // Output mode
                    modeCard("Output") {
                        HStack {
                            Text("Output mode")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Picker("Output mode", selection: draftBinding.outputMode) {
                                ForEach(ModeOutputMode.allCases) { option in
                                    Text(option.displayName).tag(option)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 220)
                        }
                    }

                    // Dictation & Fallback Models (Manual Selection)
                    modeCard("Dictation") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Dictation Model")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                Picker("Dictation Model", selection: draftBinding.dictationModel) {
                                    dictationModelMenuOptions(includeNone: false)
                                }
                                .labelsHidden()
                                .frame(width: 240)
                            }

                            Divider()

                            HStack {
                                Text("Fallback Dictation Model")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                let primaryChoice = draftBinding.dictationModel.wrappedValue
                                let fallbackLocal = model.eligibleFallbackLocalSpecs(for: primaryChoice)
                                let fallbackCloud = model.eligibleFallbackCloudModels(for: primaryChoice)
                                let hasFallbackOptions = !fallbackLocal.isEmpty || !fallbackCloud.isEmpty
                                Picker("Fallback Dictation Model", selection: Binding<DictationModelChoice>(
                                    get: {
                                        guard let stored = model.editingModeDraft?.fallbackDictationModel,
                                              model.isFallbackChoiceEligible(stored, primaryChoice: primaryChoice) else {
                                            return .auto
                                        }
                                        return stored
                                    },
                                    set: { newVal in
                                        model.editingModeDraft?.fallbackDictationModel = (newVal == .auto) ? nil : newVal
                                    }
                                )) {
                                    fallbackModelMenuOptions(localSpecs: fallbackLocal, cloudModels: fallbackCloud)
                                }
                                .labelsHidden()
                                .frame(width: 240)
                                .disabled(!hasFallbackOptions)
                            }

                            let primaryChoice = draftBinding.dictationModel.wrappedValue
                            let hasFallbackOptions = !model.eligibleFallbackLocalSpecs(for: primaryChoice).isEmpty
                                || !model.eligibleFallbackCloudModels(for: primaryChoice).isEmpty
                            Text(
                                hasFallbackOptions
                                    ? "Fallback Dictation Model transcribes the recording using another already-downloaded or cloud model when the primary model fails."
                                    : "Download more than one local model (or connect a cloud provider) to enable fallback. Models are never auto-downloaded for fallback."
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }

                    // AI Processing Text Model (Manual Selection)
                    modeCard("AI Processing") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Text Model")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                Picker("Text Model", selection: draftBinding.textModel) {
                                    textModelMenuOptions()
                                }
                                .labelsHidden()
                                .frame(width: 240)
                            }

                            if let info = model.connectedCloudTextProviders.first {
                                HStack(spacing: 8) {
                                    TextField(
                                        "Or enter any \(info.provider.displayName) model ID",
                                        text: $helper.customTextModelInput
                                    )
                                    .textFieldStyle(.roundedBorder)
                                    Button("Use") {
                                        let trimmed = helper.customTextModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                        guard !trimmed.isEmpty else { return }
                                        model.editingModeDraft?.textModel = .cloud(provider: info.provider, model: trimmed)
                                        helper.customTextModelInput = ""
                                    }
                                    .disabled(helper.customTextModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                                .font(.caption)
                            }
                        }
                    }

                    // Context Management
                    modeCard("Context Management") {
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle("Include active window contents", isOn: draftBinding.contextSettings.includeActiveWindowContents)
                            Divider()
                            Toggle("Include Clipboard", isOn: draftBinding.contextSettings.includeClipboard)
                            Divider()
                            Toggle("Include active app name", isOn: draftBinding.contextSettings.includeActiveAppName)
                            Divider()
                            Toggle("Include cursor context", isOn: draftBinding.contextSettings.includeCursorContext)
                            Divider()
                            Toggle("Active browser URL", isOn: draftBinding.contextSettings.includeActiveBrowserURL)
                        }
                        .font(.system(size: 13))
                    }
                    Text("JustSpeak sends enabled context only with your request and never in password managers or secure fields.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, -10)

                    // Text Handling
                    modeCard("Text Handling") {
                        VStack(alignment: .leading, spacing: 10) {
                            smartPickerRow("Smart Spacing", selection: draftBinding.textHandling.smartSpacing)
                            Divider()
                            smartPickerRow("Smart Capitalization", selection: draftBinding.textHandling.smartCapitalization)
                            Divider()
                            smartPickerRow("Smart Paragraphs", selection: draftBinding.textHandling.smartParagraphs)
                            Divider()
                            smartPickerRow("Cleanup Model", selection: draftBinding.textHandling.cleanupMode)
                        }
                    }

                    if let error = model.modeEditorError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                if let draft = model.editingModeDraft, !draft.isDefault, !model.editingModeIsNew {
                    Button("Delete Mode", role: .destructive) {
                        helper.stopRecording()
                        model.deleteMode(draft)
                        model.cancelEditingMode()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                }
                Spacer()
                Button("Cancel") {
                    helper.stopRecording()
                    model.cancelEditingMode()
                }
                Button("Save Mode") {
                    helper.stopRecording()
                    model.saveModeDraft()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 540, height: 640)
        .onAppear {
            helper.loadApps(from: model)
        }
        .onDisappear {
            helper.stopRecording()
        }
    }

    private func assignShortcut(_ trigger: HotkeyTrigger) {
        let draftID = model.editingModeDraft?.id
        if let conflict = model.hotkeyConflictDescription(for: trigger, excludingModeID: draftID, isCommand: false) {
            helper.shortcutError = conflict
        } else {
            helper.shortcutError = nil
            model.editingModeDraft?.shortcut = trigger
        }
    }

    @ViewBuilder
    private func modeCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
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

    private func smartPickerRow(_ title: String, selection: Binding<SmartSetting>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
            Spacer()
            Picker(title, selection: selection) {
                ForEach(SmartSetting.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .labelsHidden()
            .frame(width: 120)
        }
    }

    @ViewBuilder
    private func fallbackModelMenuOptions(
        localSpecs: [LocalModelSpec],
        cloudModels: [(provider: APIProviderKind, model: String)]
    ) -> some View {
        Text("No Fallback Model").tag(DictationModelChoice.auto)

        if !localSpecs.isEmpty {
            Section("Downloaded Local Models") {
                ForEach(localSpecs) { spec in
                    Text("\(spec.name) (\(spec.sizeLabel))")
                        .tag(DictationModelChoice.local(modelID: spec.id))
                }
            }
        }

        if !cloudModels.isEmpty {
            Section("Connected Cloud Models") {
                ForEach(Array(cloudModels.enumerated()), id: \.offset) { _, entry in
                    Text("\(entry.provider.displayName) · \(entry.model)")
                        .tag(DictationModelChoice.cloud(provider: entry.provider, model: entry.model))
                }
            }
        }
    }

    @ViewBuilder
    private func dictationModelMenuOptions(includeNone: Bool) -> some View {
        Text(includeNone ? "No Fallback Model" : "Default / Auto").tag(DictationModelChoice.auto)

        let allSpecs = model.allLocalCatalogSpecs
        let downloaded = allSpecs.filter {
            model.downloadedLocalModelIDs.contains($0.id) || $0.backend.isBuiltIn
        }
        let notDownloaded = allSpecs.filter {
            !model.downloadedLocalModelIDs.contains($0.id) && !$0.backend.isBuiltIn
        }

        if !downloaded.isEmpty {
            Section("Local Models (Ready)") {
                ForEach(downloaded) { spec in
                    Text("\(spec.name) (\(spec.sizeLabel))")
                        .tag(DictationModelChoice.local(modelID: spec.id))
                }
            }
        }

        if !notDownloaded.isEmpty {
            Section("Local Models (Not Downloaded)") {
                ForEach(notDownloaded) { spec in
                    Text("\(spec.name) (\(spec.sizeLabel))")
                        .tag(DictationModelChoice.local(modelID: spec.id))
                }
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

    @ViewBuilder
    private func textModelMenuOptions() -> some View {
        Text("Default").tag(TextModelChoice.default)
        Text("Off (Rules only)").tag(TextModelChoice.off)
        Text(FoundationModelsChatClient.isAvailable ? "Apple On-Device AI" : "Apple On-Device AI (Unavailable)")
            .tag(TextModelChoice.onDevice)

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
                                .tag(TextModelChoice.cloud(provider: info.provider, model: modelID))
                        }
                    }
                }
            }
        }
    }
}

private struct FlowAppTagsView: View {
    let triggers: [ModeAppTrigger]
    let onRemove: (ModeAppTrigger) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(triggers) { trigger in
                HStack(spacing: 6) {
                    Text(trigger.appName)
                        .font(.caption.weight(.medium))
                    Text("(\(trigger.bundleID))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove") {
                        onRemove(trigger)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2)
                    .foregroundStyle(.red)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }
        }
    }
}
