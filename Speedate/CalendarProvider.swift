import AppKit
import EventKit
import SpeedateCore

/// Where events are saved. Apple Calendar now; Google Calendar joins in milestone 2.
protocol CalendarProvider: AnyObject {
    var calendarName: String { get }
    func addEvent(_ draft: EventDraft) async throws
    func listCalendars() async throws -> [String]
}

enum SaveError: LocalizedError {
    case accessDenied
    case calendarNotFound(String)
    case calendarReadOnly(String)
    case noDate

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Speedate doesn't have access to your calendars. Turn it on in System Settings › Privacy & Security › Calendars."
        case .calendarNotFound(let name):
            return "Couldn't find a calendar named “\(name)”. Check that it's turned on in the Calendar app."
        case .calendarReadOnly(let name):
            return "The calendar “\(name)” doesn't allow new events."
        case .noDate:
            return "This event has no date."
        }
    }
}

/// Saves through EventKit into the Mac Calendar app, including Google calendars added there.
final class AppleCalendarProvider: CalendarProvider {
    let calendarName: String
    private let store = EKEventStore()

    init(calendarName: String) {
        self.calendarName = calendarName
    }

    private func ensureAccess() async throws {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return
        case .notDetermined:
            // Asked on first use. Full access is needed to find the calendar by name.
            guard try await store.requestFullAccessToEvents() else { throw SaveError.accessDenied }
        default:
            throw SaveError.accessDenied
        }
    }

    func listCalendars() async throws -> [String] {
        try await ensureAccess()
        return store.calendars(for: .event).map(\.title)
    }

    private func targetCalendar() throws -> EKCalendar {
        let matches = store.calendars(for: .event).filter { $0.title == calendarName }
        // If the name exists in several accounts, prefer the Google one.
        let preferred = matches.first { $0.source.title.localizedCaseInsensitiveContains("google") || $0.source.title.contains("@gmail") }
            ?? matches.first { $0.type == .calDAV }
            ?? matches.first
        guard let calendar = preferred else { throw SaveError.calendarNotFound(calendarName) }
        guard calendar.allowsContentModifications else { throw SaveError.calendarReadOnly(calendarName) }
        return calendar
    }

    func addEvent(_ draft: EventDraft) async throws {
        guard let start = draft.start, let end = draft.end else { throw SaveError.noDate }
        try await ensureAccess()
        store.refreshSourcesIfNecessary()

        let event = EKEvent(eventStore: store)
        event.calendar = try targetCalendar()
        event.title = draft.title.isEmpty ? "Untitled event" : draft.title
        event.isAllDay = draft.isAllDay
        event.startDate = start
        event.endDate = end
        event.location = draft.location.isEmpty ? nil : draft.location
        event.notes = draft.notes
        try store.save(event, span: .thisEvent, commit: true)
    }
}

/// Saves in the background after the popup closes, and makes failures visible with a retry.
final class EventSaver {
    let provider: CalendarProvider
    var onSaved: (() -> Void)?

    init(provider: CalendarProvider) {
        self.provider = provider
    }

    func save(_ draft: EventDraft, sourceText: String, onEdit: @escaping (String, EventDraft) -> Void) {
        Task { @MainActor in
            do {
                try await provider.addEvent(draft)
                log.info("Saved “\(draft.title, privacy: .private)”")
                onSaved?()
            } catch {
                log.error("Save failed: \(error.localizedDescription, privacy: .public)")
                showFailure(error, draft: draft, sourceText: sourceText, onEdit: onEdit)
            }
        }
    }

    @MainActor
    private func showFailure(_ error: Error, draft: EventDraft, sourceText: String, onEdit: @escaping (String, EventDraft) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn't add “\(draft.title.isEmpty ? "event" : draft.title)”"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Edit…")
        if case SaveError.accessDenied = error {
            alert.addButton(withTitle: "Open Settings")
        }
        alert.addButton(withTitle: "Discard")

        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            save(draft, sourceText: sourceText, onEdit: onEdit)
        case .alertSecondButtonReturn:
            onEdit(sourceText, draft)  // reopen with everything as it was, nothing lost
        case .alertThirdButtonReturn:
            if case SaveError.accessDenied = error,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                NSWorkspace.shared.open(url)
            }
        default:
            break
        }
    }
}
