import Foundation

public enum Tone: String, Codable, CaseIterable, Sendable {
    case email
    case chat
    case code
    case notes
    case neutral

    public var displayName: String {
        switch self {
        case .email: return "Email"
        case .chat: return "Chat"
        case .code: return "Code"
        case .notes: return "Notes"
        case .neutral: return "Neutral"
        }
    }

    /// Instruction handed to the cleanup model. It describes the destination, not what to add.
    public var cleanupInstruction: String {
        switch self {
        case .email:
            return "The speaker is dictating an email. Keep it clear and complete. Do not add greetings, sign-offs, or facts that were not spoken."
        case .chat:
            return "The speaker is dictating a chat message. Keep it concise and conversational. Do not add emoji or facts that were not spoken."
        case .code:
            return "The speaker is dictating near code or a terminal. Keep identifiers, symbols, casing, and technical terms exact."
        case .notes:
            return "The speaker is dictating notes or a document. Keep it clear and faithful. Do not add headings or facts that were not spoken."
        case .neutral:
            return "The speaker is dictating ordinary text. Keep the speaker's natural tone and wording."
        }
    }

    /// Detect the likely writing context from the foreground app and window title.
    public static func detect(bundleID: String?, appName: String, windowTitle: String?) -> Tone {
        let bundle = (bundleID ?? "").lowercased()
        let app = appName.lowercased()
        let title = (windowTitle ?? "").lowercased()

        if isEmailApp(bundle: bundle, app: app) { return .email }
        if isChatApp(bundle: bundle, app: app) { return .chat }
        if isCodeApp(bundle: bundle, app: app) { return .code }
        if isNotesApp(bundle: bundle, app: app) { return .notes }

        // Browser tabs often reveal the web app in the window title.
        if isBrowser(bundle: bundle, app: app) {
            if title.contains("gmail") || title.contains("outlook") || title.contains("mail") && title.contains("@") {
                return .email
            }
            if title.contains("slack") || title.contains("whatsapp") || title.contains("discord") || title.contains("telegram") || title.contains("teams") || title.contains("messenger") {
                return .chat
            }
            if title.contains("google docs") || title.contains("docs.google") || title.contains("notion") || title.contains("confluence") {
                return .notes
            }
            return .neutral
        }

        return .neutral
    }

    private static func isEmailApp(bundle: String, app: String) -> Bool {
        let ids = ["com.apple.mail", "com.microsoft.outlook", "com.readdle.smartemail-mac", "com.mailspring.mailspring"]
        if ids.contains(bundle) { return true }
        return app == "mail" || app == "outlook" || app.contains("mailspring")
    }

    private static func isChatApp(bundle: String, app: String) -> Bool {
        let ids = [
            "com.tinyspeck.slackmacgap", "com.hnc.discord", "net.whatsapp.whatsapp",
            "com.apple.mobilesms", "org.telegram.desktop", "ru.keepcoder.telegram",
            "com.microsoft.teams2", "com.microsoft.teams", "com.facebook.archon",
            "com.facebook.messenger", "jp.naver.line.mac", "com.viber.osx", "org.signal.signal",
        ]
        if ids.contains(bundle) { return true }
        return ["slack", "discord", "whatsapp", "messages", "telegram", "teams", "signal"].contains(app)
    }

    private static func isCodeApp(bundle: String, app: String) -> Bool {
        let exact = [
            "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.apple.dt.xcode",
            "com.apple.terminal", "com.googlecode.iterm2", "dev.zed.zed", "com.sublimetext.4",
            "com.sublimetext.3", "com.panic.nova", "com.jetbrains.intellij", "com.jetbrains.pycharm",
            "com.jetbrains.webstorm", "com.jetbrains.goland", "com.jetbrains.clion", "com.jetbrains.rider",
            "com.jetbrains.appcode", "com.jetbrains.fleet", "com.github.wez.wezterm", "co.zeit.hyper",
            "org.alacritty", "com.mitchellh.ghostty", "com.raphaelamorim.rio", "com.exafunction.warp",
            "com.todesktop.230313mzl4w4u92", "com.cursor.cursor", "com.windsurf.windsurf",
        ]
        if exact.contains(bundle) { return true }
        if bundle.hasPrefix("com.jetbrains.") { return true }
        return ["code", "xcode", "terminal", "iterm", "zed", "cursor", "windsurf"].contains(app)
    }

    private static func isNotesApp(bundle: String, app: String) -> Bool {
        let ids = [
            "com.apple.notes", "com.apple.textedit", "com.apple.iwork.pages", "com.microsoft.word",
            "notion.id", "md.obsidian", "com.apple.preview", "abnerworks.todowrite", "com.culturedcode.thingsmac",
            "com.apple.reminders", "com.apple.iwork.keynote", "com.microsoft.powerpoint",
        ]
        if ids.contains(bundle) { return true }
        return ["notes", "pages", "word", "notion", "obsidian"].contains(app)
    }

    private static func isBrowser(bundle: String, app: String) -> Bool {
        let ids = [
            "com.google.chrome", "com.google.chrome.canary", "com.apple.safari", "com.apple.safaritechnologypreview",
            "com.microsoft.edgemac", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
            "company.thebrowser.browser", "com.brave.browser", "com.vivaldi.vivaldi", "com.operasoftware.opera",
            "com.kagi.kagimac", "org.chromium.chromium", "ai.perplexity.comet",
        ]
        if ids.contains(bundle) { return true }
        return ["safari", "chrome", "firefox", "edge", "arc", "brave", "vivaldi", "opera"].contains(app)
    }
}

/// AppTone was the working name in early notes; keep a typealias for readability.
public typealias AppTone = Tone
