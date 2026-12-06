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
final class AppleCalendarProvider: CalendarEditing {
    private let store: EKEventStore
    /// The Apple check shares its store, so the calendar it just made is seen at once.
    init(store: EKEventStore = EKEventStore()) { self.store = store }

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

    /// The calendar picker's list: calendars you can add to, with their colours (one entry per name, as saving finds
    /// a calendar by its name).
    func choices() async throws -> [CalendarChoice] {
        try await ensureAccess()
        var seen = Set<String>()
        return store.calendars(for: .event).filter(\.allowsContentModifications)
            .sorted { $0.title.lowercased() < $1.title.lowercased() }
            .filter { seen.insert($0.title).inserted }
            .map { c in
                CalendarChoice(destination: Destination(provider: .apple, calendarID: c.title, calendarName: c.title),
                               colorHex: c.cgColor.flatMap(Self.hex))
            }
    }

    private static func hex(_ color: CGColor) -> String? {
        guard let rgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let c = rgb.components, c.count >= 3 else { return nil }
        return String(format: "#%02x%02x%02x", Int(c[0] * 255), Int(c[1] * 255), Int(c[2] * 255))
    }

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
            event.title = draft.calendarTitle  // a deadline's starts with "Due: "
            event.isAllDay = draft.isAllDay
            // An all-day event stays on the day it was read on, even if the Mac's time zone changed since.
            let days = draft.isAllDay ? AllDay.days(start: start, end: end, from: item.dayZone, to: .current) : (start, end)
            event.startDate = days.0
            event.endDate = days.1
            event.location = draft.location.isEmpty ? nil : draft.location
            event.notes = draft.notes
            if let r = draft.repeats {
                event.addRecurrenceRule(EKRecurrenceRule(
                    recurrenceWith: r.isDaily ? .daily : .weekly, interval: r.interval,
                    daysOfTheWeek: r.isDaily ? nil : r.weekdays.compactMap { EKWeekday(rawValue: $0).map(EKRecurrenceDayOfWeek.init) },
                    daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil,
                    end: r.lastMoment(calendar: .current).map { EKRecurrenceEnd(end: $0) }))
            }
            try store.save(event, span: .thisEvent, commit: true)
            // The series is saved: a skipped day that can't be removed mustn't turn this into a failure (a Retry would
            // add the series twice). It stays in the calendar, to delete by hand.
            if let r = draft.repeats { try? removeSkippedDays(of: event, r, first: start) }
            return .sent(eventID: event.eventIdentifier ?? "")
        } catch {
            // Local saves don't fix themselves, so these wait for you (Retry / Edit / Settings).
            return .failed(error.localizedDescription)
        }
    }

    /// Apple's repeat rules can't leave days out, so a skipped day (holiday, "no class") is that one occurrence deleted
    /// after the series is saved, as Calendar does when you delete one occurrence. Undo removes the whole series as before.
    private func removeSkippedDays(of event: EKEvent, _ r: Repeat, first: Date) throws {
        let cal = Calendar.current
        let days = r.activeSkips(first: first, calendar: cal)
        guard !days.isEmpty, let id = event.eventIdentifier, let calendar = event.calendar else { return }
        for day in days {
            let next = cal.date(byAdding: .day, value: 1, to: day)!
            let predicate = store.predicateForEvents(withStart: day, end: next, calendars: [calendar])
            for occurrence in store.events(matching: predicate)
            where occurrence.eventIdentifier == id && cal.isDate(occurrence.occurrenceDate ?? occurrence.startDate, inSameDayAs: day) {
                try store.remove(occurrence, span: .thisEvent, commit: false)
            }
        }
        try store.commit()
    }

    /// History: the event as it is now (nil when it's gone).
    func current(_ event: CalendarEvent) async throws -> CalendarEvent? {
        try await ensureAccess()
        guard let e = try? lookUp(event) else { return nil }
        return Self.describe(e, handle: event.handle)
    }

    func delete(eventID: String) throws {
        guard let event = store.event(withIdentifier: eventID) else { return }
        // A repeating event Speedate added goes as a whole series (Undo).
        try store.remove(event, span: event.hasRecurrenceRules ? .futureEvents : .thisEvent, commit: true)
    }

    // MARK: /move and /delete

    /// The events found by the last search, by handle (memory only; forgotten when the popup closes).
    private var found: [String: EKEvent] = [:]
    /// What a deleted event had besides its title, time, place and notes, so Undo puts back a copy with the same
    /// details (Calendar clears an event's alerts when it's deleted, so they're copied first). Memory only, until used.
    private struct Kept {
        let calendar: EKCalendar?
        let timeZone: TimeZone?
        let url: URL?
        let availability: EKEventAvailability
        let alarms: [EKAlarm]
    }
    private var deleted: [String: Kept] = [:]

    /// Upcoming events in the calendars you can change (not subscriptions or birthdays). Apple doesn't say who owns a
    /// calendar, so only events Calendar marks as organized by someone else get the "not yours" warning.
    func upcoming(_ range: DateInterval) async throws -> [CalendarEvent] {
        try await ensureAccess()
        let calendars = store.calendars(for: .event).filter {
            $0.allowsContentModifications && $0.type != .subscription && $0.type != .birthday
        }
        guard !calendars.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: range.start, end: range.end, calendars: calendars)
        return store.events(matching: predicate).map(remember)
    }

    func forgetFound() {
        found = [:]
    }

    private func remember(_ e: EKEvent) -> CalendarEvent {
        let handle = "\(e.eventIdentifier ?? UUID().uuidString)|\((e.occurrenceDate ?? e.startDate).timeIntervalSince1970)"
        found[handle] = e
        return Self.describe(e, handle: handle)
    }

    private static func describe(_ e: EKEvent, handle: String) -> CalendarEvent {
        let attendees = e.attendees ?? []
        let guests = attendees.filter { !$0.isCurrentUser && $0.participantType != .room && $0.participantType != .resource }.count
        let byOther = e.hasAttendees && !(e.organizer?.isCurrentUser ?? true)
        let cal = Calendar.current
        let end = e.isAllDay ? cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: e.endDate))! : e.endDate!
        let name = e.calendar?.title ?? ""
        return CalendarEvent(id: e.eventIdentifier ?? "", destination: Destination(provider: .apple, calendarID: name, calendarName: name),
                             title: e.title ?? "(No title)", location: e.location ?? "", notes: e.notes ?? "",
                             start: e.isAllDay ? cal.startOfDay(for: e.startDate) : e.startDate, end: end, isAllDay: e.isAllDay,
                             guestCount: guests, isRecurring: e.hasRecurrenceRules || e.isDetached, organizedByOther: byOther,
                             notYours: e.organizer.map { !$0.isCurrentUser } ?? false, handle: handle)
    }

    /// The picked event, found again by its ID (and, for a repeating event, which occurrence), since search
    /// results are forgotten when the popup closes.
    private func lookUp(_ event: CalendarEvent) throws -> EKEvent {
        if let e = found[event.handle] { return e }
        let parts = event.handle.split(separator: "|")
        let occurrence = parts.count == 2 ? Double(parts[1]).map(Date.init(timeIntervalSince1970:)) : nil
        if let e = store.event(withIdentifier: event.id), !e.hasRecurrenceRules, !e.isDetached { return e }
        // One occurrence of a repeating event: look around where it was and where it is now.
        for around in [occurrence, event.start].compactMap({ $0 }) {
            let predicate = store.predicateForEvents(withStart: around.addingTimeInterval(-86_400), end: around.addingTimeInterval(86_400), calendars: nil)
            if let e = store.events(matching: predicate).first(where: {
                $0.eventIdentifier == event.id && (occurrence == nil || $0.occurrenceDate == occurrence || $0.startDate == event.start)
            }) { return e }
        }
        throw NSError(domain: "Speedate", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't find “\(event.title)” any more. Search again."])
    }

    /// Only this event (this occurrence of a repeating one).
    func move(_ event: CalendarEvent, start: Date, end: Date, isAllDay: Bool) async throws -> CalendarEvent {
        let e = try lookUp(event)
        e.isAllDay = isAllDay
        e.startDate = start
        e.endDate = isAllDay ? end.addingTimeInterval(-1) : end  // EventKit's all-day end is within the last day
        try store.save(e, span: .thisEvent, commit: true)
        var moved = Self.describe(e, handle: event.handle)
        moved.isRecurring = event.isRecurring
        return moved
    }

    func delete(_ event: CalendarEvent) async throws {
        let e = try lookUp(event)
        let kept = Kept(calendar: e.calendar, timeZone: e.timeZone, url: e.url, availability: e.availability,
                        alarms: (e.alarms ?? []).map { a in
                            let copy = a.absoluteDate.map(EKAlarm.init(absoluteDate:)) ?? EKAlarm(relativeOffset: a.relativeOffset)
                            copy.structuredLocation = a.structuredLocation
                            copy.proximity = a.proximity
                            return copy
                        })
        try store.remove(e, span: .thisEvent, commit: true)
        deleted[event.handle] = kept
        found[event.handle] = nil
    }

    /// Apple can't bring a deleted event back, so Undo adds a copy (a repeating event's occurrence comes back on its own).
    func restore(_ event: CalendarEvent) async throws -> CalendarEvent {
        let copy = EKEvent(eventStore: store)
        let original = deleted[event.handle]
        copy.calendar = try original?.calendar ?? calendar(named: event.destination.calendarID)
        copy.title = event.title
        copy.location = event.location.isEmpty ? nil : event.location
        copy.notes = event.notes.isEmpty ? nil : event.notes
        copy.isAllDay = event.isAllDay
        copy.startDate = event.start
        copy.endDate = event.isAllDay ? event.end.addingTimeInterval(-1) : event.end
        if let original {
            copy.timeZone = original.timeZone
            copy.url = original.url
            copy.availability = original.availability
            copy.alarms = original.alarms
        }
        try store.save(copy, span: .thisEvent, commit: true)
        deleted[event.handle] = nil
        let handle = "\(copy.eventIdentifier ?? UUID().uuidString)|\(copy.startDate.timeIntervalSince1970)"
        var back = Self.describe(copy, handle: handle)
        back.isRecurring = false
        return back
    }
}
