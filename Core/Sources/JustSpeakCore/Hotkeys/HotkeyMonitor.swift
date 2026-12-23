import AppKit
import Foundation

public enum HotkeyMode: String, Codable, Sendable {
    case dictation
    case command
}

public enum HotkeyEvent: Equatable, Sendable {
    case down(HotkeyMode)
    case up(HotkeyMode)
    case cancel(HotkeyMode)
    case downMode(UUID)
    case upMode(UUID)
    case cancelMode(UUID)
}

public enum HotkeyKeyCodes {
    public static let rightOption: UInt16 = 61
    public static let rightCommand: UInt16 = 54
    public static let leftOption: UInt16 = 58
    public static let leftCommand: UInt16 = 55
    public static let rightControl: UInt16 = 62
    public static let leftControl: UInt16 = 59
    public static let rightShift: UInt16 = 60
    public static let function: UInt16 = 63

    public static let deviceRightOptionMask: UInt = 0x40
    public static let deviceRightCommandMask: UInt = 0x100000
    public static let deviceLeftOptionMask: UInt = 0x20
    public static let deviceLeftCommandMask: UInt = 0x08
    public static let deviceRightControlMask: UInt = 0x2000
    public static let deviceLeftControlMask: UInt = 0x01
    public static let deviceRightShiftMask: UInt = 0x04
    public static let functionMask: UInt = UInt(NSEvent.ModifierFlags.function.rawValue)
}

/// Configurable hold-to-talk trigger: either a single modifier key (recommended) or a key+modifier combo.
public struct HotkeyTrigger: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case modifier
        case keyCombo
    }

    public static let comboModifierMask: UInt = UInt(
        NSEvent.ModifierFlags.command.rawValue
            | NSEvent.ModifierFlags.option.rawValue
            | NSEvent.ModifierFlags.control.rawValue
            | NSEvent.ModifierFlags.shift.rawValue
    )

    public var kind: Kind
    public var keyCode: UInt16
    public var modifierMask: UInt
    public var displayName: String

    public init(kind: Kind, keyCode: UInt16, modifierMask: UInt, displayName: String) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifierMask = modifierMask
        self.displayName = displayName
    }

    public static let rightOption = HotkeyTrigger(
        kind: .modifier,
        keyCode: HotkeyKeyCodes.rightOption,
        modifierMask: HotkeyKeyCodes.deviceRightOptionMask,
        displayName: "Right Option"
    )
    public static let rightCommand = HotkeyTrigger(
        kind: .modifier,
        keyCode: HotkeyKeyCodes.rightCommand,
        modifierMask: HotkeyKeyCodes.deviceRightCommandMask,
        displayName: "Right Command"
    )
    public static let leftOption = HotkeyTrigger(
        kind: .modifier,
        keyCode: HotkeyKeyCodes.leftOption,
        modifierMask: HotkeyKeyCodes.deviceLeftOptionMask,
        displayName: "Left Option"
    )
    public static let leftCommand = HotkeyTrigger(
        kind: .modifier,
        keyCode: HotkeyKeyCodes.leftCommand,
        modifierMask: HotkeyKeyCodes.deviceLeftCommandMask,
        displayName: "Left Command"
    )
    public static let rightControl = HotkeyTrigger(
        kind: .modifier,
        keyCode: HotkeyKeyCodes.rightControl,
        modifierMask: HotkeyKeyCodes.deviceRightControlMask,
        displayName: "Right Control"
    )
    public static let leftControl = HotkeyTrigger(
        kind: .modifier,
        keyCode: HotkeyKeyCodes.leftControl,
        modifierMask: HotkeyKeyCodes.deviceLeftControlMask,
        displayName: "Left Control"
    )
    public static let rightShift = HotkeyTrigger(
        kind: .modifier,
        keyCode: HotkeyKeyCodes.rightShift,
        modifierMask: HotkeyKeyCodes.deviceRightShiftMask,
        displayName: "Right Shift"
    )
    public static let function = HotkeyTrigger(
        kind: .modifier,
        keyCode: HotkeyKeyCodes.function,
        modifierMask: HotkeyKeyCodes.functionMask,
        displayName: "Fn / Globe"
    )

    public static let presets: [HotkeyTrigger] = [
        .rightOption,
        .rightCommand,
        .leftOption,
        .leftCommand,
        .rightControl,
        .leftControl,
        .rightShift,
        .function,
    ]

    public static func keyCombo(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, keyLabel: String) -> HotkeyTrigger {
        let mask = UInt(modifiers.rawValue) & comboModifierMask
        let label = formatCombo(modifiers: NSEvent.ModifierFlags(rawValue: mask), keyLabel: keyLabel)
        return HotkeyTrigger(kind: .keyCombo, keyCode: keyCode, modifierMask: mask, displayName: label)
    }

    public static func formatCombo(modifiers: NSEvent.ModifierFlags, keyLabel: String) -> String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        parts.append(keyLabel)
        return parts.joined()
    }

    public static func keyLabel(for keyCode: UInt16, charactersIgnoringModifiers: String?) -> String {
        switch keyCode {
        case 49: return "Space"
        case 36: return "Return"
        case 48: return "Tab"
        case 51: return "Delete"
        case 53: return "Esc"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default:
            let cleaned = (charactersIgnoringModifiers ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            return cleaned.isEmpty ? "Key \(keyCode)" : cleaned
        }
    }
}

/// Pure state machine for hold-to-talk triggers (dictation/modes and commands).
/// Pressing another key while a trigger is held cancels that utterance until the trigger is released.
public struct HotkeyStateMachine: Sendable {
    public var dictationTrigger: HotkeyTrigger
    public var commandTrigger: HotkeyTrigger?
    public var modeTriggers: [(id: UUID, trigger: HotkeyTrigger)]

    private enum ActiveTarget {
        case fixed(HotkeyMode)
        case mode(UUID)
    }

    private var activeTarget: ActiveTarget?
    private var activeTrigger: HotkeyTrigger?
    private var suppressed = false

    public init(
        dictationTrigger: HotkeyTrigger = .rightOption,
        commandTrigger: HotkeyTrigger? = .rightCommand,
        modeTriggers: [(id: UUID, trigger: HotkeyTrigger)] = []
    ) {
        self.dictationTrigger = dictationTrigger
        self.commandTrigger = commandTrigger
        self.modeTriggers = modeTriggers
    }

    public var isActive: Bool { activeTarget != nil }

    public mutating func updateTriggers(
        dictation: HotkeyTrigger,
        command: HotkeyTrigger?,
        modeTriggers: [(id: UUID, trigger: HotkeyTrigger)] = []
    ) {
        dictationTrigger = dictation
        commandTrigger = command
        self.modeTriggers = modeTriggers
        if activeTarget != nil {
            activeTarget = nil
            activeTrigger = nil
            suppressed = false
        }
    }

    private func allCandidates() -> [(ActiveTarget, HotkeyTrigger)] {
        var list: [(ActiveTarget, HotkeyTrigger)] = modeTriggers.map { (.mode($0.id), $0.trigger) }
        if modeTriggers.isEmpty {
            list.append((.fixed(.dictation), dictationTrigger))
        }
        if let commandTrigger {
            list.append((.fixed(.command), commandTrigger))
        }
        return list
    }

    public mutating func handleFlagsChanged(keyCode: UInt16, rawFlags: UInt) -> HotkeyEvent? {
        if let target = activeTarget, let activeTrigger {
            switch activeTrigger.kind {
            case .modifier:
                guard keyCode == activeTrigger.keyCode else { return nil }
                let pressed = (rawFlags & activeTrigger.modifierMask) != 0
                guard !pressed else { return nil }
                return finishActive(target: target)

            case .keyCombo:
                let comboFlags = rawFlags & HotkeyTrigger.comboModifierMask
                guard (comboFlags & activeTrigger.modifierMask) != activeTrigger.modifierMask else {
                    return nil
                }
                return finishActive(target: target)
            }
        }

        // Prefer custom/mode triggers and commands on modifier press.
        for (target, trigger) in allCandidates() where trigger.kind == .modifier && trigger.keyCode == keyCode {
            if (rawFlags & trigger.modifierMask) != 0 {
                activeTarget = target
                activeTrigger = trigger
                suppressed = false
                switch target {
                case .fixed(let mode):
                    Log.app.info("Hotkey down: \(mode.rawValue, privacy: .public) (\(trigger.displayName, privacy: .public))")
                    return .down(mode)
                case .mode(let id):
                    Log.app.info("Mode hotkey down: \(id.uuidString, privacy: .public) (\(trigger.displayName, privacy: .public))")
                    return .downMode(id)
                }
            }
        }
        return nil
    }

    public mutating func handleKeyDown(keyCode: UInt16 = 0, rawFlags: UInt = 0, isRepeat: Bool = false) -> HotkeyEvent? {
        if let target = activeTarget, let activeTrigger {
            if activeTrigger.kind == .keyCombo && keyCode == activeTrigger.keyCode && isRepeat {
                return nil
            }
            guard !suppressed else { return nil }
            suppressed = true
            switch target {
            case .fixed(let mode):
                Log.app.info("Hotkey cancelled by another key: \(mode.rawValue, privacy: .public)")
                return .cancel(mode)
            case .mode(let id):
                Log.app.info("Mode hotkey cancelled by another key: \(id.uuidString, privacy: .public)")
                return .cancelMode(id)
            }
        }

        guard !isRepeat else { return nil }
        let comboFlags = rawFlags & HotkeyTrigger.comboModifierMask
        for (target, trigger) in allCandidates() where trigger.kind == .keyCombo && trigger.keyCode == keyCode {
            if comboFlags == trigger.modifierMask {
                activeTarget = target
                activeTrigger = trigger
                suppressed = false
                switch target {
                case .fixed(let mode):
                    Log.app.info("Hotkey combo down: \(mode.rawValue, privacy: .public) (\(trigger.displayName, privacy: .public))")
                    return .down(mode)
                case .mode(let id):
                    Log.app.info("Mode combo down: \(id.uuidString, privacy: .public) (\(trigger.displayName, privacy: .public))")
                    return .downMode(id)
                }
            }
        }
        return nil
    }

    public mutating func handleKeyUp(keyCode: UInt16) -> HotkeyEvent? {
        guard let target = activeTarget, let activeTrigger, activeTrigger.kind == .keyCombo else { return nil }
        guard keyCode == activeTrigger.keyCode else { return nil }
        return finishActive(target: target)
    }

    private mutating func finishActive(target: ActiveTarget) -> HotkeyEvent? {
        let wasSuppressed = suppressed
        activeTarget = nil
        activeTrigger = nil
        suppressed = false
        switch target {
        case .fixed(let mode):
            Log.app.info("Hotkey up: \(mode.rawValue, privacy: .public)\(wasSuppressed ? " (cancelled)" : "")")
            return wasSuppressed ? nil : .up(mode)
        case .mode(let id):
            Log.app.info("Mode hotkey up: \(id.uuidString, privacy: .public)\(wasSuppressed ? " (cancelled)" : "")")
            return wasSuppressed ? nil : .upMode(id)
        }
    }
}

/// Listens for hold-to-talk keys/combos using global and local NSEvent monitors.
/// Must be used from the main thread.
public final class HotkeyMonitor {
    public var onDown: ((HotkeyMode) -> Void)?
    public var onUp: ((HotkeyMode) -> Void)?
    public var onCancel: ((HotkeyMode) -> Void)?
    public var onModeDown: ((UUID) -> Void)?
    public var onModeUp: ((UUID) -> Void)?
    public var onModeCancel: ((UUID) -> Void)?
    public var onEscape: (() -> Void)?
    public var shouldCancelEscape: (() -> Bool)?
    /// Set true while the Settings shortcut recorder is capturing a new combo.
    public var isPaused = false

    private var stateMachine = HotkeyStateMachine()
    private var globalMonitor: Any?
    private var localMonitor: Any?

    public init() {}

    public var isGlobalMonitorInstalled: Bool { globalMonitor != nil }

    public func updateTriggers(
        dictation: HotkeyTrigger,
        command: HotkeyTrigger?,
        modeTriggers: [(id: UUID, trigger: HotkeyTrigger)] = []
    ) {
        stateMachine.updateTriggers(dictation: dictation, command: command, modeTriggers: modeTriggers)
    }

    public func start() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            _ = self?.receive(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let handledComboKey = self?.receive(event) ?? false
            return handledComboKey ? nil : event
        }
        Log.app.info("Hotkey monitors installed (global=\(self.globalMonitor != nil, privacy: .public))")
    }

    public func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    /// Returns true when a local key-combo event started/finished an active combo so it isn't typed into UI.
    @discardableResult
    private func receive(_ event: NSEvent) -> Bool {
        guard !isPaused else { return false }
        if event.type == .keyDown, event.keyCode == 53, shouldCancelEscape?() == true {
            onEscape?()
            return true
        }
        let hotkeyEvent: HotkeyEvent?
        switch event.type {
        case .flagsChanged:
            hotkeyEvent = stateMachine.handleFlagsChanged(
                keyCode: event.keyCode,
                rawFlags: UInt(event.modifierFlags.rawValue)
            )
        case .keyDown:
            hotkeyEvent = stateMachine.handleKeyDown(
                keyCode: event.keyCode,
                rawFlags: UInt(event.modifierFlags.rawValue),
                isRepeat: event.isARepeat
            )
        case .keyUp:
            hotkeyEvent = stateMachine.handleKeyUp(keyCode: event.keyCode)
        default:
            hotkeyEvent = nil
        }
        guard let hotkeyEvent else { return false }
        switch hotkeyEvent {
        case .down(let mode): onDown?(mode)
        case .up(let mode): onUp?(mode)
        case .cancel(let mode): onCancel?(mode)
        case .downMode(let id): onModeDown?(id)
        case .upMode(let id): onModeUp?(id)
        case .cancelMode(let id): onModeCancel?(id)
        }
        if event.type == .keyDown || event.type == .keyUp {
            return true
        }
        return false
    }
}
