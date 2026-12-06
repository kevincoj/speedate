import Foundation

/// An event already in your calendar, as found by "/move" and "/delete". Read when you type a command and kept in
/// memory only while the popup is open.
public struct CalendarEvent: Equatable, Sendable, Codable {
    /// Google: the event's ID (an occurrence of a repeating event has its own). Apple: the event identifier.
    public var id: String
    public var destination: Destination
    public var title: String
    public var location: String
    public var notes: String
    public var start: Date
    /// For all-day events: midnight after the last day.
    public var end: Date
    public var isAllDay: Bool
    /// People invited other than you (rooms don't count).
    public var guestCount: Int
    public var isRecurring: Bool
    /// An invitation someone else organized: left out of searches.
    public var organizedByOther: Bool
    /// On a calendar that isn't yours (shared with you): the popup warns before changing it.
    public var notYours: Bool
    /// The app's own way back to the event (e.g. which Apple occurrence); not shown.
    public var handle: String

    public init(id: String, destination: Destination, title: String, location: String = "", notes: String = "",
                start: Date, end: Date, isAllDay: Bool = false, guestCount: Int = 0, isRecurring: Bool = false,
                organizedByOther: Bool = false, notYours: Bool = false, handle: String = "") {
        self.id = id
        self.destination = destination
        self.title = title
        self.location = location
        self.notes = notes
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.guestCount = guestCount
        self.isRecurring = isRecurring
        self.organizedByOther = organizedByOther
        self.notYours = notYours
        self.handle = handle
    }

    /// The same event, wherever its times move to.
    var key: String { "\(destination.provider.rawValue)\u{1F}\(destination.calendarID)\u{1F}\(id)\u{1F}\(handle)" }

    /// "Wed Nov 18, 9:00–9:50 AM" or "Tue Oct 20, all day" (the year only when it isn't this year's).
    public func whenText(now: Date, calendar: Calendar = .current) -> String {
        WhenFormatter.string(for: When(start: start, end: isAllDay ? start : end, isAllDay: isAllDay, isDeadline: false, confidence: .confident),
                             now: now, calendar: calendar)
    }
}

/// What "/move" and "/delete" ask a calendar to do. Implemented by the app for Google and Apple.
@MainActor
public protocol CalendarEditing: AnyObject {
    /// Moves just this event (one occurrence of a repeating event), telling no one.
    func move(_ event: CalendarEvent, start: Date, end: Date, isAllDay: Bool) async throws -> CalendarEvent
    /// Deletes just this event (one occurrence), telling no one.
    func delete(_ event: CalendarEvent) async throws
    /// Puts a deleted event back (Google: the same event; Apple: a copy).
    func restore(_ event: CalendarEvent) async throws -> CalendarEvent
}
