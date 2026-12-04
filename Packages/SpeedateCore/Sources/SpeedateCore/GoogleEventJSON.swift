import Foundation

/// The body Google Calendar expects for a new event.
public enum GoogleEventJSON {
    public static func body(for draft: EventDraft, eventID: String, timeZone: TimeZone = .current) -> [String: Any]? {
        guard let start = draft.start, let end = draft.end else { return nil }
        var body: [String: Any] = [
            "id": eventID,
            "summary": draft.title.isEmpty ? "Untitled event" : draft.title,
            "description": draft.notes,
        ]
        if !draft.location.isEmpty { body["location"] = draft.location }

        if draft.isAllDay {
            // All-day events use plain dates; Google's end date is the day *after* the last day.
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = cal
            f.timeZone = timeZone
            f.dateFormat = "yyyy-MM-dd"
            let lastDay = max(cal.startOfDay(for: start), cal.startOfDay(for: end))
            let exclusiveEnd = cal.date(byAdding: .day, value: 1, to: lastDay)!
            body["start"] = ["date": f.string(from: cal.startOfDay(for: start))]
            body["end"] = ["date": f.string(from: exclusiveEnd)]
        } else {
            let f = ISO8601DateFormatter()
            f.timeZone = timeZone
            f.formatOptions = [.withInternetDateTime]
            body["start"] = ["dateTime": f.string(from: start), "timeZone": timeZone.identifier]
            body["end"] = ["dateTime": f.string(from: end), "timeZone": timeZone.identifier]
        }
        if let repeats = draft.repeats {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            body["recurrence"] = [repeats.rrule(allDay: draft.isAllDay, calendar: cal)]
                + [repeats.exdate(allDay: draft.isAllDay, first: start, calendar: cal)].compactMap { $0 }  // skipped days
        }
        return body
    }
}
