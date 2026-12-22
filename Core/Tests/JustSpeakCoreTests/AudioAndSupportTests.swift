import AppKit
import Carbon
import Foundation
import Testing
@testable import JustSpeakCore

// MARK: - Audio helpers

private func sineWave(
    duration: Double,
    amplitude: Float,
    frequency: Double = 220,
    sampleRate: Double = 16_000
) -> [Float] {
    let count = Int(duration * sampleRate)
    return (0..<count).map { index in
        Float(sin(2.0 * Double.pi * frequency * Double(index) / sampleRate)) * amplitude
    }
}

@Suite("WAV and audio math")
struct AudioFileTests {
    @Test func wavRoundTripPreservesSamples() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("justspeak-wav-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("tone.wav")

        let samples = sineWave(duration: 0.1, amplitude: 0.5)
        try WAVFile.write(samples: samples, to: url)

        let data = try Data(contentsOf: url)
        #expect(String(data: data.prefix(4), encoding: .ascii) == "RIFF")
        #expect(String(data: data.dropFirst(8).prefix(4), encoding: .ascii) == "WAVE")

        let readBack = try WAVFile.readSamples(from: url)
        #expect(readBack.count == samples.count)
        let maxDifference = zip(samples, readBack).map { abs($0 - $1) }.max() ?? 1
        #expect(maxDifference < 0.001)
    }

    @Test func readingInvalidOrEmptyAudioThrows() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("justspeak-wav-bad-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let missing = directory.appendingPathComponent("missing.wav")
        #expect(throws: (any Error).self) { _ = try WAVFile.readSamples(from: missing) }

        let garbage = directory.appendingPathComponent("garbage.wav")
        try Data("this is not audio".utf8).write(to: garbage)
        #expect(throws: (any Error).self) { _ = try WAVFile.readSamples(from: garbage) }

        let empty = directory.appendingPathComponent("empty.wav")
        try WAVFile.write(samples: [], to: empty)
        #expect(throws: (any Error).self) { _ = try WAVFile.readSamples(from: empty) }
    }

    @Test func audioMathBasics() {
        #expect(AudioMath.rms([0.5, -0.5, 0.5, -0.5]) == 0.5)
        #expect(AudioMath.rms([Float]()) == 0)
        #expect(AudioMath.peak([0.1, -0.7, 0.4]) == 0.7)
        #expect(AudioMath.peak([Float]()) == 0)

        let pcm = AudioMath.pcm16LE(from: [0, 1.0, -1.0, 10.0])
        #expect(pcm.count == 8)
        let values: [Int16] = pcm.withUnsafeBytes { raw in
            let buffer = raw.bindMemory(to: Int16.self)
            return Array(buffer).map { Int16(littleEndian: $0) }
        }
        #expect(values[0] == 0)
        #expect(values[1] == 32767)
        #expect(values[2] == -32767)
        #expect(values[3] == 32767) // clamped
    }

    @Test func energyVADDistinguishesSpeechFromSilenceAndNoise() async {
        let quietPrefix = sineWave(duration: 0.2, amplitude: 0.0002)
        let speech = sineWave(duration: 0.6, amplitude: 0.2)
        let quietSuffix = sineWave(duration: 0.4, amplitude: 0.0002)
        let voiced = quietPrefix + speech + quietSuffix
        #expect(EnergyVAD.detect(voiced))
        #expect(await EnergyVAD().hasSpeech(voiced))

        let silence = [Float](repeating: 0, count: 16_000)
        #expect(!EnergyVAD.detect(silence))

        // Steady low-level noise has no clear speech region relative to its own noise floor.
        let steadyNoise = sineWave(duration: 1.0, amplitude: 0.02)
        #expect(!EnergyVAD.detect(steadyNoise))

        // Too short to be speech, even if loud.
        let blip = sineWave(duration: 0.1, amplitude: 0.3)
        #expect(!EnergyVAD.detect(blip))

        // Empty input never crashes.
        #expect(!EnergyVAD.detect([]))
    }

    @Test func sustainedLoudSignalPassesEnergyGate() {
        // A continuous voiced signal (e.g. a long vowel) should pass.
        #expect(EnergyVAD.detect(sineWave(duration: 1.0, amplitude: 0.2)))
    }
}

// MARK: - Deadlines

@Suite("Deadlines")
struct DeadlineTests {
    @Test func fastOperationCompletes() async {
        let (result, elapsedMs) = await withDeadline(seconds: 1.0) { 42 }
        guard case .completed(let value) = result else {
            Issue.record("Expected completion")
            return
        }
        #expect(value == 42)
        #expect(elapsedMs >= 0)
        #expect(elapsedMs < 500)
    }

    @Test func slowOperationTimesOutWithoutWaitingForIt() async {
        let (result, elapsedMs) = await withDeadline(seconds: 0.08) {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            return "late"
        }
        guard case .timedOut = result else {
            Issue.record("Expected timeout")
            return
        }
        #expect(elapsedMs < 1500)
    }

    @Test func operationIgnoringCancellationStillTimesOut() async {
        // Busy-ish loop that never checks cancellation must not block the caller past the deadline.
        let (result, elapsedMs) = await withDeadline(seconds: 0.05) {
            var total = 0
            for value in 0..<2_000 {
                total &+= value
                if value % 50 == 0 {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
            }
            return total
        }
        guard case .timedOut = result else {
            Issue.record("Expected timeout")
            return
        }
        #expect(elapsedMs < 1500)
    }
}

// MARK: - Hotkeys

@Suite("Hotkey state machine")
struct HotkeyStateMachineTests {
    private let optionDown = HotkeyKeyCodes.deviceRightOptionMask
    private let commandDown = HotkeyKeyCodes.deviceRightCommandMask

    @Test func rightOptionIsDictation() {
        var machine = HotkeyStateMachine()
        #expect(!machine.isActive)
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: optionDown) == .down(.dictation))
        #expect(machine.isActive)
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: 0) == .up(.dictation))
        #expect(!machine.isActive)
    }

    @Test func rightCommandIsCommandMode() {
        var machine = HotkeyStateMachine()
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightCommand, rawFlags: commandDown) == .down(.command))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightCommand, rawFlags: 0) == .up(.command))
    }

    @Test func unrelatedKeysAndModifiersAreIgnored() {
        var machine = HotkeyStateMachine()
        #expect(machine.handleFlagsChanged(keyCode: 58, rawFlags: optionDown) == nil) // left option keyCode
        #expect(machine.handleFlagsChanged(keyCode: 55, rawFlags: commandDown) == nil) // left command keyCode
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: 0) == nil)
        #expect(!machine.isActive)
    }

    @Test func secondModifierDuringHoldIsIgnored() {
        var machine = HotkeyStateMachine()
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: optionDown) == .down(.dictation))
        // Pressing Right Command while already holding Right Option does nothing.
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightCommand, rawFlags: optionDown | commandDown) == nil)
        // Releasing Right Command does nothing.
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightCommand, rawFlags: optionDown) == nil)
        // Releasing Right Option finishes dictation.
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: 0) == .up(.dictation))
    }

    @Test func repeatedDownIsIgnored() {
        var machine = HotkeyStateMachine()
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: optionDown) == .down(.dictation))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: optionDown) == nil)
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: 0) == .up(.dictation))
    }

    @Test func anotherKeyCancelsUntilTriggerIsReleased() {
        var machine = HotkeyStateMachine()
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: optionDown) == .down(.dictation))
        #expect(machine.handleKeyDown() == .cancel(.dictation))
        // Only one cancel per hold.
        #expect(machine.handleKeyDown() == nil)
        // Releasing the trigger after a cancel produces no finish event.
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: 0) == nil)
        #expect(!machine.isActive)
        // The next hold works normally.
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: optionDown) == .down(.dictation))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: 0) == .up(.dictation))
    }

    @Test func keyDownWithoutActiveHoldDoesNothing() {
        var machine = HotkeyStateMachine()
        #expect(machine.handleKeyDown() == nil)
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightCommand, rawFlags: commandDown) == .down(.command))
        #expect(machine.handleKeyDown() == .cancel(.command))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightCommand, rawFlags: 0) == nil)
    }

    @Test func customModifierPresetWorks() {
        var machine = HotkeyStateMachine(dictationTrigger: .leftOption, commandTrigger: .function)
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.leftOption, rawFlags: HotkeyKeyCodes.deviceLeftOptionMask) == .down(.dictation))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.leftOption, rawFlags: 0) == .up(.dictation))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.function, rawFlags: HotkeyKeyCodes.functionMask) == .down(.command))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.function, rawFlags: 0) == .up(.command))
    }

    @Test func customKeyComboHoldReleaseAndCancel() {
        let optionSpace = HotkeyTrigger.keyCombo(keyCode: 49, modifiers: [.option], keyLabel: "Space")
        #expect(optionSpace.displayName == "⌥Space")
        var machine = HotkeyStateMachine(dictationTrigger: optionSpace, commandTrigger: .rightCommand)
        let optionMask = UInt(NSEvent.ModifierFlags.option.rawValue)

        // Pressing Space without Option does nothing.
        #expect(machine.handleKeyDown(keyCode: 49, rawFlags: 0, isRepeat: false) == nil)
        // Pressing Option+Space starts dictation; key repeats are ignored.
        #expect(machine.handleKeyDown(keyCode: 49, rawFlags: optionMask, isRepeat: false) == .down(.dictation))
        #expect(machine.handleKeyDown(keyCode: 49, rawFlags: optionMask, isRepeat: true) == nil)
        #expect(machine.isActive)
        // Releasing Space finishes dictation.
        #expect(machine.handleKeyUp(keyCode: 49) == .up(.dictation))
        #expect(!machine.isActive)

        // Releasing the modifier before Space also finishes dictation.
        #expect(machine.handleKeyDown(keyCode: 49, rawFlags: optionMask, isRepeat: false) == .down(.dictation))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.leftOption, rawFlags: 0) == .up(.dictation))
        #expect(machine.handleKeyUp(keyCode: 49) == nil)

        // Pressing another key cancels until released.
        #expect(machine.handleKeyDown(keyCode: 49, rawFlags: optionMask, isRepeat: false) == .down(.dictation))
        #expect(machine.handleKeyDown(keyCode: 0, rawFlags: optionMask, isRepeat: false) == .cancel(.dictation))
        #expect(machine.handleKeyUp(keyCode: 49) == nil)
        #expect(!machine.isActive)
    }

    @Test func updatingTriggersClearsActiveHold() {
        var machine = HotkeyStateMachine()
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: optionDown) == .down(.dictation))
        #expect(machine.isActive)
        machine.updateTriggers(dictation: .leftControl, command: .rightCommand)
        #expect(!machine.isActive)
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.leftControl, rawFlags: HotkeyKeyCodes.deviceLeftControlMask) == .down(.dictation))
    }

    @Test func multiModeHotkeysFireDistinctModeEvents() {
        let defaultID = DictationMode.defaultModeID
        let banglishID = UUID()
        var machine = HotkeyStateMachine(
            dictationTrigger: .rightOption,
            commandTrigger: nil,
            modeTriggers: [
                (defaultID, .rightOption),
                (banglishID, .rightCommand),
            ]
        )

        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightCommand, rawFlags: commandDown) == .downMode(banglishID))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightCommand, rawFlags: 0) == .upMode(banglishID))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: optionDown) == .downMode(defaultID))
        #expect(machine.handleFlagsChanged(keyCode: HotkeyKeyCodes.rightOption, rawFlags: 0) == .upMode(defaultID))
    }
}

// MARK: - Clipboard, focus, safety

@Suite("Clipboard policy and focus safety")
struct FocusAndClipboardTests {
    @Test func clipboardSnapshotOnlyWithAlwaysAllow() {
        #expect(ClipboardPolicy.shouldSnapshot(.alwaysAllow))
        #expect(!ClipboardPolicy.shouldSnapshot(.default))
        #expect(!ClipboardPolicy.shouldSnapshot(.ask))
        #expect(!ClipboardPolicy.shouldSnapshot(.alwaysDeny))
    }

    @Test func clipboardRestoreRequiresAllConditions() {
        #expect(
            ClipboardPolicy.shouldRestore(behavior: .alwaysAllow, changeCountUnchanged: true, sameAppStillFrontmost: true)
        )
        #expect(
            !ClipboardPolicy.shouldRestore(behavior: .alwaysAllow, changeCountUnchanged: false, sameAppStillFrontmost: true)
        )
        #expect(
            !ClipboardPolicy.shouldRestore(behavior: .alwaysAllow, changeCountUnchanged: true, sameAppStillFrontmost: false)
        )
        #expect(
            !ClipboardPolicy.shouldRestore(behavior: .ask, changeCountUnchanged: true, sameAppStillFrontmost: true)
        )
        #expect(
            !ClipboardPolicy.shouldRestore(behavior: .alwaysDeny, changeCountUnchanged: true, sameAppStillFrontmost: true)
        )
    }

    @Test func transientPasteboardMarkersAreCorrect() {
        #expect(TextInserter.transientType.rawValue == "org.nspasteboard.TransientType")
        #expect(TextInserter.sourceType.rawValue == "org.nspasteboard.source")
    }

    @Test func focusContextBlocksUnsafeTargets() {
        let safe = FocusContext(appName: "Notes", bundleID: "com.apple.Notes")
        #expect(!safe.isBlocked)
        #expect(safe.blockReason == nil)

        let secure = FocusContext(appName: "Safari", bundleID: "com.apple.Safari", secureInputEnabled: true)
        #expect(secure.isBlocked)
        #expect(secure.blockReason?.contains("Secure keyboard entry") == true)

        let sensitive = FocusContext(appName: "1Password 7", bundleID: "com.1password.1password", isSensitiveApp: true)
        #expect(sensitive.isBlocked)
        #expect(sensitive.blockReason?.contains("password managers") == true)

        let field = FocusContext(appName: "Safari", bundleID: "com.apple.Safari", isSecureField: true)
        #expect(field.isBlocked)
        #expect(field.blockReason?.contains("That field is secure") == true)

        let noAccess = FocusContext(appName: "Notes", bundleID: "com.apple.Notes", accessibilityTrusted: false)
        #expect(noAccess.isBlocked)
        #expect(noAccess.blockReason?.contains("Accessibility") == true)
    }

    @Test func appLabelIncludesWindowWhenPresent() {
        let plain = FocusContext(appName: "Notes", bundleID: "com.apple.Notes")
        #expect(plain.appLabel == "Notes")
        let windowed = FocusContext(appName: "Notes", bundleID: "com.apple.Notes", windowTitle: "Groceries")
        #expect(windowed.appLabel == "Notes — Groceries")
        let emptyTitle = FocusContext(appName: "Notes", bundleID: "com.apple.Notes", windowTitle: "")
        #expect(emptyTitle.appLabel == "Notes")
    }

    @Test func sensitiveAppsAreDetectedByBundleOrName() {
        #expect(ContextSafety.isSensitiveApp(bundleID: "com.1password.1password", appName: "1Password"))
        #expect(ContextSafety.isSensitiveApp(bundleID: "com.bitwarden.desktop", appName: "Bitwarden"))
        #expect(ContextSafety.isSensitiveApp(bundleID: "com.apple.Passwords", appName: "Passwords"))
        #expect(ContextSafety.isSensitiveApp(bundleID: "com.apple.Wallet", appName: "Wallet"))
        #expect(ContextSafety.isSensitiveApp(bundleID: "com.chase.mobile", appName: "Chase"))
        #expect(ContextSafety.isSensitiveApp(bundleID: nil, appName: "Bank of America"))
        #expect(ContextSafety.isSensitiveApp(bundleID: "com.example.unknown", appName: "PayPal"))
        #expect(!ContextSafety.isSensitiveApp(bundleID: "com.apple.Notes", appName: "Notes"))
        #expect(!ContextSafety.isSensitiveApp(bundleID: "com.apple.Safari", appName: "Safari"))
        #expect(!ContextSafety.isSensitiveApp(bundleID: "com.tinyspeck.slackmacgap", appName: "Slack"))
    }

    @Test func manualAccessibilityListTargetsChromiumAndElectronApps() {
        #expect(ContextReader.needsManualAccessibility(bundleID: "com.google.Chrome"))
        #expect(ContextReader.needsManualAccessibility(bundleID: "com.microsoft.VSCode"))
        #expect(ContextReader.needsManualAccessibility(bundleID: "com.tinyspeck.slackmacgap"))
        #expect(!ContextReader.needsManualAccessibility(bundleID: "com.apple.Notes"))
        #expect(!ContextReader.needsManualAccessibility(bundleID: nil))
    }

    @Test func secureInputMatchesSystemState() {
        #expect(SecureInputState.isEnabled() == IsSecureEventInputEnabled())
    }

    @Test func focusSafetySnapshotBlocksUnsafeTargets() {
        let safe = FocusSafetySnapshot(appName: "Notes", bundleID: "com.apple.Notes")
        #expect(safe.blockReason == nil)

        let secureField = FocusSafetySnapshot(appName: "Safari", bundleID: "com.apple.Safari", isSecureField: true)
        #expect(secureField.blockReason?.contains("secure") == true)

        let details = ContextReader.captureDetails(from: secureField)
        #expect(details.isBlocked)
        #expect(details.isSecureField)
    }
}
