import Foundation

/// Deterministic parser for the common date and time phrases used in reminder and calendar commands.
/// It intentionally supports a small, predictable grammar instead of guessing: relative times
/// ("in 10 minutes"), today/tomorrow/tonight, weekdays, month-day dates, and clock times.
public enum NaturalDateParser {
    public struct EventSchedule: Equatable, Sendable {
        public let title: String
        public let start: Date?
        public let end: Date?

        public init(title: String, start: Date?, end: Date?) {
            self.title = title
            self.start = start
            self.end = end
        }
    }

    public static func reminder(
        from phrase: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (title: String, due: Date?) {
        let result = parse(phrase, now: now, calendar: calendar, allowRange: false, extractDuration: false)
        return (result.title, result.start)
    }

    public static func event(
        from phrase: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> EventSchedule {
        let result = parse(phrase, now: now, calendar: calendar, allowRange: true, extractDuration: true)
        return EventSchedule(title: result.title, start: result.start, end: result.end)
    }

    // MARK: Core parser

    private struct ParseResult {
        var title: String
        var start: Date?
        var end: Date?
    }

    private static func parse(
        _ phrase: String,
        now: Date,
        calendar: Calendar,
        allowRange: Bool,
        extractDuration: Bool
    ) -> ParseResult {
        var text = phrase
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let original = text
        var explicitTime: Int? // minutes since midnight
        var rangeStart: Int?
        var rangeEnd: Int?
        var durationMinutes: Int?
        var relativeExact: Date?
        var relativeDays: Int?
        var dayOffset: Int? // relative to start of today
        var explicitDateComponents: DateComponents?

        // 1. Duration ("for 1 hour", "for half an hour"), events only.
        if extractDuration {
            let amountPattern = #"\d+|an?|one|two|three|four|five|six|seven|eight|nine|ten|fifteen|twenty|thirty|half(?:\s+an?)?"#
            let durationPattern = #"\bfor\s+("# + amountPattern + #")\s+(minutes?|mins?|hours?|hrs?)\b"#
            if let match = firstMatch(durationPattern, in: text),
               let rawAmount = group(match, 1, in: text) {
                let loweredAmount = rawAmount.lowercased()
                let unit = (group(match, 2, in: text) ?? "").lowercased()
                let multiplier = unit.hasPrefix("h") ? 60 : 1
                var minutes: Int?
                if loweredAmount.contains("half") {
                    let amount = numberValue(loweredAmount) ?? 1
                    minutes = amount * 30
                } else if let amount = numberValue(loweredAmount) {
                    minutes = amount * multiplier
                }
                if let minutes {
                    durationMinutes = minutes
                    text = deleting(match, from: text)
                }
            }
        }

        // 2. Time range ("from 3 to 4 pm", "between 3 pm and 4:30 pm"), events only.
        if allowRange, let range = parseTimeRange(in: text) {
            rangeStart = range.startMinutes
            rangeEnd = range.endMinutes
            text = deleting(range.match, from: text)
        }

        // 3. Single clock time if no range was found.
        if rangeStart == nil {
            explicitTime = parseSingleTime(in: &text)
        }

        // 4. Relative offset ("in 10 minutes", "in 2 hours", "in 3 days").
        if let match = firstMatch(#"\bin\s+(\d+|an?|one|two|three|four|five|six|seven|eight|nine|ten|fifteen|twenty|thirty)\s+(minutes?|mins?|hours?|hrs?|days?|weeks?)\b"#, in: text),
           let amount = numberValue(group(match, 1, in: text)) {
            let unit = (group(match, 2, in: text) ?? "").lowercased()
            if unit.hasPrefix("min") {
                relativeExact = calendar.date(byAdding: .minute, value: amount, to: now)
            } else if unit.hasPrefix("h") {
                relativeExact = calendar.date(byAdding: .hour, value: amount, to: now)
            } else if unit.hasPrefix("day") {
                relativeDays = amount
            } else if unit.hasPrefix("week") {
                relativeDays = amount * 7
            }
            text = deleting(match, from: text)
        }

        // 5. Day words: today, tomorrow, tonight, day after tomorrow.
        if let match = firstMatch(#"\b(?:on\s+)?(today|tomorrow|tonight|day\s+after\s+tomorrow)\b"#, in: text) {
            let word = (group(match, 1, in: text) ?? "").lowercased()
            switch word {
            case "today": dayOffset = 0
            case "tomorrow": dayOffset = 1
            case "tonight":
                dayOffset = 0
                if explicitTime == nil && rangeStart == nil { explicitTime = 20 * 60 }
            case "day after tomorrow": dayOffset = 2
            default: break
            }
            text = deleting(match, from: text)
        }

        // 6. Weekday ("Monday", "next Friday", "this Tuesday").
        if dayOffset == nil, explicitDateComponents == nil,
           let match = firstMatch(#"\b(?:on\s+)?(next\s+|this\s+)?(monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tues?|wed|thu(?:rs?)?|fri|sat|sun)\b"#, in: text) {
            let modifier = (group(match, 1, in: text) ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            let word = (group(match, 2, in: text) ?? "").lowercased()
            if let target = weekdayIndex(word) {
                let current = calendar.component(.weekday, from: now) - 1 // Sunday = 0
                var daysAhead = (target - current + 7) % 7
                if daysAhead == 0 {
                    daysAhead = modifier == "this" ? 0 : 7
                }
                dayOffset = daysAhead
                text = deleting(match, from: text)
            }
        }

        // 7. Explicit month + day ("December 25", "25th December", "Dec 25, 2027").
        if dayOffset == nil, explicitDateComponents == nil,
           let parsed = parseMonthDay(in: &text, calendar: calendar, now: now) {
            explicitDateComponents = parsed
        }

        // 8. Compose the date.
        let dayStart = calendar.startOfDay(for: now)
        var start: Date?
        var end: Date?

        func date(offsetDays: Int, minutes: Int) -> Date? {
            guard let day = calendar.date(byAdding: .day, value: offsetDays, to: dayStart) else { return nil }
            return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
        }

        if let explicitDateComponents {
            var components = explicitDateComponents
            components.hour = (timeMinutes() ?? 9 * 60) / 60
            components.minute = (timeMinutes() ?? 9 * 60) % 60
            components.second = 0
            start = calendar.date(from: components)
        } else if let relativeDays {
            let minutes = timeMinutes() ?? 9 * 60
            start = date(offsetDays: relativeDays, minutes: minutes)
        } else if let relativeExact {
            if let time = timeMinutes(), let day = calendar.date(bySettingHour: time / 60, minute: time % 60, second: 0, of: relativeExact) {
                start = day
            } else {
                start = relativeExact
            }
        } else if let dayOffset {
            let minutes = timeMinutes() ?? 9 * 60
            start = date(offsetDays: dayOffset, minutes: minutes)
        } else if let minutes = timeMinutes() {
            let today = date(offsetDays: 0, minutes: minutes)
            if let today, today > now {
                start = today
            } else {
                start = date(offsetDays: 1, minutes: minutes)
            }
        }

        func timeMinutes() -> Int? {
            if let rangeStart { return rangeStart }
            return explicitTime
        }

        if let startInstant = start {
            if let rangeStart, let rangeEnd {
                let adjustedEnd = rangeEnd > rangeStart ? rangeEnd : rangeEnd + 12 * 60
                if let sameDayEnd = calendar.date(bySettingHour: (adjustedEnd / 60) % 24, minute: adjustedEnd % 60, second: 0, of: startInstant) {
                    end = sameDayEnd > startInstant ? sameDayEnd : calendar.date(byAdding: .day, value: 1, to: sameDayEnd)
                }
            } else if let durationMinutes {
                end = calendar.date(byAdding: .minute, value: durationMinutes, to: startInstant)
            } else {
                end = calendar.date(byAdding: .hour, value: 1, to: startInstant)
            }
        }

        let cleaned = cleanTitle(text, fallback: original)
        return ParseResult(title: cleaned, start: start, end: end)
    }

    // MARK: Time parsing

    private static func parseSingleTime(in text: inout String) -> Int? {
        // "noon" / "midnight" first.
        if let match = firstMatch(#"\b(?:at\s+)?(noon|midnight)\b"#, in: text) {
            let word = (group(match, 1, in: text) ?? "").lowercased()
            text = deleting(match, from: text)
            return word == "noon" ? 12 * 60 : 0
        }
        // "at 5 pm", "5:30pm", "at 5:30 p.m."
        let meridiemPattern = #"\b(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)\b"#
        if let match = firstMatch(meridiemPattern, in: text),
           let hour = intGroup(match, 1, in: text), (1...12).contains(hour) {
            let minute = intGroup(match, 2, in: text) ?? 0
            guard (0...59).contains(minute) else { return nil }
            let meridiem = (group(match, 3, in: text) ?? "").lowercased().replacingOccurrences(of: ".", with: "")
            var value = hour % 12
            if meridiem == "pm" { value += 12 }
            value = value * 60 + minute
            text = deleting(match, from: text)
            return value
        }
        // "at 17", "at 9", "at 9:30" (no am/pm: 24-hour for 8+, PM for 1...7)
        let atPattern = #"\bat\s+(\d{1,2})(?::(\d{2}))?\b"#
        if let match = firstMatch(atPattern, in: text),
           let hour = intGroup(match, 1, in: text), (0...23).contains(hour) {
            let minute = intGroup(match, 2, in: text) ?? 0
            guard (0...59).contains(minute) else { return nil }
            var value = hour
            if hour >= 1 && hour <= 7 { value = hour + 12 }
            text = deleting(match, from: text)
            return value * 60 + minute
        }
        return nil
    }

    private static func parseTimeRange(in text: String) -> (startMinutes: Int, endMinutes: Int, match: NSTextCheckingResult)? {
        let pattern = #"\b(from\s+|between\s+)?(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)?\s*(?:to|until|-|–|and)\s+(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)?\b"#
        guard let match = firstMatch(pattern, in: text) else { return nil }
        let prefix = (group(match, 1, in: text) ?? "").lowercased()
        let startMeridiem = normalizeMeridiem(group(match, 4, in: text))
        let endMeridiem = normalizeMeridiem(group(match, 7, in: text))
        // Require a disambiguating prefix or am/pm somewhere; otherwise "2 to 3" is too ambiguous.
        guard !prefix.isEmpty || startMeridiem != nil || endMeridiem != nil else { return nil }
        guard let startHour = intGroup(match, 2, in: text), let endHour = intGroup(match, 5, in: text) else { return nil }
        let startMinute = intGroup(match, 3, in: text) ?? 0
        let endMinute = intGroup(match, 6, in: text) ?? 0
        guard (1...12).contains(startHour) || (startMeridiem == nil && (0...23).contains(startHour)) else { return nil }
        guard (1...12).contains(endHour) || (endMeridiem == nil && (0...23).contains(endHour)) else { return nil }
        guard (0...59).contains(startMinute), (0...59).contains(endMinute) else { return nil }

        let sharedMeridiem = endMeridiem ?? startMeridiem
        func toMinutes(_ hour: Int, _ minute: Int, _ meridiem: String?, inherit: String?) -> Int {
            var value = hour
            let marker = meridiem ?? inherit
            if let marker {
                value = hour % 12
                if marker == "pm" { value += 12 }
            }
            return value * 60 + minute
        }
        let start = toMinutes(startHour, startMinute, startMeridiem, inherit: sharedMeridiem)
        var end = toMinutes(endHour, endMinute, endMeridiem, inherit: startMeridiem ?? endMeridiem)
        if end <= start {
            // "from 3 to 4" with a morning start means the end is in the afternoon.
            if end + 12 * 60 > start && end < 12 * 60 {
                end += 12 * 60
            } else if end <= start {
                return nil
            }
        }
        return (start, end, match)
    }

    private static func normalizeMeridiem(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.lowercased().replacingOccurrences(of: ".", with: "")
        return cleaned == "am" || cleaned == "pm" ? cleaned : nil
    }

    // MARK: Date phrases

    private static let monthNames: [(name: String, number: Int)] = [
        ("september", 9), ("february", 2), ("november", 11), ("december", 12), ("january", 1),
        ("october", 10), ("august", 8), ("february", 2), ("march", 3), ("april", 4), ("june", 6),
        ("july", 7), ("sept", 9), ("jan", 1), ("feb", 2), ("mar", 3), ("apr", 4), ("jun", 6),
        ("jul", 7), ("aug", 8), ("sep", 9), ("oct", 10), ("nov", 11), ("dec", 12), ("may", 5),
    ]

    private static var monthAlternation: String {
        // Longest first so "march" wins over "mar" and "may" still matches.
        var seen = Set<String>()
        let names = monthNames.map { $0.name }.sorted { $0.count > $1.count }.filter { seen.insert($0).inserted }
        return names.joined(separator: "|")
    }

    private static func monthNumber(_ word: String) -> Int? {
        monthNames.first(where: { $0.name == word.lowercased() })?.number
    }

    private static func parseMonthDay(in text: inout String, calendar: Calendar, now: Date) -> DateComponents? {
        let months = monthAlternation
        let year = calendar.component(.year, from: now)
        // "December 25" / "Dec 25, 2027"
        let monthFirst = #"\b(?:on\s+)?("# + months + #")\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?\b"#
        if let match = firstMatch(monthFirst, in: text, caseInsensitive: true),
           let monthWord = group(match, 1, in: text), let month = monthNumber(monthWord),
           let day = intGroup(match, 2, in: text) {
            let chosenYear = intGroup(match, 3, in: text) ?? year
            if let components = validMonthDay(month: month, day: day, year: chosenYear, calendar: calendar) {
                text = deleting(match, from: text)
                return components
            }
        }
        // "25 December" / "25th of Dec"
        let dayFirst = #"\b(?:on\s+)?(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?("# + months + #")(?:,?\s+(\d{4}))?\b"#
        if let match = firstMatch(dayFirst, in: text, caseInsensitive: true),
           let monthWord = group(match, 2, in: text), let month = monthNumber(monthWord),
           let day = intGroup(match, 1, in: text) {
            let chosenYear = intGroup(match, 3, in: text) ?? year
            if let components = validMonthDay(month: month, day: day, year: chosenYear, calendar: calendar) {
                text = deleting(match, from: text)
                return components
            }
        }
        return nil
    }

    private static func validMonthDay(month: Int, day: Int, year: Int, calendar: Calendar) -> DateComponents? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components),
              calendar.component(.month, from: date) == month,
              calendar.component(.day, from: date) == day else {
            return nil
        }
        return components
    }

    private static func weekdayIndex(_ word: String) -> Int? {
        switch word {
        case "sunday", "sun": return 0
        case "monday", "mon": return 1
        case "tuesday", "tue", "tues": return 2
        case "wednesday", "wed": return 3
        case "thursday", "thu", "thur", "thurs": return 4
        case "friday", "fri": return 5
        case "saturday", "sat": return 6
        default: return nil
        }
    }

    // MARK: Title cleanup

    private static func cleanTitle(_ raw: String, fallback: String) -> String {
        var text = raw
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let leading = ["on", "at", "for", "by", "from", "the", "with"]
        let trailing = ["on", "at", "for", "by", "from", "in", "to", "of", "the", "a", "an"]

        func stripLeading() {
            var parts = text.split(separator: " ").map(String.init)
            while let first = parts.first?.lowercased(), leading.contains(first), parts.count > 1 {
                parts.removeFirst()
            }
            text = parts.joined(separator: " ")
        }
        func stripTrailing() {
            var parts = text.split(separator: " ").map(String.init)
            while let last = parts.last?.lowercased(), trailing.contains(last), parts.count > 1 {
                parts.removeLast()
            }
            text = parts.joined(separator: " ")
        }
        stripLeading()
        stripTrailing()
        stripLeading()
        text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        return text.isEmpty ? fallback.trimmingCharacters(in: .whitespacesAndNewlines) : text
    }

    // MARK: Regex helpers

    private static func firstMatch(_ pattern: String, in text: String, caseInsensitive: Bool = true) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else {
            return nil
        }
        let ns = text as NSString
        return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length))
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return nil }
        return (text as NSString).substring(with: range)
    }

    private static func intGroup(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> Int? {
        guard let value = group(match, index, in: text) else { return nil }
        return Int(value)
    }

    private static func deleting(_ match: NSTextCheckingResult, from text: String) -> String {
        let mutable = NSMutableString(string: text)
        mutable.deleteCharacters(in: match.range)
        return (mutable as String).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private static func numberValue(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let word = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(word) { return value }
        let words: [String: Int] = [
            "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
            "seven": 7, "eight": 8, "nine": 9, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30,
        ]
        if word.contains("half") { return 1 }
        return words[word]
    }
}
