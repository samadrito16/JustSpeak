import AppKit
import Foundation

public struct CommandResult: Equatable, Sendable {
    public let intent: CommandIntent
    public let commandName: String
    public let outcome: HistoryOutcome
    public let finalText: String
    public let message: String
    /// True when the app or selection changed and the resulting text should be shown in the copy fallback window.
    public let needsCopyFallback: Bool
    public let insertMs: Double?

    public init(
        intent: CommandIntent,
        commandName: String,
        outcome: HistoryOutcome,
        finalText: String,
        message: String,
        needsCopyFallback: Bool = false,
        insertMs: Double? = nil
    ) {
        self.intent = intent
        self.commandName = commandName
        self.outcome = outcome
        self.finalText = finalText
        self.message = message
        self.needsCopyFallback = needsCopyFallback
        self.insertMs = insertMs
    }
}

/// Executes a parsed command. Transforms run through the AI service with guardrails and replace the
/// selection; the other commands map to fixed system actions. Only the fixed `CommandIntent` cases
/// can run — there is no path for a model to choose or script an action.
@MainActor
public final class CommandExecutor {
    public typealias ConfirmHandler = @MainActor (_ title: String, _ message: String) async -> Bool
    public typealias LocateApp = @MainActor (String) -> URL?

    private let transformService: TextTransformService
    private let inserter: TextInserter
    private let actions: any CommandActionService
    private let locateApplication: LocateApp
    public var confirmationHandler: ConfirmHandler

    public init(
        transformService: TextTransformService,
        inserter: TextInserter? = nil,
        actions: (any CommandActionService)? = nil,
        locateApplication: @escaping LocateApp = AppLocator.findApp(named:),
        confirmationHandler: @escaping ConfirmHandler = CommandExecutor.alertConfirmation
    ) {
        self.transformService = transformService
        self.inserter = inserter ?? TextInserter()
        self.actions = actions ?? SystemActionService()
        self.locateApplication = locateApplication
        self.confirmationHandler = confirmationHandler
    }

    public func execute(
        phrase: String,
        intent: CommandIntent,
        startContext: FocusContext,
        settings: AppSettings,
        freshContext: @escaping @MainActor () -> FocusContext
    ) async -> CommandResult {
        let commandName = intent.displayName
        switch intent {
        case .transform(let transform):
            return await executeTransform(
                transform,
                commandName: commandName,
                startContext: startContext,
                settings: settings,
                freshContext: freshContext
            )

        case .openApp(let name):
            guard let url = locateApplication(name) else {
                return failure(intent, commandName, "JustSpeak couldn't find an app named “\(name)”.")
            }
            do {
                try await actions.openApplication(at: url)
                return success(intent, commandName, phrase, "Opened \(name).")
            } catch {
                return failure(intent, commandName, error.localizedDescription)
            }

        case .webSearch(let query):
            guard let url = ActionURLs.webSearch(query) else {
                return failure(intent, commandName, "Tell me what to search for.")
            }
            do {
                try await actions.openURL(url)
                return success(intent, commandName, phrase, "Searching the web for “\(query)”.")
            } catch {
                return failure(intent, commandName, error.localizedDescription)
            }

        case .createReminder(let text, let due):
            do {
                try await actions.saveReminder(title: text, due: due)
                let when = due.map { " for \(DateFormat.describe($0))" } ?? ""
                return success(intent, commandName, phrase, "Added reminder “\(text)”\(when).")
            } catch {
                return failure(intent, commandName, error.localizedDescription)
            }

        case .createEvent(let title, let start, let end):
            let startDate = start ?? Date().addingTimeInterval(3600)
            let endDate = end ?? startDate.addingTimeInterval(3600)
            do {
                try await actions.saveEvent(title: title, start: startDate, end: endDate)
                return success(intent, commandName, phrase, "Added “\(title)” to your calendar at \(DateFormat.describe(startDate)).")
            } catch {
                return failure(intent, commandName, error.localizedDescription)
            }

        case .runShortcut(let name):
            guard let url = ActionURLs.shortcut(named: name) else {
                return failure(intent, commandName, "Tell me the name of the shortcut to run.")
            }
            let confirmed = await confirmationHandler("Run shortcut?", "Run the shortcut “\(name)” in Shortcuts?")
            guard confirmed else {
                return CommandResult(
                    intent: intent,
                    commandName: commandName,
                    outcome: .commandCancelled,
                    finalText: phrase,
                    message: "Shortcut cancelled."
                )
            }
            do {
                try await actions.openURL(url)
                return success(intent, commandName, phrase, "Ran shortcut “\(name)”.")
            } catch {
                return failure(intent, commandName, error.localizedDescription)
            }

        case .unsupported(let reason):
            return failure(intent, commandName, reason)
        }
    }

    // MARK: Transforms

    private func executeTransform(
        _ transform: TextTransform,
        commandName: String,
        startContext: FocusContext,
        settings: AppSettings,
        freshContext: @escaping @MainActor () -> FocusContext
    ) async -> CommandResult {
        let intent = CommandIntent.transform(transform)
        guard let original = startContext.selectedText,
              !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return failure(
                intent,
                commandName,
                "Select the text you want to \(transform.displayName.lowercased()) first, then hold Right Command and speak."
            )
        }

        let before = freshContext()
        if let reason = before.blockReason {
            return failure(intent, commandName, reason)
        }
        guard before.bundleID == startContext.bundleID else {
            return failure(intent, commandName, "The active app changed before the selection could be transformed.")
        }
        guard let stillSelected = before.selectedText, stillSelected == original else {
            return failure(intent, commandName, "The selected text changed, so nothing was transformed. Select it again and repeat the command.")
        }

        let context = CleanupContext(
            tone: startContext.tone,
            languageMode: settings.languageMode,
            outputScript: settings.outputScript,
            selectedText: original,
            surroundingText: startContext.surroundingText,
            preferredTerms: []
        )

        let transformed: String
        do {
            transformed = try await transformService.transform(original, transform: transform, context: context, settings: settings)
        } catch {
            return failure(intent, commandName, error.localizedDescription)
        }

        // Re-verify immediately before pasting: the user may have switched apps or changed the selection.
        let after = freshContext()
        if let reason = after.blockReason {
            return copyFallback(intent, commandName, transformed, reason)
        }
        guard after.bundleID == startContext.bundleID else {
            return copyFallback(intent, commandName, transformed, "The active app changed, so JustSpeak didn't replace the selection. Copy the result instead.")
        }
        guard let stillSelected = after.selectedText, stillSelected == original else {
            return copyFallback(intent, commandName, transformed, "The selection changed, so JustSpeak didn't replace it. Copy the result instead.")
        }

        do {
            let outcome = try await inserter.insert(
                text: transformed,
                expectedBundleID: startContext.bundleID,
                expectedAppName: startContext.appName,
                method: settings.insertionMethod
            )
            return CommandResult(
                intent: intent,
                commandName: commandName,
                outcome: .commandExecuted,
                finalText: transformed,
                message: "Replaced the selection.",
                needsCopyFallback: false,
                insertMs: outcome.insertMs
            )
        } catch let error as InsertionError {
            switch error {
            case .appChanged, .secureInput, .sensitiveApp, .accessibilityRequired:
                return copyFallback(intent, commandName, transformed, error.localizedDescription)
            case .emptyText, .clipboardWriteFailed, .eventCreationFailed:
                return failure(intent, commandName, error.localizedDescription)
            }
        } catch {
            return failure(intent, commandName, error.localizedDescription)
        }
    }

    // MARK: Result builders

    private func success(_ intent: CommandIntent, _ commandName: String, _ phrase: String, _ message: String) -> CommandResult {
        CommandResult(intent: intent, commandName: commandName, outcome: .commandExecuted, finalText: phrase, message: message)
    }

    private func failure(_ intent: CommandIntent, _ commandName: String, _ message: String) -> CommandResult {
        CommandResult(intent: intent, commandName: commandName, outcome: .commandFailed, finalText: "", message: message)
    }

    private func copyFallback(_ intent: CommandIntent, _ commandName: String, _ text: String, _ message: String) -> CommandResult {
        CommandResult(
            intent: intent,
            commandName: commandName,
            outcome: .fallback,
            finalText: text,
            message: message,
            needsCopyFallback: true
        )
    }

    /// Default confirmation for shortcuts and other consequential actions: a native alert.
    @MainActor
    public static func alertConfirmation(title: String, message: String) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
