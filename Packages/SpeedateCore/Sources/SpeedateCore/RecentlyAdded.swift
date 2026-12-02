import Foundation

/// The menu's "Recently added": the last few events Speedate saved, newest first, each opening the event.
/// Kept in memory only (it starts empty after a restart): the on-disk history holds fingerprints, not titles.
public struct RecentlyAdded {
    public struct Event: Equatable {
        public internal(set) var eventID: String
        public let title: String
        public let start: Date
        public let end: Date
        public let isAllDay: Bool
        public let isDeadline: Bool
        public let destination: Destination
    }

    public static let limit = 5
    public private(set) var items: [Event] = []
    private let timeZone: TimeZone

    public init(timeZone: TimeZone = .current) { self.timeZone = timeZone }

    public mutating func add(_ draft: EventDraft, eventID: String, in destination: Destination) {
        guard let start = draft.start else { return }
        remove(eventID: eventID, in: destination)
        items.insert(Event(eventID: eventID, title: draft.title, start: start, end: draft.end ?? start,
                           isAllDay: draft.isAllDay, isDeadline: draft.isDeadline, destination: destination), at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
    }

    /// Its line, if listed.
    public func entry(eventID: String, in destination: Destination) -> Event? {
        items.first { $0.eventID == eventID && $0.destination == destination }
    }

    /// To the top (a moved event, or one put back by Undo).
    mutating func insert(_ event: Event) {
        remove(eventID: event.eventID, in: event.destination)
        items.insert(event, at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
    }

    /// After Undo.
    public mutating func remove(eventID: String, in destination: Destination) {
        items.removeAll { $0.eventID == eventID && $0.destination == destination }
    }

    /// Calendar names are shown only when the listed events are in more than one calendar.
    public var showsCalendar: Bool {
        Set(items.map { "\($0.destination.provider.rawValue)\u{1F}\($0.destination.calendarID)" }).count > 1
    }

    public func line(for event: Event) -> (title: String, detail: String) {
        var title = event.title.trimmingCharacters(in: .whitespaces)
        if title.isEmpty { title = "Untitled event" }
        if title.count > 40 { title = String(title.prefix(39)).trimmingCharacters(in: .whitespaces) + "…" }

        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        var detail: String
        if event.isAllDay {
            f.dateFormat = "EEE MMM d"
            detail = f.string(from: event.start)
        } else {
            f.dateFormat = "EEE MMM d, h:mm a"
            detail = event.isDeadline ? "due " + f.string(from: event.end) : f.string(from: event.start)
        }
        if showsCalendar { detail += " · " + event.destination.calendarName }
        return (title, detail)
    }

    /// Google: the event's page in the browser. Apple: Calendar's own "show this event" link.
    public static func link(for event: Event) -> URL? { link(eventID: event.eventID, destination: event.destination) }

    /// A calendar's page for one day (a deleted event's bubble). Google only: Apple has no link for a day.
    public static func dayLink(_ date: Date, provider: Destination.Provider, calendar: Calendar = .current) -> URL? {
        guard provider == .google else { return nil }
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return URL(string: "https://calendar.google.com/calendar/r/day/\(c.year!)/\(c.month!)/\(c.day!)")
    }

    public static func link(eventID: String, destination: Destination) -> URL? {
        let event = (eventID: eventID, destination: destination)
        switch event.destination.provider {
        case .google:
            let eid = Data("\(event.eventID) \(event.destination.calendarID)".utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return URL(string: "https://www.google.com/calendar/event?eid=\(eid)")
        case .apple:
            guard let id = event.eventID.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~:"))), !id.isEmpty else { return nil }
            return URL(string: "ical://ekevent/\(id)?method=show&options=more")
        }
    }
}
