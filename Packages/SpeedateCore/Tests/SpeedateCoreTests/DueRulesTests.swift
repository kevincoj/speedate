import SpeedateCases
import XCTest
@testable import SpeedateCore

/// Accuracy step 2 (owner's plan 2026-12-05): deadline titles start with "Due: "; a deadline with no time is a date-only
/// all-day event that stays on its day even when the Mac's time zone changes before it's sent; "11:59 PM ET" keeps its
/// original wording. All titles are made up.
final class DueRulesTests: XCTestCase {
    private let cal = CaseTable.calendar
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 21))! }
    private func parse(_ text: String) -> EventDraft { QuickAddParser().parse(text, now: now, calendar: cal) }

    func testDeadlineTitlesStartWithDue() {
        XCTAssertEqual(parse("ps 3 due fri").calendarTitle, "Due: Ps 3")
        XCTAssertEqual(parse("essay due fri 11:59pm").calendarTitle, "Due: Essay")
        XCTAssertEqual(parse("dinner fri 7pm").calendarTitle, "Dinner", "not a deadline")
        var d = parse("ps 3 due fri"); d.title = "Due: PS 3"
        XCTAssertEqual(d.calendarTitle, "Due: PS 3", "never twice")
        d.title = ""
        XCTAssertEqual(d.calendarTitle, "Due: Untitled")
        let body = GoogleEventJSON.body(for: parse("ps 3 due fri"), eventID: "x", timeZone: CaseTable.timeZone)
        XCTAssertEqual(body?["summary"] as? String, "Due: Ps 3")
    }

    func testDateOnlyDeadlineKeepsItsDayAcrossTimeZones() throws {
        let d = parse("ps 3 due fri")
        XCTAssertTrue(d.isAllDay && d.isDeadline)
        let la = CaseTable.timeZone
        for elsewhere in ["Asia/Tokyo", "Pacific/Honolulu", "Europe/London", "Pacific/Kiritimati"] {
            let there = try XCTUnwrap(TimeZone(identifier: elsewhere))
            // Read in LA, sent after travelling: Google gets the same date.
            let body = try XCTUnwrap(GoogleEventJSON.body(for: d, eventID: "x", timeZone: there, dayZone: la))
            XCTAssertEqual((body["start"] as? [String: String])?["date"], "2026-12-04", elsewhere)
            XCTAssertEqual((body["end"] as? [String: String])?["date"], "2026-12-05", elsewhere)
            // Apple: the same day's midnight in the new zone.
            let moved = AllDay.days(start: d.start!, end: d.end!, from: la, to: there)
            var c = Calendar(identifier: .gregorian); c.timeZone = there
            XCTAssertEqual(c.dateComponents([.year, .month, .day, .hour], from: moved.start), DateComponents(year: 2026, month: 12, day: 4, hour: 0), elsewhere)
            XCTAssertEqual(c.dateComponents([.day], from: moved.end).day, cal.dateComponents([.day], from: d.end!).day, elsewhere)
        }
    }

    func testOutboxRemembersTheZoneItWasReadIn() throws {
        let item = OutboxItem(draft: parse("ps 3 due fri"), sourceText: "ps 3 due fri", destination: Destination(provider: .apple, calendarID: "x", calendarName: "X"))
        XCTAssertEqual(item.timeZone, TimeZone.current.identifier)
        // Older outbox files have no zone: still readable.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as! [String: Any]
        json["timeZone"] = nil
        let old = try JSONDecoder().decode(OutboxItem.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.timeZone)
    }

    func testWrittenTimeIsKept() {
        let d = parse("essay due fri 11:59pm ET")
        XCTAssertEqual(d.writtenTime, "11:59 PM ET")
        XCTAssertTrue(d.notes.hasPrefix("Due 11:59 PM ET (as written)"), d.notes)
        XCTAssertNil(parse("essay due fri 11:59pm").writtenTime)
        XCTAssertEqual(parse("lab fri 2-4pm ET").writtenTime, "2–4 PM ET", "a range keeps both ends (review 2026-12-06)")
    }
}
