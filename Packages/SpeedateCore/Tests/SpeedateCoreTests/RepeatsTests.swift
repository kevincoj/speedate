import XCTest
@testable import SpeedateCore
import SpeedateCases

/// What a repeating event sends to the calendars, and that saved events without one still load.
final class RepeatsTests: XCTestCase {
    let parser = QuickAddParser()
    var cal: Calendar { CaseTable.calendar }

    func parse(_ text: String) -> EventDraft { parser.parse(text, now: CaseTable.now, calendar: cal) }

    func testGoogleRuleForAClassEndsAtTheEndOfItsLastDayInUTC() {
        let d = parse("math 61 lecture mwf 10–10:50")
        // Last one Mon Feb 8 2027: the end of that day in Los Angeles is 07:59:59 the next morning in UTC.
        XCTAssertEqual(d.repeats?.rrule(allDay: false, calendar: cal), "RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR;UNTIL=20270209T075959Z")
        let body = GoogleEventJSON.body(for: d, eventID: "x", timeZone: CaseTable.timeZone)
        XCTAssertEqual(body?["recurrence"] as? [String], ["RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR;UNTIL=20270209T075959Z"])
    }

    func testGoogleRulesForOtherShapes() {
        XCTAssertEqual(parse("gym every friday 7am").repeats?.rrule(allDay: false, calendar: cal), "RRULE:FREQ=WEEKLY;BYDAY=FR")
        XCTAssertEqual(parse("team sync every other week tue 3pm").repeats?.rrule(allDay: false, calendar: cal),
                       "RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU")
        XCTAssertEqual(parse("standup daily 9am until dec 11").repeats?.rrule(allDay: false, calendar: cal),
                       "RRULE:FREQ=DAILY;UNTIL=20261212T075959Z")
        // All-day: the end is a plain date.
        let plants = parse("water plants every sunday until dec 27")
        XCTAssertTrue(plants.isAllDay)
        XCTAssertEqual(plants.repeats?.rrule(allDay: true, calendar: cal), "RRULE:FREQ=WEEKLY;BYDAY=SU;UNTIL=20261227")
    }

    /// Owner 2026-12-03: holidays and "no class" days are left out of the series.
    func testSkippedDaysGoToGoogleAndTheRepeatsLine() {
        var d = parse("math 61 lecture mwf 10–10:50")  // first Wed Dec 2, until Mon Feb 8 2027
        let jan18 = cal.date(from: DateComponents(year: 2027, month: 1, day: 18))!
        let jan19 = cal.date(from: DateComponents(year: 2027, month: 1, day: 19))!  // a Tuesday: not a class day
        d.repeats?.skips = [jan18, jan19]
        XCTAssertEqual(d.repeats?.exdate(allDay: false, first: d.start!, calendar: cal), "EXDATE;TZID=America/Los_Angeles:20270118T100000")
        let body = GoogleEventJSON.body(for: d, eventID: "x", timeZone: CaseTable.timeZone)
        XCTAssertEqual(body?["recurrence"] as? [String], ["RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR;UNTIL=20270209T075959Z",
                                                          "EXDATE;TZID=America/Los_Angeles:20270118T100000"])
        XCTAssertEqual(d.repeats?.pieces(first: d.start, now: CaseTable.now, calendar: cal).last?.text, "skips Mon Jan 18, 2027")
        // All-day: dates only.
        var plants = parse("water plants every monday until feb 1")
        plants.repeats?.skips = [jan18]
        XCTAssertEqual(plants.repeats?.exdate(allDay: true, first: plants.start!, calendar: cal), "EXDATE;VALUE=DATE:20270118")
        // Nothing skipped: no EXDATE line.
        XCTAssertEqual((GoogleEventJSON.body(for: parse("gym every friday 7am"), eventID: "x")?["recurrence"] as? [String])?.count, 1)
    }

    func testOneOffEventsSendNoRule() {
        XCTAssertNil(GoogleEventJSON.body(for: parse("dinner with sam tmr 7pm"), eventID: "x")?["recurrence"])
    }

    func testPopupWording() {
        let r = parse("math 61 lecture mwf 10–10:50").repeats!
        XCTAssertEqual(r.daysText(calendar: cal), "Mon, Wed, Fri")
        XCTAssertEqual(r.endText(now: CaseTable.now, calendar: cal), "until Mon Feb 8, 2027")
        XCTAssertEqual(parse("standup weekdays 9am").repeats?.daysText(calendar: cal), "weekdays")
        XCTAssertEqual(parse("gym every friday 7am").repeats?.daysText(calendar: cal), "every Friday")
        XCTAssertEqual(parse("journal daily 10pm").repeats?.daysText(calendar: cal), "every day")
        XCTAssertEqual(parse("team sync every other week tue 3pm").repeats?.daysText(calendar: cal), "every other week: Tuesday")
        XCTAssertEqual(parse("gym every friday 7am").repeats?.endText(now: CaseTable.now, calendar: cal), "no end date")
    }

    /// Review 2026-12-03: day letters with no time gave a date with no place in the text, and sorting crashed.
    /// Capture, row edits and /move call the date reading directly, so it's checked there too.
    func testDayLettersWithoutATimeDontCrashTheDateReading() {
        let finder = DateFinder(screenText: true)
        for text in ["ft meeting fri 2pm", "mr smith meeting fri 3pm", "Lecture MWF\nMidterm Fri Oct 23", "TTh section, final Mon Dec 7 11:30am"] {
            let hits = finder.find(in: text, now: CaseTable.now, calendar: cal)
            XCTAssertTrue(hits.allSatisfy { !$0.ranges.isEmpty }, text)
        }
        XCTAssertTrue(finder.find(in: "ft meeting fri 2pm", now: CaseTable.now, calendar: cal).count == 1)
    }

    func testSavedEventsFromBeforeRepeatsStillLoad() throws {
        // An outbox entry written before repeats existed has no "repeats" key.
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(parse("dinner tmr 7pm"))) as! [String: Any]
        old.removeValue(forKey: "repeats")
        let decoded = try JSONDecoder().decode(EventDraft.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(decoded.repeats)
        // And a repeating one round-trips.
        let d = parse("physics lab tth 2pm for 8 weeks")
        XCTAssertEqual(try JSONDecoder().decode(EventDraft.self, from: JSONEncoder().encode(d)).repeats, d.repeats)
    }
}
