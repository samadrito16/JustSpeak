import Foundation

/// One of the fixed text transformations JustSpeak can apply to selected text.
public enum TextTransform: Equatable, Sendable {
    case shorten
    case fixGrammar
    case translate(targetLanguage: String)
    case bullets

    public var displayName: String {
        switch self {
        case .shorten: return "Shorten"
        case .fixGrammar: return "Fix grammar"
        case .translate(let language): return "Translate to \(language)"
        case .bullets: return "Bullets"
        }
    }

    public var instructions: String {
        switch self {
        case .shorten:
            return "Shorten the text to its essential meaning. Keep every fact, name, number, and commitment. Use noticeably fewer words. Do not add anything."
        case .fixGrammar:
            return "Fix grammar, spelling, punctuation, and capitalization only. Keep the same words, meaning, and order. Do not rewrite, shorten, expand, or add anything."
        case .translate(let language):
            return "Translate the text into \(language). Preserve the meaning, names, numbers, and tone. Output only the translation."
        case .bullets:
            return "Turn the text into a concise bulleted list. Put each item on its own line starting with \"- \". Keep all facts, names, and numbers. Do not add anything."
        }
    }

    public var guardrailOptions: GuardrailOptions {
        switch self {
        case .translate: return .translate
        case .shorten, .fixGrammar, .bullets: return .transform
        }
    }
}

/// The fixed set of actions a Right Command voice command can map to. There is deliberately no
/// case for sending, deleting, or paying: those are refused. Model output never selects an action.
public enum CommandIntent: Equatable, Sendable {
    case transform(TextTransform)
    case openApp(String)
    case webSearch(String)
    case createReminder(text: String, due: Date?)
    case createEvent(title: String, start: Date?, end: Date?)
    case runShortcut(name: String)
    case unsupported(reason: String)

    public var displayName: String {
        switch self {
        case .transform(let transform):
            return transform.displayName
        case .openApp(let name):
            return "Open \(name)"
        case .webSearch:
            return "Web search"
        case .createReminder:
            return "Create reminder"
        case .createEvent:
            return "Create event"
        case .runShortcut(let name):
            return "Run shortcut: \(name)"
        case .unsupported:
            return "Unsupported command"
        }
    }

    public var requiresSelection: Bool {
        if case .transform = self { return true }
        return false
    }

    /// Short human description used for confirmation prompts.
    public var confirmationPrompt: String? {
        switch self {
        case .runShortcut(let name):
            return "Run the shortcut “\(name)” in Shortcuts?"
        case .createReminder(let text, let due):
            let when = due.map { " due \(DateFormat.describe($0))" } ?? ""
            return "Create a reminder “\(text)”\(when)?"
        case .createEvent(let title, let start, let end):
            let when: String
            if let start {
                when = " from \(DateFormat.describe(start))" + (end.map { " to \(DateFormat.time($0))" } ?? "")
            } else {
                when = ""
            }
            return "Add “\(title)” to the calendar\(when)?"
        default:
            return nil
        }
    }
}

public enum DateFormat {
    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    public static func describe(_ date: Date) -> String {
        dateTimeFormatter.string(from: date)
    }

    public static func time(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }
}
