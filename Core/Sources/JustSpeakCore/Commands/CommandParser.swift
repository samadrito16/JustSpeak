import Foundation

/// Maps a spoken command phrase to one of the fixed `CommandIntent` actions using deterministic rules
/// only. A language model never chooses, builds, or parameterizes an action.
public enum CommandParser {
    public static let refusalMessage = "JustSpeak won't send, post, delete, pay, or buy for you. Do that yourself."

    public static let helpMessage = "That isn't a command JustSpeak knows. Try “shorten this”, “fix grammar”, “make bullets”, “translate to Hindi”, “open Notes”, “search for …”, “remind me to …”, “schedule …”, or “run shortcut …”."

    public static func parse(_ phrase: String, now: Date = Date(), calendar: Calendar = .current) -> CommandIntent {
        let normalized = normalize(phrase)
        guard !normalized.isEmpty else {
            return .unsupported(reason: "I didn't catch a command.")
        }

        // 1. High-risk actions that voice commands must never perform.
        if matches(normalized, #"^(?:please\s+)?(?:send|post|tweet|submit|reply|forward|delete|remove|erase|trash|clear|pay|transfer|wire|buy|purchase|order|checkout|book)\b"#) {
            return .unsupported(reason: refusalMessage)
        }

        // 2. Text transforms on the current selection.
        if matches(normalized, #"^(?:please\s+)?(?:shorten(?:\s+(?:this|it|that|the\s+(?:text|selection)))?|make\s+(?:this|it|that)\s+(?:shorter|more\s+concise|concise)|be\s+more\s+concise|trim\s+(?:this|it)(?:\s+down)?)$"#) {
            return .transform(.shorten)
        }
        if matches(normalized, #"^(?:please\s+)?(?:fix\s+(?:the\s+|my\s+)?(?:grammar|spelling|punctuation|errors?)|correct\s+(?:the\s+|my\s+)?(?:grammar|spelling|text)|proofread(?:\s+(?:this|it|that))?|grammar\s+check(?:\s+(?:this|it))?|fix\s+(?:this|it))$"#) {
            return .transform(.fixGrammar)
        }
        if let language = translateTarget(normalized) {
            return .transform(.translate(targetLanguage: language))
        }
        if matches(normalized, #"^(?:please\s+)?(?:make|turn|convert|format|put)\s+(?:(?:this|it|that|the\s+(?:text|selection))\s+)?(?:(?:in)?to\s+|as\s+)?(?:a\s+)?(?:bullet(?:ed)?(?:\s+points?)?(?:\s+list)?|bullets|bulleted\s+list|bullet\s+list)$"#)
            || matches(normalized, #"^(?:please\s+)?bullet(?:ed)?\s*(?:points?|list)(?:\s+please)?$"#) {
            return .transform(.bullets)
        }

        // 3. Run an Apple Shortcut. This always requires confirmation before execution.
        if let match = firstMatch(#"^(?:please\s+)?(?:run|trigger|execute)\s+(?:the\s+)?shortcut\s+(?:named\s+|called\s+|titled\s+)?(.+)$"#, in: normalized),
           let rawName = group(match, 1, in: normalized) {
            let name = cleanName(rawName)
            if !name.isEmpty { return .runShortcut(name: name) }
        }
        if let match = firstMatch(#"^(?:please\s+)?(?:run|trigger)\s+(?:the\s+)?(.+?)\s+shortcut$"#, in: normalized),
           let rawName = group(match, 1, in: normalized) {
            let name = cleanName(rawName)
            if !name.isEmpty { return .runShortcut(name: name) }
        }

        // 4. Open an application.
        if let match = firstMatch(#"^(?:please\s+)?(?:open|launch|start)\s+(?:the\s+)?(.+)$"#, in: normalized),
           let rawName = group(match, 1, in: normalized) {
            var name = cleanName(rawName)
            for prefix in ["app ", "application "] where name.lowercased().hasPrefix(prefix) {
                name = String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
            if name.lowercased().hasSuffix(" app") {
                name = String(name.dropLast(4)).trimmingCharacters(in: .whitespaces)
            }
            if !name.isEmpty { return .openApp(name) }
        }

        // 5. Web search.
        if let match = firstMatch(#"^(?:please\s+)?(?:search(?:\s+(?:the\s+)?(?:web|internet|online))?|web\s+search|google|look\s+up|lookup)\s+(?:for\s+)?(.+)$"#, in: normalized),
           let rawQuery = group(match, 1, in: normalized) {
            let query = rawQuery.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”")))
            if !query.isEmpty { return .webSearch(query) }
        }

        // 6. Reminder.
        if let match = firstMatch(#"^(?:please\s+)?(?:remind\s+me(?:\s+to)?|set\s+(?:a|an)?\s*reminder(?:\s+to)?|add\s+(?:a|an)?\s*reminder(?:\s+to)?|create\s+(?:a|an)?\s*reminder(?:\s+to)?|new\s+reminder(?:\s+to)?|reminder(?:\s+to)?)\s+(.+)$"#, in: normalized),
           let rest = group(match, 1, in: normalized) {
            let parsed = NaturalDateParser.reminder(from: rest, now: now, calendar: calendar)
            let title = parsed.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let due = parsed.due
            if title.isEmpty && due == nil { return .unsupported(reason: "Tell me what to remind you about, for example “remind me to call Sam at 5 pm”.") }
            return .createReminder(text: title.isEmpty ? "Reminder" : title, due: due)
        }

        // 7. Calendar event.
        if let match = firstMatch(#"^(?:please\s+)?(?:schedule|add|create|set\s+up|new)\s+(?:a|an)?\s*(?:calendar\s+)?(?:event|meeting|appointment)\b\s*(?:(?:for|to|about|called|titled|named)\s+)?(.*)$"#, in: normalized),
           let rest = group(match, 1, in: normalized) {
            return eventIntent(from: rest, now: now, calendar: calendar)
        }
        if let match = firstMatch(#"^(?:please\s+)?schedule\s+(?!a\s+(?:calendar\s+)?(?:event|meeting|appointment)\b)(?!an?\s+(?:event|meeting|appointment)\b)(.+)$"#, in: normalized),
           let rest = group(match, 1, in: normalized) {
            return eventIntent(from: rest, now: now, calendar: calendar)
        }
        if let match = firstMatch(#"^(?:please\s+)?(?:put|add)\s+(.+?)\s+(?:on|to|in)\s+(?:my\s+|the\s+)?calendar$"#, in: normalized),
           let rest = group(match, 1, in: normalized) {
            return eventIntent(from: rest, now: now, calendar: calendar)
        }

        return .unsupported(reason: helpMessage)
    }

    // MARK: Pieces

    private static func eventIntent(from rawRest: String, now: Date, calendar: Calendar) -> CommandIntent {
        let rest = rawRest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else {
            return .unsupported(reason: "Tell me what the event is for and when, for example “schedule lunch with Sam tomorrow at 12:30”.")
        }
        let parsed = NaturalDateParser.event(from: rest, now: now, calendar: calendar)
        let title = parsed.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = "New event"
        let start = parsed.start ?? nextHour(now: now, calendar: calendar)
        let end = parsed.end ?? calendar.date(byAdding: .hour, value: 1, to: start) ?? start.addingTimeInterval(3600)
        return .createEvent(title: title.isEmpty ? fallbackTitle : title, start: start, end: end)
    }

    private static func nextHour(now: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: now)
        let hour = calendar.component(.hour, from: now)
        let next = min(23, hour + 1)
        return calendar.date(bySettingHour: next, minute: 0, second: 0, of: start) ?? now.addingTimeInterval(3600)
    }

    private static func translateTarget(_ text: String) -> String? {
        let patterns = [
            #"^(?:please\s+)?translate(?:\s+(?:this|it|that|the\s+(?:text|selection)))?\s+(?:in\s*to|to)\s+([\p{L}][\p{L}\s-]{1,30})$"#,
            #"^(?:please\s+)?translate\s+([\p{L}][\p{L}\s-]{1,30})$"#,
        ]
        for pattern in patterns {
            guard let match = firstMatch(pattern, in: text), let raw = group(match, 1, in: text) else { continue }
            var target = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            for article in ["the ", "a "] where target.lowercased().hasPrefix(article) {
                target = String(target.dropFirst(article.count))
            }
            target = target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty, target.count <= 30 else { continue }
            // Reject phrases that are obviously not a language name.
            if target.lowercased().contains("this") || target.lowercased().contains("that") { continue }
            return target.prefix(1).uppercased() + target.dropFirst()
        }
        return nil
    }

    private static func normalize(_ phrase: String) -> String {
        var text = phrase
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip surrounding quotes and sentence punctuation the recognizer may add.
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ "))
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!?। ").union(.whitespacesAndNewlines))
        // A trailing comma or colon is also just punctuation from the recognizer.
        while let last = text.last, [",", ":", ";", "…"].contains(last) {
            text.removeLast()
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanName(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”‘’")))
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?।").union(.whitespacesAndNewlines))
    }

    // MARK: Regex helpers

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        firstMatch(pattern, in: text) != nil
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length))
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return nil }
        return (text as NSString).substring(with: range)
    }
}
