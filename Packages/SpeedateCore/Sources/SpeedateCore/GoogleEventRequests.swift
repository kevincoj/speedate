import Foundation

/// The Google Calendar requests behind "/move" and "/delete". Every change asks Google to notify no one
/// (sendUpdates=none) and names one occurrence, never a whole repeating series.
public enum GoogleEventRequests {
    private static let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
    private static func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s }

    private static func utc(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    /// Path and query (after .../calendar/v3/) listing one calendar's events in a range, occurrences one by one.
    public static func list(calendarID: String, range: DateInterval, pageToken: String?) -> String {
        var c = URLComponents()
        c.queryItems = [
            .init(name: "singleEvents", value: "true"),
            .init(name: "orderBy", value: "startTime"),
            .init(name: "timeMin", value: utc(range.start)),
            .init(name: "timeMax", value: utc(range.end)),
            .init(name: "maxResults", value: "2500"),
            .init(name: "fields", value: "nextPageToken,items(id,status,eventType,summary,location,description,start,end,recurringEventId,recurrence,organizer,attendees)"),
        ] + (pageToken.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
        return "calendars/\(encode(calendarID))/events?\(c.percentEncodedQuery ?? "")"
    }

    /// For PATCH (move, restore) and DELETE of exactly this event or occurrence, telling no one.
    public static func change(_ event: CalendarEvent) -> String {
        "calendars/\(encode(event.destination.calendarID))/events/\(encode(event.id))?sendUpdates=none"
    }

    public static func moveBody(start: Date, end: Date, isAllDay: Bool, timeZone: TimeZone = .current) -> [String: Any] {
        if isAllDay {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = "yyyy-MM-dd"
            // Google's all-day end is the day after the last day, as kept here.
            return ["start": ["date": f.string(from: start)], "end": ["date": f.string(from: end)]]
        }
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime]
        return ["start": ["dateTime": f.string(from: start), "timeZone": timeZone.identifier],
                "end": ["dateTime": f.string(from: end), "timeZone": timeZone.identifier]]
    }

    /// A deleted event (or occurrence) comes back by being marked confirmed again.
    public static let restoreBody: [String: Any] = ["status": "confirmed"]

    /// Path and query for the calendars /move and /delete search: owner access first (Google's "owner" level), then
    /// `ownedCalendars` keeps only the ones that are really yours.
    public static let calendarList = "users/me/calendarList?minAccessRole=owner&maxResults=250"

    public struct OwnedCalendar: Equatable, Sendable {
        public var id: String
        /// What you see in Google Calendar: your own name for it, else its title; never an email address.
        public var name: String
        /// Its colour in Google Calendar ("#33b679"), for the calendar picker.
        public var color: String? = nil
    }

    /// Only calendars you own (owner, 2026-12-02): your main calendar, or one Google records you as the data owner of.
    /// Google's "owner" access level also goes to people a calendar is shared with under "manage sharing", so it isn't
    /// enough. Shared calendars are never requested (Speedate's permission can't read them anyway).
    public static func ownedCalendars(_ data: Data) throws -> [OwnedCalendar] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "Speedate", code: 1, userInfo: [NSLocalizedDescriptionKey: "Google sent something unexpected."])
        }
        let items = root["items"] as? [[String: Any]] ?? []
        let account = (items.first { $0["primary"] as? Bool == true }?["id"] as? String)?.lowercased()
        return items.compactMap { item in
            guard let id = item["id"] as? String, item["accessRole"] as? String == "owner" else { return nil }
            let primary = item["primary"] as? Bool == true
            guard primary || (account != nil && (item["dataOwner"] as? String)?.lowercased() == account) else { return nil }
            var name = (item["summaryOverride"] as? String) ?? (item["summary"] as? String) ?? id
            if name.contains("@") { name = primary ? "Main calendar" : String(name.prefix { $0 != "@" }) }
            return OwnedCalendar(id: id, name: name, color: item["backgroundColor"] as? String)
        }
    }

    public struct Page {
        public var events: [CalendarEvent]
        public var nextPageToken: String?
    }

    public static func parse(_ data: Data, destination: Destination, timeZone: TimeZone = .current) throws -> Page {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "Speedate", code: 1, userInfo: [NSLocalizedDescriptionKey: "Google sent something unexpected."])
        }
        let items = root["items"] as? [[String: Any]] ?? []
        let events = items.compactMap { item -> CalendarEvent? in
            guard let id = item["id"] as? String, item["status"] as? String != "cancelled",
                  !["workingLocation", "birthday"].contains(item["eventType"] as? String ?? ""),
                  let (start, startAllDay) = time(item["start"], timeZone),
                  let (end, _) = time(item["end"], timeZone) else { return nil }
            let attendees = item["attendees"] as? [[String: Any]] ?? []
            let guests = attendees.filter { $0["self"] as? Bool != true && $0["resource"] as? Bool != true }.count
            let organizer = item["organizer"] as? [String: Any]
            return CalendarEvent(id: id, destination: destination, title: item["summary"] as? String ?? "(No title)",
                                 location: item["location"] as? String ?? "", notes: item["description"] as? String ?? "",
                                 start: start, end: end, isAllDay: startAllDay, guestCount: guests,
                                 isRecurring: item["recurringEventId"] != nil || item["recurrence"] != nil,
                                 organizedByOther: organizer != nil && organizer?["self"] as? Bool != true)
        }
        return Page(events: events, nextPageToken: root["nextPageToken"] as? String)
    }

    private static func time(_ value: Any?, _ timeZone: TimeZone) -> (Date, Bool)? {
        guard let dict = value as? [String: Any] else { return nil }
        if let text = dict["dateTime"] as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            if let d = f.date(from: text) { return (d, false) }
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.date(from: text).map { ($0, false) }
        }
        if let text = dict["date"] as? String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = "yyyy-MM-dd"
            return f.date(from: text).map { ($0, true) }
        }
        return nil
    }
}
