import Foundation
import Testing
@testable import JustSpeakCore

// MARK: - Fixed clock

private let testCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

private func testDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    testCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0))!
}

/// Wednesday, 10 June 2026, 10:00 UTC.
private let fixedNow = testDate(2026, 6, 10, 10, 0)

private func parsedCommand(_ phrase: String) -> CommandIntent {
    CommandParser.parse(phrase, now: fixedNow, calendar: testCalendar)
}

// MARK: - Natural date parser

@Suite("Natural date parser")
struct NaturalDateParserTests {
    @Test func remindersResolveRelativeAndClockTimes() {
        let tomorrow = NaturalDateParser.reminder(from: "call Sam tomorrow at 5 pm", now: fixedNow, calendar: testCalendar)
        #expect(tomorrow.title == "call Sam")
        #expect(tomorrow.due == testDate(2026, 6, 11, 17, 0))

        let minutes = NaturalDateParser.reminder(from: "submit report in 10 minutes", now: fixedNow, calendar: testCalendar)
        #expect(minutes.title == "submit report")
        #expect(minutes.due == testDate(2026, 6, 10, 10, 10))

        let hours = NaturalDateParser.reminder(from: "take a break in 2 hours", now: fixedNow, calendar: testCalendar)
        #expect(hours.title == "take a break")
        #expect(hours.due == testDate(2026, 6, 10, 12, 0))

        let noTime = NaturalDateParser.reminder(from: "call mom", now: fixedNow, calendar: testCalendar)
        #expect(noTime.title == "call mom")
        #expect(noTime.due == nil)
    }

    @Test func remindersUseNextOccurrenceForClockTimes() {
        let laterToday = NaturalDateParser.reminder(from: "standup at 3:30 pm", now: fixedNow, calendar: testCalendar)
        #expect(laterToday.title == "standup")
        #expect(laterToday.due == testDate(2026, 6, 10, 15, 30))

        let alreadyPassed = NaturalDateParser.reminder(from: "standup at 9 am", now: fixedNow, calendar: testCalendar)
        #expect(alreadyPassed.title == "standup")
        #expect(alreadyPassed.due == testDate(2026, 6, 11, 9, 0))

        let noMeridiem = NaturalDateParser.reminder(from: "take medicine at 8", now: fixedNow, calendar: testCalendar)
        #expect(noMeridiem.title == "take medicine")
        #expect(noMeridiem.due == testDate(2026, 6, 11, 8, 0))
    }

    @Test func remindersResolveDaysWeekdaysAndDates() {
        let tonight = NaturalDateParser.reminder(from: "call mom tonight", now: fixedNow, calendar: testCalendar)
        #expect(tonight.title == "call mom")
        #expect(tonight.due == testDate(2026, 6, 10, 20, 0))

        let friday = NaturalDateParser.reminder(from: "pay rent on Friday at 9 am", now: fixedNow, calendar: testCalendar)
        #expect(friday.title == "pay rent")
        #expect(friday.due == testDate(2026, 6, 12, 9, 0))

        let monday = NaturalDateParser.reminder(from: "call Sam next Monday at 10 am", now: fixedNow, calendar: testCalendar)
        #expect(monday.title == "call Sam")
        #expect(monday.due == testDate(2026, 6, 15, 10, 0))

        let december = NaturalDateParser.reminder(from: "meeting prep on December 25 at 11 am", now: fixedNow, calendar: testCalendar)
        #expect(december.title == "meeting prep")
        #expect(december.due == testDate(2026, 12, 25, 11, 0))

        let dayFirst = NaturalDateParser.reminder(from: "gift shopping on 25th December", now: fixedNow, calendar: testCalendar)
        #expect(dayFirst.title == "gift shopping")
        #expect(dayFirst.due == testDate(2026, 12, 25, 9, 0))

        let explicitYear = NaturalDateParser.reminder(from: "renew passport on Jan 5, 2027", now: fixedNow, calendar: testCalendar)
        #expect(explicitYear.title == "renew passport")
        #expect(explicitYear.due == testDate(2027, 1, 5, 9, 0))
    }

    @Test func eventsResolveRangesDurationsAndDefaults() {
        let lunch = NaturalDateParser.event(
            from: "lunch with Sam tomorrow from 12:30 to 1:30 pm",
            now: fixedNow,
            calendar: testCalendar
        )
        #expect(lunch.title == "lunch with Sam")
        #expect(lunch.start == testDate(2026, 6, 11, 12, 30))
        #expect(lunch.end == testDate(2026, 6, 11, 13, 30))

        let duration = NaturalDateParser.event(
            from: "team sync tomorrow at 3 pm for 45 minutes",
            now: fixedNow,
            calendar: testCalendar
        )
        #expect(duration.title == "team sync")
        #expect(duration.start == testDate(2026, 6, 11, 15, 0))
        #expect(duration.end == testDate(2026, 6, 11, 15, 45))

        let hourDuration = NaturalDateParser.event(
            from: "design review on Friday at 11 am for an hour",
            now: fixedNow,
            calendar: testCalendar
        )
        #expect(hourDuration.title == "design review")
        #expect(hourDuration.start == testDate(2026, 6, 12, 11, 0))
        #expect(hourDuration.end == testDate(2026, 6, 12, 12, 0))

        let defaultEnd = NaturalDateParser.event(
            from: "call Ananya at 4 pm",
            now: fixedNow,
            calendar: testCalendar
        )
        #expect(defaultEnd.title == "call Ananya")
        #expect(defaultEnd.start == testDate(2026, 6, 10, 16, 0))
        #expect(defaultEnd.end == testDate(2026, 6, 10, 17, 0))

        let rolledOver = NaturalDateParser.event(from: "standup at 9 am", now: fixedNow, calendar: testCalendar)
        #expect(rolledOver.title == "standup")
        #expect(rolledOver.start == testDate(2026, 6, 11, 9, 0))
        #expect(rolledOver.end == testDate(2026, 6, 11, 10, 0))
    }

    @Test func twelveHourRangesCarryMeridiemAcrossNoonAndMidnight() {
        let afternoon = NaturalDateParser.event(
            from: "workshop from 1 to 3 pm",
            now: fixedNow,
            calendar: testCalendar
        )
        #expect(afternoon.start == testDate(2026, 6, 10, 13, 0))
        #expect(afternoon.end == testDate(2026, 6, 10, 15, 0))

        let noon = NaturalDateParser.event(
            from: "lunch from 12 pm to 1:30 pm",
            now: fixedNow,
            calendar: testCalendar
        )
        #expect(noon.start == testDate(2026, 6, 10, 12, 0))
        #expect(noon.end == testDate(2026, 6, 10, 13, 30))
    }
}

// MARK: - Command parser

@Suite("Command parser")
struct CommandParserTests {
    @Test func parsesTextTransforms() {
        #expect(parsedCommand("shorten this") == .transform(.shorten))
        #expect(parsedCommand("shorten the text") == .transform(.shorten))
        #expect(parsedCommand("please shorten") == .transform(.shorten))
        #expect(parsedCommand("make it more concise") == .transform(.shorten))
        #expect(parsedCommand("trim this down") == .transform(.shorten))

        #expect(parsedCommand("fix grammar") == .transform(.fixGrammar))
        #expect(parsedCommand("fix the grammar") == .transform(.fixGrammar))
        #expect(parsedCommand("correct my spelling") == .transform(.fixGrammar))
        #expect(parsedCommand("proofread this") == .transform(.fixGrammar))
        #expect(parsedCommand("fix it") == .transform(.fixGrammar))

        #expect(parsedCommand("translate to Hindi") == .transform(.translate(targetLanguage: "Hindi")))
        #expect(parsedCommand("translate this into Tamil.") == .transform(.translate(targetLanguage: "Tamil")))
        #expect(parsedCommand("please translate the text to French") == .transform(.translate(targetLanguage: "French")))

        #expect(parsedCommand("make bullets") == .transform(.bullets))
        #expect(parsedCommand("make this into bullet points") == .transform(.bullets))
        #expect(parsedCommand("turn it into a bulleted list") == .transform(.bullets))
        #expect(parsedCommand("bullet points") == .transform(.bullets))
    }

    @Test func parsesOpenAppAndWebSearch() {
        #expect(parsedCommand("open Notes") == .openApp("Notes"))
        #expect(parsedCommand("open the Notes app") == .openApp("Notes"))
        #expect(parsedCommand("launch Slack") == .openApp("Slack"))
        #expect(parsedCommand("open app Safari") == .openApp("Safari"))

        #expect(parsedCommand("search for swift concurrency") == .webSearch("swift concurrency"))
        #expect(parsedCommand("search the web for Swift") == .webSearch("Swift"))
        #expect(parsedCommand("google best dosa in Bengaluru") == .webSearch("best dosa in Bengaluru"))
        #expect(parsedCommand("look up Swift Testing") == .webSearch("Swift Testing"))
        #expect(parsedCommand("web search for AI news") == .webSearch("AI news"))
    }

    @Test func parsesReminders() {
        #expect(
            parsedCommand("remind me to call Sam tomorrow at 5 pm")
                == .createReminder(text: "call Sam", due: testDate(2026, 6, 11, 17, 0))
        )
        #expect(parsedCommand("remind me to call mom") == .createReminder(text: "call mom", due: nil))
        #expect(
            parsedCommand("set a reminder to stretch at 3 pm")
                == .createReminder(text: "stretch", due: testDate(2026, 6, 10, 15, 0))
        )
        #expect(
            parsedCommand("create reminder pay bills tomorrow")
                == .createReminder(text: "pay bills", due: testDate(2026, 6, 11, 9, 0))
        )
    }

    @Test func parsesCalendarEvents() {
        #expect(
            parsedCommand("schedule lunch with Sam tomorrow at 12:30")
                == .createEvent(
                    title: "lunch with Sam",
                    start: testDate(2026, 6, 11, 12, 30),
                    end: testDate(2026, 6, 11, 13, 30)
                )
        )
        #expect(
            parsedCommand("schedule team sync tomorrow at 3 pm for 45 minutes")
                == .createEvent(
                    title: "team sync",
                    start: testDate(2026, 6, 11, 15, 0),
                    end: testDate(2026, 6, 11, 15, 45)
                )
        )
        #expect(
            parsedCommand("schedule a meeting for design review tomorrow at 3 pm")
                == .createEvent(
                    title: "design review",
                    start: testDate(2026, 6, 11, 15, 0),
                    end: testDate(2026, 6, 11, 16, 0)
                )
        )
        #expect(
            parsedCommand("add event team sync tomorrow at 3 pm")
                == .createEvent(
                    title: "team sync",
                    start: testDate(2026, 6, 11, 15, 0),
                    end: testDate(2026, 6, 11, 16, 0)
                )
        )
        #expect(
            parsedCommand("put lunch with Sam on my calendar")
                == .createEvent(
                    title: "lunch with Sam",
                    start: testDate(2026, 6, 10, 11, 0),
                    end: testDate(2026, 6, 10, 12, 0)
                )
        )
    }

    @Test func parsesShortcutCommands() {
        #expect(parsedCommand("run shortcut Morning Routine") == .runShortcut(name: "Morning Routine"))
        #expect(parsedCommand("run the shortcut called Daily Standup") == .runShortcut(name: "Daily Standup"))
        #expect(parsedCommand("run Morning Routine shortcut") == .runShortcut(name: "Morning Routine"))
        #expect(parsedCommand("trigger shortcut “Focus Mode”") == .runShortcut(name: "Focus Mode"))
    }

    @Test func refusesConsequentialActions() {
        let refused = [
            "send an email to Sam",
            "please send this",
            "post this on X",
            "tweet about the launch",
            "submit the form",
            "reply to Rohan",
            "forward this message",
            "delete this file",
            "remove the last line",
            "pay the bill",
            "transfer 500 rupees",
            "buy milk",
            "purchase the tickets",
            "book a table for two",
            "checkout now",
        ]
        for phrase in refused {
            #expect(parsedCommand(phrase) == .unsupported(reason: CommandParser.refusalMessage), "\(phrase)")
        }
    }

    @Test func unknownCommandsExplainWhatIsSupported() {
        #expect(parsedCommand("what is the weather") == .unsupported(reason: CommandParser.helpMessage))
        #expect(parsedCommand("") == .unsupported(reason: "I didn't catch a command."))
        #expect(parsedCommand("   ") == .unsupported(reason: "I didn't catch a command."))
        #expect(parsedCommand("schedule a meeting").description.contains("Tell me what the event is for"))
    }
}

private extension CommandIntent {
    var description: String {
        if case .unsupported(let reason) = self { return reason }
        return "\(self)"
    }
}

// MARK: - App locator and URLs

@Suite("App locator and action URLs")
struct AppLocatorTests {
    @Test func normalizesNamesAndRanksCandidates() {
        #expect(AppLocator.normalize("  VS   Code.app ") == "vs code")
        #expect(AppLocator.normalize("Notes") == "notes")

        #expect(AppLocator.matchRank(candidate: "Notes", query: "notes") == 0)
        #expect(AppLocator.matchRank(candidate: "Notes", query: "Notes.app") == 0)
        #expect(AppLocator.matchRank(candidate: "Visual Studio Code", query: "visual") == 1)
        #expect(AppLocator.matchRank(candidate: "Visual Studio Code", query: "visual studio code insiders") == 1)
        #expect(AppLocator.matchRank(candidate: "Notes", query: "note") == 2)
        #expect(AppLocator.matchRank(candidate: "Visual Studio Code", query: "studio") == 3)
        #expect(AppLocator.matchRank(candidate: "Calendar", query: "ca") == 2)
        // Substring matching needs at least three characters so short queries stay unambiguous.
        #expect(AppLocator.matchRank(candidate: "Google Calendar", query: "ca") == nil)
        #expect(AppLocator.matchRank(candidate: "Notes", query: "slack") == nil)
        #expect(AppLocator.matchRank(candidate: "", query: "notes") == nil)
        #expect(AppLocator.matchRank(candidate: "Notes", query: "  ") == nil)
    }

    @Test func knownBundleIdentifiers() {
        #expect(AppLocator.knownBundleID(for: "Safari") == "com.apple.Safari")
        #expect(AppLocator.knownBundleID(for: "Google Chrome") == "com.google.Chrome")
        #expect(AppLocator.knownBundleID(for: "vs code") == "com.microsoft.VSCode")
        #expect(AppLocator.knownBundleID(for: "System Settings") == "com.apple.systempreferences")
        #expect(AppLocator.knownBundleID(for: "Not A Real App") == nil)
    }

    @Test func actionURLsEncodeQueriesAndNames() throws {
        let search = try #require(ActionURLs.webSearch("swift concurrency & testing"))
        let components = try #require(URLComponents(url: search, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https")
        #expect(components.host == "duckduckgo.com")
        #expect(components.queryItems?.first(where: { $0.name == "q" })?.value == "swift concurrency & testing")

        let shortcut = try #require(ActionURLs.shortcut(named: "Morning Routine"))
        let shortcutComponents = try #require(URLComponents(url: shortcut, resolvingAgainstBaseURL: false))
        #expect(shortcutComponents.scheme == "shortcuts")
        #expect(shortcutComponents.host == "run-shortcut")
        #expect(shortcutComponents.queryItems?.first(where: { $0.name == "name" })?.value == "Morning Routine")

        #expect(ActionURLs.webSearch("   ") == nil)
        #expect(ActionURLs.shortcut(named: "  ") == nil)
    }
}

// MARK: - Command executor

@MainActor
private final class FakeActions: CommandActionService {
    var openedApps: [URL] = []
    var openedURLs: [URL] = []
    var reminders: [(title: String, due: Date?)] = []
    var events: [(title: String, start: Date, end: Date)] = []
    var openAppError: Error?
    var openURLError: Error?
    var reminderError: Error?
    var eventError: Error?

    func openApplication(at url: URL) async throws {
        if let openAppError { throw openAppError }
        openedApps.append(url)
    }

    func openURL(_ url: URL) async throws {
        if let openURLError { throw openURLError }
        openedURLs.append(url)
    }

    func saveReminder(title: String, due: Date?) async throws {
        if let reminderError { throw reminderError }
        reminders.append((title, due))
    }

    func saveEvent(title: String, start: Date, end: Date) async throws {
        if let eventError { throw eventError }
        events.append((title, start, end))
    }
}

@MainActor
private final class PromptRecorder {
    var prompts: [(title: String, message: String)] = []
    var answer = true
}

@MainActor
private final class FocusSequence {
    private var contexts: [FocusContext]
    private var index = 0

    init(_ contexts: [FocusContext]) {
        self.contexts = contexts
    }

    func next() -> FocusContext {
        let context = contexts[min(index, contexts.count - 1)]
        index += 1
        return context
    }
}

@MainActor
private func makeExecutor(
    actions: FakeActions,
    reply: String = "Hello.",
    confirmation: PromptRecorder? = nil,
    locate: @escaping CommandExecutor.LocateApp = { name in
        name == "Notes" ? URL(fileURLWithPath: "/Applications/Notes.app") : nil
    }
) -> CommandExecutor {
    let confirmation = confirmation ?? PromptRecorder()
    let chat = FakeChatClient(name: "local-test", reply: reply)
    let service = TextTransformService(
        secrets: InMemorySecretStore(),
        onDeviceClient: chat,
        onDeviceAvailable: { true }
    )
    return CommandExecutor(
        transformService: service,
        actions: actions,
        locateApplication: locate,
        confirmationHandler: { title, message in
            confirmation.prompts.append((title, message))
            return confirmation.answer
        }
    )
}

private func commandSettings() -> AppSettings {
    var settings = AppSettings()
    settings.localOnly = true
    settings.cleanupBackend = .onDevice
    settings.languageMode = .english
    settings.outputScript = .native
    return settings
}

private func focusContext(
    selected: String? = nil,
    bundleID: String? = "com.apple.Notes",
    appName: String = "Notes",
    accessibilityTrusted: Bool = true
) -> FocusContext {
    FocusContext(
        appName: appName,
        bundleID: bundleID,
        selectedText: selected,
        tone: .notes,
        accessibilityTrusted: accessibilityTrusted
    )
}

@Suite("Command executor")
@MainActor
struct CommandExecutorTests {
    @Test func opensKnownApplication() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions)
        let context = focusContext()
        let result = await executor.execute(
            phrase: "open Notes",
            intent: .openApp("Notes"),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(result.outcome == .commandExecuted)
        #expect(result.message == "Opened Notes.")
        #expect(result.commandName == "Open Notes")
        #expect(result.finalText == "open Notes")
        #expect(actions.openedApps == [URL(fileURLWithPath: "/Applications/Notes.app")])
    }

    @Test func missingAppFailsWithoutLaunchingAnything() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions)
        let context = focusContext()
        let result = await executor.execute(
            phrase: "open Nonexistent",
            intent: .openApp("Nonexistent"),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(result.outcome == .commandFailed)
        #expect(result.message.contains("couldn't find an app named"))
        #expect(actions.openedApps.isEmpty)
    }

    @Test func launchFailureIsReported() async {
        let actions = FakeActions()
        actions.openAppError = CommandActionError.openFailed("nope")
        let executor = makeExecutor(actions: actions)
        let context = focusContext()
        let result = await executor.execute(
            phrase: "open Notes",
            intent: .openApp("Notes"),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(result.outcome == .commandFailed)
        #expect(result.message == "Couldn't open that: nope")
    }

    @Test func webSearchOpensEncodedSearchURL() async throws {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions)
        let context = focusContext()
        let result = await executor.execute(
            phrase: "search for swift testing",
            intent: .webSearch("swift testing"),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(result.outcome == .commandExecuted)
        #expect(result.message == "Searching the web for “swift testing”.")
        #expect(actions.openedURLs == [try #require(ActionURLs.webSearch("swift testing"))])
    }

    @Test func createsReminderAndEvent() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions)
        let context = focusContext()
        let due = testDate(2026, 6, 11, 17, 0)
        let reminder = await executor.execute(
            phrase: "remind me to call Sam",
            intent: .createReminder(text: "call Sam", due: due),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(reminder.outcome == .commandExecuted)
        #expect(reminder.message.contains("Added reminder “call Sam”"))
        #expect(actions.reminders.count == 1)
        #expect(actions.reminders.first?.title == "call Sam")
        #expect(actions.reminders.first?.due == due)

        let start = testDate(2026, 6, 11, 15, 0)
        let end = testDate(2026, 6, 11, 16, 0)
        let event = await executor.execute(
            phrase: "schedule team sync",
            intent: .createEvent(title: "Team sync", start: start, end: end),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(event.outcome == .commandExecuted)
        #expect(event.message.contains("Added “Team sync” to your calendar"))
        #expect(actions.events.count == 1)
        #expect(actions.events.first?.title == "Team sync")
        #expect(actions.events.first?.start == start)
        #expect(actions.events.first?.end == end)
    }

    @Test func shortcutRequiresConfirmation() async throws {
        let actions = FakeActions()
        let recorder = PromptRecorder()
        recorder.answer = true
        let executor = makeExecutor(actions: actions, confirmation: recorder)
        let context = focusContext()
        let result = await executor.execute(
            phrase: "run shortcut Morning Routine",
            intent: .runShortcut(name: "Morning Routine"),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(result.outcome == .commandExecuted)
        #expect(recorder.prompts.count == 1)
        #expect(recorder.prompts[0].title == "Run shortcut?")
        #expect(recorder.prompts[0].message.contains("Morning Routine"))
        #expect(actions.openedURLs == [try #require(ActionURLs.shortcut(named: "Morning Routine"))])
    }

    @Test func cancelledShortcutDoesNotRun() async {
        let actions = FakeActions()
        let recorder = PromptRecorder()
        recorder.answer = false
        let executor = makeExecutor(actions: actions, confirmation: recorder)
        let context = focusContext()
        let result = await executor.execute(
            phrase: "run shortcut Morning Routine",
            intent: .runShortcut(name: "Morning Routine"),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(result.outcome == .commandCancelled)
        #expect(result.message == "Shortcut cancelled.")
        #expect(result.needsCopyFallback == false)
        #expect(actions.openedURLs.isEmpty)
        #expect(recorder.prompts.count == 1)
    }

    @Test func shortcutFailureIsReported() async {
        let actions = FakeActions()
        actions.openURLError = CommandActionError.openFailed("Shortcuts unavailable")
        let executor = makeExecutor(actions: actions)
        let context = focusContext()
        let result = await executor.execute(
            phrase: "run shortcut Morning Routine",
            intent: .runShortcut(name: "Morning Routine"),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(result.outcome == .commandFailed)
        #expect(result.message.contains("Shortcuts unavailable"))
    }

    @Test func unsupportedCommandFailsWithReason() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions)
        let context = focusContext()
        let result = await executor.execute(
            phrase: "delete everything",
            intent: .unsupported(reason: CommandParser.refusalMessage),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(result.outcome == .commandFailed)
        #expect(result.message == CommandParser.refusalMessage)
        #expect(actions.openedApps.isEmpty)
        #expect(actions.openedURLs.isEmpty)
    }

    @Test func transformRequiresSelection() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions)
        let context = focusContext(selected: nil)
        let result = await executor.execute(
            phrase: "fix grammar",
            intent: .transform(.fixGrammar),
            startContext: context,
            settings: commandSettings()
        ) { context }
        #expect(result.outcome == .commandFailed)
        #expect(result.message.contains("Select the text"))
    }

    @Test func transformRejectsBlockedFreshContext() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions)
        let start = focusContext(selected: "Send 2500 rupees to Rohan.")
        let blocked = FocusContext(
            appName: "Notes",
            bundleID: "com.apple.Notes",
            selectedText: start.selectedText,
            accessibilityTrusted: false
        )
        let result = await executor.execute(
            phrase: "fix grammar",
            intent: .transform(.fixGrammar),
            startContext: start,
            settings: commandSettings()
        ) { blocked }
        #expect(result.outcome == .commandFailed)
        #expect(result.message.contains("Accessibility"))
        #expect(!result.message.contains("changed the text"))
    }

    @Test func transformFailsWhenAppChangedBeforeStart() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions)
        let start = focusContext(selected: "Send 2500 rupees to Rohan.")
        let other = focusContext(selected: start.selectedText, bundleID: "com.apple.Safari", appName: "Safari")
        let result = await executor.execute(
            phrase: "fix grammar",
            intent: .transform(.fixGrammar),
            startContext: start,
            settings: commandSettings()
        ) { other }
        #expect(result.outcome == .commandFailed)
        #expect(result.message.contains("active app changed before"))
    }

    @Test func transformFailsWhenSelectionChangedBeforeStart() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions)
        let start = focusContext(selected: "Send 2500 rupees to Rohan.")
        let changed = focusContext(selected: "Some other selection")
        let result = await executor.execute(
            phrase: "fix grammar",
            intent: .transform(.fixGrammar),
            startContext: start,
            settings: commandSettings()
        ) { changed }
        #expect(result.outcome == .commandFailed)
        #expect(result.message.contains("selected text changed"))
    }

    @Test func transformGuardrailRejectionLeavesSelectionAlone() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions, reply: "Send 2600 rupees to Rohan.")
        let start = focusContext(selected: "Send 2500 rupees to Rohan.")
        let result = await executor.execute(
            phrase: "fix grammar",
            intent: .transform(.fixGrammar),
            startContext: start,
            settings: commandSettings()
        ) { start }
        #expect(result.outcome == .commandFailed)
        #expect(result.message.contains("changed the text too much"))
        #expect(result.message.contains("numbers-changed"))
        #expect(result.finalText == "")
    }

    @Test func transformFallsBackToCopyWhenAppChangesDuringEdit() async throws {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions, reply: "Send 2500 rupees to Rohan.")
        let start = focusContext(selected: "send 2500 rupees to Rohan.")
        let changed = focusContext(selected: start.selectedText, bundleID: "com.apple.Safari", appName: "Safari")
        let sequence = FocusSequence([start, changed])
        let result = await executor.execute(
            phrase: "fix grammar",
            intent: .transform(.fixGrammar),
            startContext: start,
            settings: commandSettings()
        ) { sequence.next() }
        #expect(result.outcome == .fallback)
        #expect(result.needsCopyFallback)
        #expect(result.finalText == "Send 2500 rupees to Rohan.")
        #expect(result.message.contains("active app changed"))
        #expect(result.commandName == "Fix grammar")
    }

    @Test func transformFallsBackToCopyWhenSelectionChangesDuringEdit() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions, reply: "Send 2500 rupees to Rohan.")
        let start = focusContext(selected: "send 2500 rupees to Rohan.")
        let changed = focusContext(selected: "Different selection now")
        let sequence = FocusSequence([start, changed])
        let result = await executor.execute(
            phrase: "fix grammar",
            intent: .transform(.fixGrammar),
            startContext: start,
            settings: commandSettings()
        ) { sequence.next() }
        #expect(result.outcome == .fallback)
        #expect(result.needsCopyFallback)
        #expect(result.finalText == "Send 2500 rupees to Rohan.")
        #expect(result.message.contains("selection changed"))
    }

    @Test func transformFallsBackToCopyWhenAccessibilityLostDuringEdit() async {
        let actions = FakeActions()
        let executor = makeExecutor(actions: actions, reply: "Send 2500 rupees to Rohan.")
        let start = focusContext(selected: "send 2500 rupees to Rohan.")
        let blocked = focusContext(selected: start.selectedText, accessibilityTrusted: false)
        let sequence = FocusSequence([start, blocked])
        let result = await executor.execute(
            phrase: "fix grammar",
            intent: .transform(.fixGrammar),
            startContext: start,
            settings: commandSettings()
        ) { sequence.next() }
        #expect(result.outcome == .fallback)
        #expect(result.needsCopyFallback)
        #expect(result.finalText == "Send 2500 rupees to Rohan.")
        #expect(result.message.contains("Accessibility"))
    }

    @Test func confirmationPromptTexts() {
        #expect(CommandIntent.runShortcut(name: "Focus").confirmationPrompt == "Run the shortcut “Focus” in Shortcuts?")
        let due = testDate(2026, 6, 11, 17, 0)
        let reminder = CommandIntent.createReminder(text: "Call Sam", due: due).confirmationPrompt
        #expect(reminder?.hasPrefix("Create a reminder “Call Sam”") == true)
        let event = CommandIntent.createEvent(title: "Sync", start: due, end: due.addingTimeInterval(3600)).confirmationPrompt
        #expect(event?.contains("Add “Sync” to the calendar") == true)
        #expect(CommandIntent.openApp("Notes").confirmationPrompt == nil)
        #expect(CommandIntent.webSearch("swift").confirmationPrompt == nil)
        #expect(CommandIntent.transform(.shorten).requiresSelection)
        #expect(!CommandIntent.runShortcut(name: "X").requiresSelection)
    }
}
