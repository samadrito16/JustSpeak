import AppKit
import ApplicationServices
import Carbon
import Foundation

/// In-memory snapshot of the app and field where dictation started.
/// Selected text and surrounding text are used only for this utterance and are never saved to history.
public struct FocusContext: Sendable, Equatable {
    public let appName: String
    public let bundleID: String?
    public let windowTitle: String?
    public let selectedText: String?
    public let surroundingText: String?
    public let windowContents: String?
    public let clipboardText: String?
    public let browserURL: String?
    public let developerTerms: [String]
    public let tone: Tone
    public let accessibilityTrusted: Bool
    public let secureInputEnabled: Bool
    public let isSensitiveApp: Bool
    public let isSecureField: Bool

    public init(
        appName: String,
        bundleID: String?,
        windowTitle: String? = nil,
        selectedText: String? = nil,
        surroundingText: String? = nil,
        windowContents: String? = nil,
        clipboardText: String? = nil,
        browserURL: String? = nil,
        developerTerms: [String] = [],
        tone: Tone = .neutral,
        accessibilityTrusted: Bool = true,
        secureInputEnabled: Bool = false,
        isSensitiveApp: Bool = false,
        isSecureField: Bool = false
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.selectedText = selectedText
        self.surroundingText = surroundingText
        self.windowContents = windowContents
        self.clipboardText = clipboardText
        self.browserURL = browserURL
        self.developerTerms = developerTerms
        self.tone = tone
        self.accessibilityTrusted = accessibilityTrusted
        self.secureInputEnabled = secureInputEnabled
        self.isSensitiveApp = isSensitiveApp
        self.isSecureField = isSecureField
    }

    /// True when dictation must not start. Accessibility trust is included because without it we cannot
    /// verify that the focused field is not a password field, and we cannot paste.
    public var isBlocked: Bool {
        secureInputEnabled || isSensitiveApp || isSecureField || !accessibilityTrusted
    }

    public var blockReason: String? {
        if secureInputEnabled {
            return "Secure keyboard entry is active. JustSpeak won't record while a secure field may have focus."
        }
        if isSensitiveApp {
            return "JustSpeak doesn't record in password managers or banking and wallet apps."
        }
        if isSecureField {
            return "That field is secure, so JustSpeak won't record. Click a normal text field first."
        }
        if !accessibilityTrusted {
            return "Allow Accessibility access for JustSpeak in System Settings › Privacy & Security › Accessibility, then try again."
        }
        return nil
    }

    /// Short label suitable for the indicator.
    public var appLabel: String {
        if let windowTitle, !windowTitle.isEmpty {
            return "\(appName) — \(windowTitle)"
        }
        return appName
    }
}

/// Apps that must never have their text read, recorded, or typed into.
public enum ContextSafety {
    private static let sensitiveKeywords: [String] = [
        // Password managers and secrets
        "1password", "bitwarden", "lastpass", "dashlane", "keepass", "enpass", "nordpass",
        "keeper", "proton pass", "protonpass", "strongbox", "roboform", "keychain access", "passwords",
        "password manager", "secrets", "passkeys",
        // Banking, payments, and wallets
        "bank", "banking", "chase", "wells fargo", "capital one", "citi", "citibank", "american express",
        "amex", "paypal", "venmo", "cash app", "wise", "revolut", "monzo", "schwab", "fidelity",
        "robinhood", "coinbase", "binance", "kraken", "metamask", "phantom wallet", "exodus",
        "ledger live", "trezor", "zelle", "wallet", "stripe", "mercury", "brex", "ramp", "sofi",
        "ally bank", "usaa", "navy federal", "discover", "santander", "barclays", "hsbc", "natwest",
    ]

    private static let sensitiveBundleFragments: [String] = [
        "1password", "onepassword", "bitwarden", "lastpass", "dashlane", "keepass", "enpass",
        "nordpass", "keepersecurity", "proton.pass", "strongbox", "roboform", "keychainaccess",
        "com.apple.passwords", "com.apple.wallet", "password",
        "bank", "paypal", "venmo", "cashapp", "square.cash", "wise", "revolut", "monzo",
        "schwab", "fidelity", "robinhood", "coinbase", "binance", "kraken", "metamask", "exodus",
        "ledger", "trezor", "zelle", "stripe", "brex", "sofi", "chase", "amex", "citibank",
        "capitalone", "wellsfargo", "bankofamerica", "usaa", "navyfederal", "ally",
    ]

    public static func isSensitiveApp(bundleID: String?, appName: String) -> Bool {
        let bundle = (bundleID ?? "").lowercased()
        let app = appName.lowercased()
        if !bundle.isEmpty, sensitiveBundleFragments.contains(where: { bundle.contains($0) }) {
            return true
        }
        let normalizedApp = app.replacingOccurrences(of: ".app", with: "")
        return sensitiveKeywords.contains(where: { normalizedApp.contains($0) || app.contains($0) })
    }
}

/// Lightweight pre-flight check captured synchronously on key-down before starting the microphone.
public struct FocusSafetySnapshot: Sendable, Equatable {
    public let appName: String
    public let bundleID: String?
    public let pid: pid_t?
    public let accessibilityTrusted: Bool
    public let secureInputEnabled: Bool
    public let isSensitiveApp: Bool
    public let isSecureField: Bool

    public init(
        appName: String,
        bundleID: String?,
        pid: pid_t? = nil,
        accessibilityTrusted: Bool = true,
        secureInputEnabled: Bool = false,
        isSensitiveApp: Bool = false,
        isSecureField: Bool = false
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.pid = pid
        self.accessibilityTrusted = accessibilityTrusted
        self.secureInputEnabled = secureInputEnabled
        self.isSensitiveApp = isSensitiveApp
        self.isSecureField = isSecureField
    }

    public var blockReason: String? {
        if secureInputEnabled {
            return "Secure keyboard entry is active. JustSpeak won't record while a secure field may have focus."
        }
        if isSensitiveApp {
            return "JustSpeak doesn't record in password managers or banking and wallet apps."
        }
        if isSecureField {
            return "That field is secure, so JustSpeak won't record. Click a normal text field first."
        }
        if !accessibilityTrusted {
            return "Allow Accessibility access for JustSpeak in System Settings › Privacy & Security › Accessibility, then try again."
        }
        return nil
    }
}

/// Reads the foreground app, window title, selection, and nearby text through Accessibility.
/// Fails closed: on missing permission, secure input, sensitive apps, or secure fields it returns a
/// blocked snapshot without reading text. All AX calls use a short messaging timeout.
public enum ContextReader {
    public static let axTimeout: Float = 0.25
    public static let maxSelectedCharacters = 4000
    public static let maxSurroundingCharacters = 1500

    /// Electron and Chromium apps often expose their accessibility tree only after this attribute is set.
    public static let manualAccessibilityBundleIDs: Set<String> = [
        "com.google.chrome", "com.google.chrome.canary", "com.google.chrome.beta", "com.google.chrome.dev",
        "com.microsoft.edgemac", "org.chromium.chromium", "com.brave.browser", "company.thebrowser.browser",
        "ai.perplexity.comet", "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.todesktop.230313mzl4w4u92",
        "com.exafunction.warp", "com.tinyspeck.slackmacgap", "com.hnc.discord", "md.obsidian", "notion.id",
        "com.cursor.cursor", "com.windsurf.windsurf", "com.microsoft.teams2", "com.microsoft.teams",
    ]

    public static func needsManualAccessibility(bundleID: String?) -> Bool {
        guard let bundle = bundleID?.lowercased() else { return false }
        return manualAccessibilityBundleIDs.contains(bundle)
    }

    /// Fast pre-flight safety check so the microphone never starts in password fields or sensitive apps,
    /// without blocking mic startup on potentially slow text-buffer AX reads.
    public static func captureSafetySnapshot() -> FocusSafetySnapshot {
        let front = NSWorkspace.shared.frontmostApplication
        let appName = front?.localizedName ?? "Unknown"
        let bundleID = front?.bundleIdentifier
        let pid = front?.processIdentifier
        let trusted = AXIsProcessTrusted()
        let secureInput = IsSecureEventInputEnabled()
        let sensitive = ContextSafety.isSensitiveApp(bundleID: bundleID, appName: appName)

        var isSecureField = false
        if trusted, !secureInput, !sensitive, let pid {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.08)
            if let focusedRaw = attribute(appElement, kAXFocusedUIElementAttribute) {
                let focused = focusedRaw as! AXUIElement
                AXUIElementSetMessagingTimeout(focused, 0.08)
                let role = (attribute(focused, kAXRoleAttribute) as? String) ?? ""
                let subrole = (attribute(focused, kAXSubroleAttribute) as? String) ?? ""
                isSecureField = subrole == "AXSecureTextField" || role == "AXSecureTextField" || role == "AXSecureTextArea"
            }
        }

        return FocusSafetySnapshot(
            appName: appName,
            bundleID: bundleID,
            pid: pid,
            accessibilityTrusted: trusted,
            secureInputEnabled: secureInput,
            isSensitiveApp: sensitive,
            isSecureField: isSecureField
        )
    }

    /// Reads window title, selection, surrounding text, and optional mode-configured context
    /// off a pre-flight safety snapshot. Never reads text when `safety.blockReason != nil`.
    public static func captureDetails(
        from safety: FocusSafetySnapshot,
        options: ModeContextSettings = ModeContextSettings(),
        includeDeveloperVocabulary: Bool = false
    ) -> FocusContext {
        func base(
            windowTitle: String? = nil,
            selected: String? = nil,
            surrounding: String? = nil,
            windowContents: String? = nil,
            clipboardText: String? = nil,
            browserURL: String? = nil,
            developerTerms: [String] = [],
            secureField: Bool = safety.isSecureField
        ) -> FocusContext {
            let tone = options.includeActiveAppName
                ? Tone.detect(bundleID: safety.bundleID, appName: safety.appName, windowTitle: windowTitle)
                : .neutral
            return FocusContext(
                appName: safety.appName,
                bundleID: safety.bundleID,
                windowTitle: windowTitle,
                selectedText: selected,
                surroundingText: surrounding,
                windowContents: windowContents,
                clipboardText: clipboardText,
                browserURL: browserURL,
                developerTerms: developerTerms,
                tone: tone,
                accessibilityTrusted: safety.accessibilityTrusted,
                secureInputEnabled: safety.secureInputEnabled,
                isSensitiveApp: safety.isSensitiveApp,
                isSecureField: secureField
            )
        }

        guard safety.blockReason == nil, let pid = safety.pid else {
            return base()
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axTimeout)

        if needsManualAccessibility(bundleID: safety.bundleID) {
            AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }

        var windowTitle: String?
        var focusedWindowElement: AXUIElement?
        if let window = attribute(appElement, kAXFocusedWindowAttribute) {
            let element = window as! AXUIElement
            focusedWindowElement = element
            AXUIElementSetMessagingTimeout(element, axTimeout)
            if let title = attribute(element, kAXTitleAttribute) as? String, !title.isEmpty {
                windowTitle = title
            }
        }

        guard let focusedRaw = attribute(appElement, kAXFocusedUIElementAttribute) else {
            return base(windowTitle: windowTitle)
        }
        let focused = focusedRaw as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, axTimeout)

        let role = (attribute(focused, kAXRoleAttribute) as? String) ?? ""
        let subrole = (attribute(focused, kAXSubroleAttribute) as? String) ?? ""
        let isSecureField = subrole == "AXSecureTextField" || role == "AXSecureTextField" || role == "AXSecureTextArea"
        if isSecureField {
            // Do not read selected text, value, clipboard, window, or URL from a secure field.
            return base(windowTitle: windowTitle, secureField: true)
        }

        let developerTerms = includeDeveloperVocabulary && DeveloperVocabulary.supports(bundleID: safety.bundleID)
            ? readDeveloperVocabulary(window: focusedWindowElement, title: windowTitle, focused: focused)
            : []

        var selected: String?
        var surrounding: String?
        if options.includeCursorContext {
            selected = (attribute(focused, kAXSelectedTextAttribute) as? String)
                .map { String($0.prefix(maxSelectedCharacters)) }
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }

            if let value = attribute(focused, kAXValueAttribute) as? String, !value.isEmpty {
                surrounding = surroundingSnippet(of: value, focused: focused, selectedText: selected)
            }
        }

        let windowContents: String? = (options.includeActiveWindowContents && focusedWindowElement != nil)
            ? readWindowContents(focusedWindowElement!)
            : nil

        let browserURL: String? = (options.includeActiveBrowserURL && focusedWindowElement != nil)
            ? readBrowserURL(from: focusedWindowElement!)
            : nil

        let clipboardText: String? = options.includeClipboard
            ? readSafeClipboardText()
            : nil

        return base(
            windowTitle: windowTitle,
            selected: selected,
            surrounding: surrounding,
            windowContents: windowContents,
            clipboardText: clipboardText,
            browserURL: browserURL,
            developerTerms: developerTerms
        )
    }

    private static func readDeveloperVocabulary(window: AXUIElement?, title: String?, focused: AXUIElement) -> [String] {
        guard !Task.isCancelled, !IsSecureEventInputEnabled() else { return [] }
        let deadline = DispatchTime.now() + .milliseconds(160)
        if let window { AXUIElementSetMessagingTimeout(window, 0.025) }
        AXUIElementSetMessagingTimeout(focused, 0.04)
        defer {
            if let window { AXUIElementSetMessagingTimeout(window, axTimeout) }
            AXUIElementSetMessagingTimeout(focused, axTimeout)
        }
        var snippets = title.map { [String($0.prefix(512))] } ?? []
        if let window, let doc = attribute(window, kAXDocumentAttribute) as? String,
           let url = URL(string: doc), url.isFileURL {
            snippets.insert(url.lastPathComponent, at: 0)
        }
        var foundVisibleText = false
        var visibleRange = CFRange()
        if let range = attribute(focused, kAXVisibleCharacterRangeAttribute),
           CFGetTypeID(range) == AXValueGetTypeID(),
           AXValueGetValue(range as! AXValue, .cfRange, &visibleRange),
           visibleRange.location >= 0, visibleRange.length > 0,
           visibleRange.location <= Int.max - visibleRange.length {
            let length = min(3500, visibleRange.length)
            var tail = CFRange(location: visibleRange.location + visibleRange.length - length, length: length)
            var text: CFTypeRef?
            if let boundedRange = AXValueCreate(.cfRange, &tail),
               AXUIElementCopyParameterizedAttributeValue(
                   focused, kAXStringForRangeParameterizedAttribute as CFString, boundedRange, &text
               ) == .success, let text = text as? String {
                snippets.append(String(text.suffix(3500)))
                foundVisibleText = !text.isEmpty
            }
        }
        if !foundVisibleText, DispatchTime.now() < deadline,
           let role = attribute(focused, kAXRoleAttribute) as? String, role == kAXTextAreaRole as String,
           let value = attribute(focused, kAXValueAttribute) as? String {
            snippets.append(String(value.suffix(3500)))
        }
        if DispatchTime.now() < deadline, let window {
            // Walk labels in the focused window only. Never collect values from arbitrary text fields.
            var queue = [window]
            var index = 0
            while index < queue.count, index < 55, DispatchTime.now() < deadline, !Task.isCancelled {
                let node = queue[index]
                index += 1
                AXUIElementSetMessagingTimeout(node, 0.025)
                let role = attribute(node, kAXRoleAttribute) as? String
                let subrole = attribute(node, kAXSubroleAttribute) as? String
                if subrole == "AXSecureTextField" || role == "AXSecureTextField" || role == "AXSecureTextArea" {
                    continue
                }
                if let label = (attribute(node, kAXTitleAttribute) ?? attribute(node, kAXDescriptionAttribute)) as? String {
                    snippets.append(String(label.prefix(256)))
                }
                if role == kAXStaticTextRole as String, let value = attribute(node, kAXValueAttribute) as? String {
                    snippets.append(String(value.prefix(256)))
                }
                if queue.count < 80,
                   let children = (attribute(node, kAXVisibleChildrenAttribute) ?? attribute(node, kAXChildrenAttribute)) as? [AXUIElement] {
                    queue.append(contentsOf: children.prefix(min(24, 80 - queue.count)))
                }
            }
        }
        guard !Task.isCancelled, !IsSecureEventInputEnabled() else { return [] }
        return DeveloperVocabulary.extract(from: snippets)
    }

    public static func capture(options: ModeContextSettings = ModeContextSettings()) -> FocusContext {
        captureDetails(from: captureSafetySnapshot(), options: options)
    }

    private static func readSafeClipboardText() -> String? {
        let pasteboard = NSPasteboard.general
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        let types = pasteboard.types ?? []
        if types.contains(concealed) || types.contains(transient) {
            return nil
        }
        guard let text = pasteboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        return String(text.prefix(1500))
    }

    private static func readBrowserURL(from window: AXUIElement) -> String? {
        if let doc = attribute(window, kAXDocumentAttribute) as? String,
           let normalized = validWebURL(doc) {
            return normalized
        }
        if let rawURL = attribute(window, kAXURLAttribute) {
            if let url = rawURL as? URL, let normalized = validWebURL(url.absoluteString) {
                return normalized
            }
            if let str = rawURL as? String, let normalized = validWebURL(str) {
                return normalized
            }
        }
        var visited = 0
        return findURLInAXTree(element: window, depth: 0, maxDepth: 4, visited: &visited)
    }

    private static func findURLInAXTree(element: AXUIElement, depth: Int, maxDepth: Int, visited: inout Int) -> String? {
        guard depth <= maxDepth, visited < 60 else { return nil }
        visited += 1
        let role = (attribute(element, kAXRoleAttribute) as? String) ?? ""
        if role == kAXTextFieldRole as String || role == "AXComboBox" {
            if let val = attribute(element, kAXValueAttribute) as? String, let url = validWebURL(val) {
                return url
            }
        }
        guard let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for child in children.prefix(16) {
            if let found = findURLInAXTree(element: child, depth: depth + 1, maxDepth: maxDepth, visited: &visited) {
                return found
            }
        }
        return nil
    }

    private static func validWebURL(_ candidate: String) -> String? {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") else {
            return nil
        }
        return String(trimmed.prefix(400))
    }

    private static func readWindowContents(_ window: AXUIElement) -> String? {
        var chunks: [String] = []
        var totalChars = 0
        var visited = 0
        collectTextChunks(element: window, depth: 0, maxDepth: 5, visited: &visited, chunks: &chunks, totalChars: &totalChars)
        guard !chunks.isEmpty else { return nil }
        return String(chunks.joined(separator: "\n").prefix(2500))
    }

    private static func collectTextChunks(
        element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        visited: inout Int,
        chunks: inout [String],
        totalChars: inout Int
    ) {
        guard depth <= maxDepth, visited < 80, totalChars < 2500 else { return }
        visited += 1
        let subrole = (attribute(element, kAXSubroleAttribute) as? String) ?? ""
        let role = (attribute(element, kAXRoleAttribute) as? String) ?? ""
        if subrole == "AXSecureTextField" || role == "AXSecureTextField" || role == "AXSecureTextArea" {
            return
        }
        if role == kAXStaticTextRole as String || role == kAXTextAreaRole as String || role == kAXTextFieldRole as String {
            if let value = attribute(element, kAXValueAttribute) as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let slice = String(trimmed.prefix(500))
                    chunks.append(slice)
                    totalChars += slice.count
                }
            }
        }
        guard let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return }
        for child in children.prefix(18) {
            collectTextChunks(element: child, depth: depth + 1, maxDepth: maxDepth, visited: &visited, chunks: &chunks, totalChars: &totalChars)
            if totalChars >= 2500 { break }
        }
    }

    /// Pure rendering of the context label for tests and UI.
    public static func displayLabel(appName: String, windowTitle: String?) -> String {
        if let windowTitle, !windowTitle.isEmpty { return "\(appName) — \(windowTitle)" }
        return appName
    }

    /// Reads a window title without collecting text, used for indicator updates.
    public static func focusedWindowTitle(forPID pid: pid_t) -> String? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axTimeout)
        guard let window = attribute(appElement, kAXFocusedWindowAttribute) else { return nil }
        let element = window as! AXUIElement
        AXUIElementSetMessagingTimeout(element, axTimeout)
        return attribute(element, kAXTitleAttribute) as? String
    }

    // MARK: Helpers

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return error == .success ? value : nil
    }

    static func surroundingSnippet(of value: String, focused: AXUIElement, selectedText: String?) -> String? {
        let ns = value as NSString
        guard ns.length > 0 else { return nil }
        let halfWindow = maxSurroundingCharacters / 2
        var location: Int?
        var length: Int = 0

        if let rawRange = attribute(focused, kAXSelectedTextRangeAttribute) {
            let rangeValue = rawRange as! AXValue
            var range = CFRange()
            if AXValueGetValue(rangeValue, .cfRange, &range) {
                location = range.location
                length = range.length
            }
        }

        let snippet: String
        if let location, location >= 0, location <= ns.length {
            let clampedLength = max(0, min(length, ns.length - location))
            let beforeStart = max(0, location - halfWindow)
            let before = ns.substring(with: NSRange(location: beforeStart, length: location - beforeStart))
            let afterStart = min(ns.length, location + clampedLength)
            let afterLength = min(halfWindow, ns.length - afterStart)
            let after = afterLength > 0 ? ns.substring(with: NSRange(location: afterStart, length: afterLength)) : ""
            snippet = before + after
        } else {
            // No cursor range available: take the start and end of the field, bounded.
            let limit = maxSurroundingCharacters
            if ns.length <= limit {
                snippet = value
            } else {
                snippet = ns.substring(to: limit / 2) + ns.substring(from: ns.length - limit / 2)
            }
        }
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maxSurroundingCharacters))
    }
}

/// Small wrapper so tests can substitute secure-input state if needed.
public enum SecureInputState {
    public static func isEnabled() -> Bool {
        IsSecureEventInputEnabled()
    }
}
