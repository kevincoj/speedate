import Foundation

/// All-day days moved between time zones: the same calendar days, at midnight in the new zone (Apple Calendar keeps
/// all-day events as moments, so they're rebuilt from the day they were read on).
public enum AllDay {
    public static func days(start: Date, end: Date, from: TimeZone, to: TimeZone) -> (start: Date, end: Date) {
        var a = Calendar(identifier: .gregorian); a.timeZone = from
        var b = Calendar(identifier: .gregorian); b.timeZone = to
        func move(_ d: Date) -> Date { b.date(from: a.dateComponents([.year, .month, .day], from: d)) ?? d }
        return (move(start), move(end))
    }
}

/// The body Google Calendar expects for a new event.
public enum GoogleEventJSON {
    /// `dayZone`: the zone an all-day event's day was read in (its outbox item's), so its date never moves.
    public static func body(for draft: EventDraft, eventID: String, timeZone: TimeZone = .current, dayZone: TimeZone? = nil) -> [String: Any]? {
        guard let start = draft.start, let end = draft.end else { return nil }
        var body: [String: Any] = [
            "id": eventID,
            "summary": draft.calendarTitle,
            "description": draft.notes,
        ]
        if !draft.location.isEmpty { body["location"] = draft.location }

        if draft.isAllDay {
            // All-day events use plain dates; Google's end date is the day *after* the last day.
            let zone = dayZone ?? timeZone
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = zone
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = cal
            f.timeZone = zone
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
