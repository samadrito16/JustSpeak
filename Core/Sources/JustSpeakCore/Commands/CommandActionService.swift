import AppKit
import EventKit
import Foundation

public enum CommandActionError: Error, LocalizedError, Equatable, Sendable {
    case appNotFound(String)
    case openFailed(String)
    case permissionDenied(String)
    case noCalendar(String)
    case eventKitFailed(String)
    case invalidURL

    public var errorDescription: String? {
        switch self {
        case .appNotFound(let name):
            return "JustSpeak couldn't find an app named “\(name)”."
        case .openFailed(let detail):
            return "Couldn't open that: \(detail)"
        case .permissionDenied(let kind):
            return "\(kind) access isn't allowed. Allow JustSpeak in System Settings › Privacy & Security › \(kind)."
        case .noCalendar(let kind):
            return "No default \(kind) calendar is available."
        case .eventKitFailed(let detail):
            return detail
        case .invalidURL:
            return "Couldn't build a valid link for that action."
        }
    }
}

/// Performs the system side of fixed commands. Injected so command logic can be tested without
/// launching apps or changing the user's calendars.
@MainActor
public protocol CommandActionService: Sendable {
    func openApplication(at url: URL) async throws
    func openURL(_ url: URL) async throws
    func saveReminder(title: String, due: Date?) async throws
    func saveEvent(title: String, start: Date, end: Date) async throws
}

/// Default implementation backed by NSWorkspace, EventKit, and the Shortcuts URL scheme.
@MainActor
public struct SystemActionService: CommandActionService {
    public init() {}

    public func openApplication(at url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        } catch {
            throw CommandActionError.openFailed(error.localizedDescription)
        }
    }

    public func openURL(_ url: URL) async throws {
        guard NSWorkspace.shared.open(url) else {
            throw CommandActionError.openFailed("macOS has no handler for \(url.scheme ?? "that") links.")
        }
    }

    public func saveReminder(title: String, due: Date?) async throws {
        let store = EKEventStore()
        let granted: Bool
        do {
            granted = try await store.requestFullAccessToReminders()
        } catch {
            throw CommandActionError.eventKitFailed(error.localizedDescription)
        }
        guard granted else { throw CommandActionError.permissionDenied("Reminders") }
        guard let calendar = store.defaultCalendarForNewReminders() else {
            throw CommandActionError.noCalendar("Reminders")
        }
        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.calendar = calendar
        if let due {
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            reminder.dueDateComponents = components
            reminder.addAlarm(EKAlarm(absoluteDate: due))
        }
        do {
            try store.save(reminder, commit: true)
        } catch {
            throw CommandActionError.eventKitFailed(error.localizedDescription)
        }
    }

    public func saveEvent(title: String, start: Date, end: Date) async throws {
        let store = EKEventStore()
        let granted: Bool
        do {
            granted = try await store.requestFullAccessToEvents()
        } catch {
            throw CommandActionError.eventKitFailed(error.localizedDescription)
        }
        guard granted else { throw CommandActionError.permissionDenied("Calendars") }
        guard let calendar = store.defaultCalendarForNewEvents else {
            throw CommandActionError.noCalendar("Calendar")
        }
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = max(end, start.addingTimeInterval(60))
        event.calendar = calendar
        do {
            try store.save(event, span: .thisEvent, commit: true)
        } catch {
            throw CommandActionError.eventKitFailed(error.localizedDescription)
        }
    }
}
