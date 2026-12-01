import AppKit
import EventKit
import SpeedateCore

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
            return "Couldn't find a calendar named “\(name)”. Check that it's turned on in the Calendar app, or choose another in Settings."
        case .calendarReadOnly(let name):
            return "The calendar “\(name)” doesn't allow new events."
        case .noDate:
            return "This event has no date."
        }
    }
}

/// Saves through EventKit into the Mac Calendar app (including accounts added there).
@MainActor
final class AppleCalendarProvider {
    private let store = EKEventStore()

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

    var hasAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func calendarNames() async throws -> [String] {
        try await ensureAccess()
        return Array(Set(store.calendars(for: .event).filter(\.allowsContentModifications).map(\.title))).sorted()
    }

    private func calendar(named name: String) throws -> EKCalendar {
        let matches = store.calendars(for: .event).filter { $0.title == name }
        // If the name exists in several accounts, prefer the Google one.
        let preferred = matches.first { $0.source.title.localizedCaseInsensitiveContains("google") || $0.source.title.contains("@gmail") }
            ?? matches.first { $0.type == .calDAV }
            ?? matches.first
        guard let calendar = preferred else { throw SaveError.calendarNotFound(name) }
        guard calendar.allowsContentModifications else { throw SaveError.calendarReadOnly(name) }
        return calendar
    }

    func send(_ item: OutboxItem) async -> SendResult {
        let draft = item.draft
        guard let start = draft.start, let end = draft.end else { return .failed(SaveError.noDate.localizedDescription) }
        do {
            try await ensureAccess()
            store.refreshSourcesIfNecessary()
            let event = EKEvent(eventStore: store)
            event.calendar = try calendar(named: item.destination.calendarID)
            event.title = draft.title.isEmpty ? "Untitled event" : draft.title
            event.isAllDay = draft.isAllDay
            event.startDate = start
            event.endDate = end
            event.location = draft.location.isEmpty ? nil : draft.location
            event.notes = draft.notes
            try store.save(event, span: .thisEvent, commit: true)
            return .sent(eventID: event.eventIdentifier ?? "")
        } catch {
            // Local saves don't fix themselves, so these wait for you (Retry / Edit / Settings).
            return .failed(error.localizedDescription)
        }
    }

    func delete(eventID: String) throws {
        guard let event = store.event(withIdentifier: eventID) else { return }
        try store.remove(event, span: .thisEvent, commit: true)
    }
}
