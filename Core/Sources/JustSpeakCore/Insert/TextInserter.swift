import AppKit
import Carbon
import CoreGraphics
import Foundation

public enum InsertionError: Error, LocalizedError, Equatable, Sendable {
    case emptyText
    case secureInput
    case accessibilityRequired
    case appChanged(String)
    case sensitiveApp
    case eventCreationFailed
    case clipboardWriteFailed

    public var errorDescription: String? {
        switch self {
        case .emptyText:
            return "There is no text to insert."
        case .secureInput:
            return "Secure keyboard entry is active, so JustSpeak won't type or paste."
        case .accessibilityRequired:
            return "Allow JustSpeak in System Settings › Privacy & Security › Accessibility to paste text."
        case .appChanged(let message):
            return message
        case .sensitiveApp:
            return "JustSpeak won't paste into a password manager or banking app."
        case .eventCreationFailed:
            return "Couldn't create the paste keystroke."
        case .clipboardWriteFailed:
            return "Couldn't write to the clipboard."
        }
    }
}

public struct InsertionOutcome: Equatable, Sendable {
    public let method: InsertionMethod
    public let landedAt: Date
    public let insertMs: Double
    public let clipboardRestored: Bool
    public let didFallbackToTyping: Bool

    public init(method: InsertionMethod, landedAt: Date, insertMs: Double, clipboardRestored: Bool, didFallbackToTyping: Bool = false) {
        self.method = method
        self.landedAt = landedAt
        self.insertMs = insertMs
        self.clipboardRestored = clipboardRestored
        self.didFallbackToTyping = didFallbackToTyping
    }
}

/// Pure rules for clipboard restoration. Text is only restored when the user has granted the app
/// "Always Allow" pasteboard access, the pasteboard wasn't changed since we wrote it, and the target
/// app is still frontmost.
public enum ClipboardPolicy {
    public static func shouldSnapshot(_ behavior: NSPasteboard.AccessBehavior) -> Bool {
        behavior == .alwaysAllow
    }

    public static func shouldRestore(
        behavior: NSPasteboard.AccessBehavior,
        changeCountUnchanged: Bool,
        sameAppStillFrontmost: Bool
    ) -> Bool {
        behavior == .alwaysAllow && changeCountUnchanged && sameAppStillFrontmost
    }
}

/// Inserts text by pasting with a transient clipboard marker (default) or by typing Unicode keystrokes.
/// Refuses secure input, sensitive apps, missing Accessibility permission, and frontmost-app changes.
@MainActor
public final class TextInserter {
    public static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    public static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")

    /// Time given to the target app to read the pasteboard before we restore the old contents in the background.
    public var pasteSettleMilliseconds: UInt64 = 180
    /// Delay between typing chunks; small enough to stay fast, large enough for most apps.
    public var typingDelayMilliseconds: UInt64 = 6
    private var pendingRestoreTask: Task<Void, Never>?

    public init() {}

    public static var hasPostEventAccess: Bool {
        CGPreflightPostEventAccess()
    }

    public func insert(
        text: String,
        expectedBundleID: String?,
        expectedAppName: String? = nil,
        method: InsertionMethod
    ) async throws -> InsertionOutcome {
        pendingRestoreTask?.cancel()
        pendingRestoreTask = nil

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw InsertionError.emptyText
        }
        try validateTarget(expectedBundleID: expectedBundleID, expectedAppName: expectedAppName)

        let started = Date()
        var didFallbackToTyping = false
        var clipboardRestored = false
        var landedAt = Date()

        switch method {
        case .paste:
            do {
                let result = try await paste(text: text, expectedBundleID: expectedBundleID)
                landedAt = result.landedAt
                clipboardRestored = result.clipboardRestored
            } catch InsertionError.eventCreationFailed {
                // If the synthetic paste keystroke could not be created, typing still gets the text in.
                didFallbackToTyping = true
                landedAt = try await typeText(text, expectedBundleID: expectedBundleID)
            }
        case .type:
            landedAt = try await typeText(text, expectedBundleID: expectedBundleID)
        }

        let duration = Date().timeIntervalSince(started) * 1000
        return InsertionOutcome(
            method: method,
            landedAt: landedAt,
            insertMs: duration,
            clipboardRestored: clipboardRestored,
            didFallbackToTyping: didFallbackToTyping
        )
    }

    /// Writes text to the general pasteboard with the transient marker, so clipboard managers skip it.
    public static func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: transientType)
        item.setString("JustSpeak", forType: sourceType)
        pasteboard.writeObjects([item])
    }

    // MARK: Validation

    private func validateTarget(expectedBundleID: String?, expectedAppName: String?) throws {
        if SecureInputState.isEnabled() {
            throw InsertionError.secureInput
        }
        guard Self.hasPostEventAccess else {
            throw InsertionError.accessibilityRequired
        }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let frontBundle = frontmost?.bundleIdentifier
        let frontName = frontmost?.localizedName ?? ""
        if ContextSafety.isSensitiveApp(bundleID: frontBundle, appName: frontName) {
            throw InsertionError.sensitiveApp
        }
        if let expectedBundleID {
            guard frontBundle == expectedBundleID else {
                throw InsertionError.appChanged("The active app changed while JustSpeak was working, so the text wasn't inserted.")
            }
        } else if let expectedAppName, !expectedAppName.isEmpty, frontName != expectedAppName {
            throw InsertionError.appChanged("The active app changed while JustSpeak was working, so the text wasn't inserted.")
        }
    }

    // MARK: Paste

    private struct PasteResult {
        let landedAt: Date
        let clipboardRestored: Bool
    }

    private func paste(text: String, expectedBundleID: String?) async throws -> PasteResult {
        let pasteboard = NSPasteboard.general
        let behavior = pasteboard.accessBehavior
        let shouldSnapshot = ClipboardPolicy.shouldSnapshot(behavior)
        let snapshot = shouldSnapshot ? Self.snapshot(of: pasteboard) : []

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: Self.transientType)
        item.setString("JustSpeak", forType: Self.sourceType)
        guard pasteboard.writeObjects([item]) else {
            throw InsertionError.clipboardWriteFailed
        }
        let writtenChangeCount = pasteboard.changeCount

        guard let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else {
            throw InsertionError.eventCreationFailed
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        let landedAt = Date()

        guard shouldSnapshot else {
            return PasteResult(landedAt: landedAt, clipboardRestored: false)
        }

        let settleMs = pasteSettleMilliseconds
        if settleMs == 0 {
            let restored = Self.restoreClipboardIfSafe(
                snapshot: snapshot,
                behavior: behavior,
                expectedBundleID: expectedBundleID,
                writtenChangeCount: writtenChangeCount
            )
            return PasteResult(landedAt: landedAt, clipboardRestored: restored)
        }

        // Wait asynchronously off the critical path so the HUD/UI finishes immediately after ⌘V
        // while still giving target apps time to read the pasted text before restoring.
        pendingRestoreTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: settleMs * 1_000_000)
            guard !Task.isCancelled else { return }
            _ = Self.restoreClipboardIfSafe(
                snapshot: snapshot,
                behavior: behavior,
                expectedBundleID: expectedBundleID,
                writtenChangeCount: writtenChangeCount
            )
        }
        return PasteResult(landedAt: landedAt, clipboardRestored: false)
    }

    @discardableResult
    private static func restoreClipboardIfSafe(
        snapshot: [[NSPasteboard.PasteboardType: Data]],
        behavior: NSPasteboard.AccessBehavior,
        expectedBundleID: String?,
        writtenChangeCount: Int
    ) -> Bool {
        let pasteboard = NSPasteboard.general
        let sameApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == expectedBundleID
        let unchanged = pasteboard.changeCount == writtenChangeCount
        guard ClipboardPolicy.shouldRestore(behavior: behavior, changeCountUnchanged: unchanged, sameAppStillFrontmost: sameApp) else {
            return false
        }
        // Only restore when the user granted Always Allow and nobody else wrote to the pasteboard.
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return true }
        let items: [NSPasteboardItem] = snapshot.map { stored in
            let restoredItem = NSPasteboardItem()
            for (type, data) in stored {
                restoredItem.setData(data, forType: type)
            }
            return restoredItem
        }
        return pasteboard.writeObjects(items)
    }

    private static func snapshot(of pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            var stored: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    stored[type] = data
                }
            }
            return stored
        }
    }

    // MARK: Typing

    private func typeText(_ text: String, expectedBundleID: String?) async throws -> Date {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            throw InsertionError.eventCreationFailed
        }
        var landedAt = Date()
        let lines = text.components(separatedBy: "\n")

        for (lineIndex, line) in lines.enumerated() {
            if !line.isEmpty {
                let units = Array(line.utf16)
                var offset = 0
                while offset < units.count {
                    if SecureInputState.isEnabled() { throw InsertionError.secureInput }
                    if let expectedBundleID, NSWorkspace.shared.frontmostApplication?.bundleIdentifier != expectedBundleID {
                        throw InsertionError.appChanged("The active app changed while JustSpeak was typing.")
                    }
                    var end = min(offset + 16, units.count)
                    // Never split a UTF-16 surrogate pair.
                    if end < units.count, end - 1 > offset, UTF16.isLeadSurrogate(units[end - 1]) {
                        end -= 1
                    }
                    let chunk = Array(units[offset..<end])
                    guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                          let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                        throw InsertionError.eventCreationFailed
                    }
                    keyDown.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    keyUp.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    keyDown.post(tap: .cghidEventTap)
                    keyUp.post(tap: .cghidEventTap)
                    landedAt = Date()
                    offset = end
                    if typingDelayMilliseconds > 0 {
                        try? await Task.sleep(nanoseconds: typingDelayMilliseconds * 1_000_000)
                    }
                }
            }

            if lineIndex < lines.count - 1 {
                if SecureInputState.isEnabled() { throw InsertionError.secureInput }
                guard let returnDown = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true),
                      let returnUp = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false) else {
                    throw InsertionError.eventCreationFailed
                }
                returnDown.post(tap: .cghidEventTap)
                returnUp.post(tap: .cghidEventTap)
                landedAt = Date()
                if typingDelayMilliseconds > 0 {
                    try? await Task.sleep(nanoseconds: typingDelayMilliseconds * 1_000_000)
                }
            }
        }
        return landedAt
    }
}
