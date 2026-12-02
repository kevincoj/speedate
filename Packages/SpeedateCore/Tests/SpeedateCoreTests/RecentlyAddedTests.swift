import XCTest
@testable import SpeedateCore

/// The menu's "Recently added" list: what Speedate saved this session, newest first.
final class RecentlyAddedTests: XCTestCase {
    private let la = TimeZone(identifier: "America/Los_Angeles")!
    private let demo = Destination(provider: .apple, calendarID: "Speedate Demo", calendarName: "Speedate Demo")
    private let home = Destination(provider: .apple, calendarID: "Home", calendarName: "Home")
    private let google = Destination(provider: .google, calendarID: "abc123@group.calendar.google.com", calendarName: "Classes")

    private func date(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = la
        return c.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))!
    }
    private func draft(_ title: String, _ start: Date, _ end: Date, deadline: Bool = false, allDay: Bool = false) -> EventDraft {
        var d = EventDraft()
        d.title = title
        d.start = start
        d.end = end
        d.isDeadline = deadline
        d.isAllDay = allDay
        return d
    }
    private func list() -> RecentlyAdded { RecentlyAdded(timeZone: la) }

    func testEmptyUntilSomethingIsAdded() {
        XCTAssertTrue(list().items.isEmpty)
    }

    func testNewestFirstAndKeepsOnlyFive() {
        var r = list()
        for i in 1...7 { r.add(draft("Event \(i)", date(10, i, 9), date(10, i, 10)), eventID: "e\(i)", in: demo) }
        XCTAssertEqual(r.items.map(\.title), ["Event 7", "Event 6", "Event 5", "Event 4", "Event 3"])
    }

    func testUndoRemovesIt() {
        var r = list()
        r.add(draft("Midterm 1", date(10, 23, 11), date(10, 23, 11, 50)), eventID: "a", in: demo)
        r.add(draft("Midterm 2", date(11, 20, 11), date(11, 20, 11, 50)), eventID: "b", in: demo)
        r.remove(eventID: "a", in: demo)
        XCTAssertEqual(r.items.map(\.title), ["Midterm 2"])
        r.remove(eventID: "zzz", in: demo)  // unknown: nothing happens
        XCTAssertEqual(r.items.count, 1)
    }

    func testSameIDInAnotherCalendarIsAnotherEvent() {
        var r = list()
        r.add(draft("A", date(10, 7, 9), date(10, 7, 10)), eventID: "x", in: demo)
        r.add(draft("B", date(10, 8, 9), date(10, 8, 10)), eventID: "x", in: home)
        r.remove(eventID: "x", in: demo)
        XCTAssertEqual(r.items.map(\.title), ["B"])
    }

    func testAddingTheSameEventAgainMovesItToTheTop() {
        var r = list()
        r.add(draft("A", date(10, 7, 9), date(10, 7, 10)), eventID: "a", in: demo)
        r.add(draft("B", date(10, 8, 9), date(10, 8, 10)), eventID: "b", in: demo)
        r.add(draft("A", date(10, 7, 9), date(10, 7, 10)), eventID: "a", in: demo)  // e.g. a retry that found it already saved
        XCTAssertEqual(r.items.map(\.title), ["A", "B"])
    }

    func testLines() {
        var r = list()
        r.add(draft("Midterm 1", date(10, 23, 11), date(10, 23, 11, 50)), eventID: "1", in: demo)
        r.add(draft("Project", date(12, 4, 23, 44), date(12, 4, 23, 59), deadline: true), eventID: "2", in: demo)
        r.add(draft("Reading day", date(12, 5, 0), date(12, 6, 0), allDay: true), eventID: "3", in: demo)
        r.add(draft("", date(10, 7, 19), date(10, 7, 20)), eventID: "4", in: demo)
        XCTAssertEqual(r.items.map { r.line(for: $0).title }, ["Untitled event", "Reading day", "Project", "Midterm 1"])
        XCTAssertEqual(r.items.map { r.line(for: $0).detail },
                       ["Wed Oct 7, 7:00 PM", "Sat Dec 5", "due Fri Dec 4, 11:59 PM", "Fri Oct 23, 11:00 AM"])
    }

    func testCalendarNameOnlyWhenMoreThanOneCalendar() {
        var r = list()
        r.add(draft("Midterm 1", date(10, 23, 11), date(10, 23, 11, 50)), eventID: "1", in: demo)
        r.add(draft("Midterm 2", date(11, 20, 11), date(11, 20, 11, 50)), eventID: "2", in: demo)
        XCTAssertFalse(r.showsCalendar)
        XCTAssertEqual(r.line(for: r.items[0]).detail, "Fri Nov 20, 11:00 AM")

        r.add(draft("Dinner with sam", date(10, 7, 19), date(10, 7, 20)), eventID: "3", in: home)
        XCTAssertTrue(r.showsCalendar)
        XCTAssertEqual(r.items.map { r.line(for: $0).detail },
                       ["Wed Oct 7, 7:00 PM · Home", "Fri Nov 20, 11:00 AM · Speedate Demo", "Fri Oct 23, 11:00 AM · Speedate Demo"])

        // Once the other calendar's event has been undone, the names go again.
        r.remove(eventID: "3", in: home)
        XCTAssertFalse(r.showsCalendar)
    }

    func testOnlyTheFiveShownCountForCalendars() {
        var r = list()
        r.add(draft("Old", date(10, 7, 9), date(10, 7, 10)), eventID: "old", in: home)
        for i in 1...5 { r.add(draft("E\(i)", date(10, 10 + i, 9), date(10, 10 + i, 10)), eventID: "e\(i)", in: demo) }
        XCTAssertFalse(r.showsCalendar)  // "Old" (Home) has dropped off the list
    }

    func testLongTitlesAreShortened() {
        var r = list()
        let long = "Office hours with the teaching assistants for the second half of term"
        r.add(draft(long, date(10, 7, 9), date(10, 7, 10)), eventID: "a", in: demo)
        let title = r.line(for: r.items[0]).title
        XCTAssertLessThanOrEqual(title.count, 40)
        XCTAssertTrue(title.hasSuffix("…"))
    }

    func testLinks() {
        var r = list()
        r.add(draft("Midterm 1", date(10, 23, 11), date(10, 23, 11, 50)), eventID: "AB12:CD-34", in: demo)
        r.add(draft("Dinner", date(10, 7, 19), date(10, 7, 20)), eventID: "spd0a1b2c3", in: google)
        // Google: the event's page (eid = base64url of "<event id> <calendar id>", no padding).
        let eid = Data("spd0a1b2c3 abc123@group.calendar.google.com".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(RecentlyAdded.link(for: r.items[0])?.absoluteString, "https://www.google.com/calendar/event?eid=\(eid)")
        // Apple: Calendar's own link to show an event.
        XCTAssertEqual(RecentlyAdded.link(for: r.items[1])?.absoluteString, "ical://ekevent/AB12:CD-34?method=show&options=more")
    }

    /// Clicking a bubble (owner, 2026-12-02): the event, or for a deleted one its day (Google only; Apple has no day link).
    func testBubbleLinks() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let day = cal.date(from: DateComponents(year: 2026, month: 10, day: 9, hour: 15))!
        let google = Destination(provider: .google, calendarID: "me@example.com", calendarName: "Main calendar")
        let apple = Destination(provider: .apple, calendarID: "Home", calendarName: "Home")
        XCTAssertEqual(RecentlyAdded.dayLink(day, provider: .google, calendar: cal)?.absoluteString, "https://calendar.google.com/calendar/r/day/2026/10/9")
        XCTAssertNil(RecentlyAdded.dayLink(day, provider: .apple, calendar: cal))
        XCTAssertEqual(RecentlyAdded.link(eventID: "abc", destination: apple)?.absoluteString, "ical://ekevent/abc?method=show&options=more")
        XCTAssertTrue(RecentlyAdded.link(eventID: "abc", destination: google)?.absoluteString.hasPrefix("https://www.google.com/calendar/event?eid=") ?? false)
    }
}
