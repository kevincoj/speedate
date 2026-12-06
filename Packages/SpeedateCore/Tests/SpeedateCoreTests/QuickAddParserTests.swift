import XCTest
@testable import SpeedateCore

/// Apple's date detector always resolves relative dates ("thurs") against the real clock,
/// so these tests use the real "now" and check shape (weekday, hour, length) rather than fixed dates.
final class QuickAddParserTests: XCTestCase {
    let parser = QuickAddParser()
    let cal = Calendar.current
    /// Today at noon: real date, but a fixed time of day so results don't depend on when the checks run (e.g. after midnight).
    var now: Date { cal.date(bySettingHour: 12, minute: 0, second: 0, of: Date())! }

    private func parse(_ s: String) -> EventDraft { parser.parse(s, now: now, calendar: cal) }
    /// Examples that name a fixed date ("Thu Dec 4") are read on the phrase table's day, Mon Nov 30 2026: against the
    /// real clock they expire once that date has passed.
    private var fixedNow: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12))! }
    private func parseFixed(_ s: String) -> EventDraft { parser.parse(s, now: fixedNow, calendar: cal) }
    private func hour(_ d: Date?) -> Int { cal.component(.hour, from: d!) }
    private func minute(_ d: Date?) -> Int { cal.component(.minute, from: d!) }
    private func weekday(_ d: Date?) -> Int { cal.component(.weekday, from: d!) }
    private func month(_ d: Date?) -> Int { cal.component(.month, from: d!) }
    private func dayOfMonth(_ d: Date?) -> Int { cal.component(.day, from: d!) }
    private func assertUpcoming(_ d: Date?, within days: Int = 8, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(d, file: file, line: line)
        guard let d else { return }
        XCTAssertGreaterThanOrEqual(d, cal.startOfDay(for: now), "date is in the past", file: file, line: line)
        XCTAssertLessThan(d, now.addingTimeInterval(Double(days) * 86400), "date is too far ahead", file: file, line: line)
    }

    // MARK: The brief's examples

    func testOfficeHoursExample() {
        let d = parse("math 27b office hours thurs 3-4pm ms 4120")
        XCTAssertEqual(d.title, "Math 27b office hours")
        XCTAssertEqual(d.titleConfidence, .guess)
        XCTAssertEqual(d.location, "MS 4120")
        XCTAssertEqual(weekday(d.start), 5)
        XCTAssertEqual(hour(d.start), 15)
        XCTAssertEqual(hour(d.end), 16)
        XCTAssertFalse(d.isAllDay)
        XCTAssertFalse(d.isDeadline)
        assertUpcoming(d.start)
    }

    func testCanvasDeadlineExample() {
        let d = parseFixed("PS6 due Thu Dec 4, 11:59pm")
        XCTAssertEqual(d.title, "PS6")
        XCTAssertEqual(d.titleConfidence, .confident)
        XCTAssertTrue(d.isDeadline)
        XCTAssertEqual(month(d.end), 12)
        XCTAssertEqual(dayOfMonth(d.end), 4)
        XCTAssertEqual(hour(d.end), 23)
        XCTAssertEqual(minute(d.end), 59)
        XCTAssertEqual(d.end!.timeIntervalSince(d.start!), 15 * 60)
        XCTAssertGreaterThanOrEqual(d.start!, cal.startOfDay(for: fixedNow))
        XCTAssertEqual(d.location, "")
    }

    func testBBQParagraph() {
        let text = "We're hosting a BBQ for the Habitat charity! It will take place on Saturday, Dec 6 from 12–3pm. We're looking to have it at Sunset Park. Posted Nov 28."
        let d = parseFixed(text)
        XCTAssertEqual(month(d.start), 12)
        XCTAssertEqual(dayOfMonth(d.start), 6)
        XCTAssertEqual(hour(d.start), 12)
        XCTAssertEqual(hour(d.end), 15)
        XCTAssertEqual(d.location, "Sunset Park")
        XCTAssertFalse(d.isDeadline)
        XCTAssertTrue(d.notes.hasPrefix(text), "full paragraph must be in notes")
        // Quick-add has no paragraph title rules (those come with screen capture); it must still produce something.
        XCTAssertFalse(d.title.isEmpty)
    }

    // MARK: Dates and times

    func testTimeRange() {
        let d = parse("coffee wed 10-11am")
        XCTAssertEqual(d.title, "Coffee")
        XCTAssertEqual(weekday(d.start), 4)
        XCTAssertEqual(hour(d.start), 10)
        XCTAssertEqual(hour(d.end), 11)
    }

    func testRangeWithMinutes() {
        let d = parse("midterm 12/10 2pm-3:15pm")
        XCTAssertEqual(d.title, "Midterm")
        XCTAssertEqual(hour(d.start), 14)
        XCTAssertEqual(hour(d.end), 15)
        XCTAssertEqual(minute(d.end), 15)
    }

    func testNoEndTimeIsOneHour() {
        let d = parse("dinner fri 7pm")
        XCTAssertEqual(d.title, "Dinner")
        XCTAssertEqual(weekday(d.start), 6)
        XCTAssertEqual(hour(d.start), 19)
        XCTAssertEqual(d.end!.timeIntervalSince(d.start!), 3600)
    }

    func testNoTimeIsAllDay() {
        let d = parse("midterm dec 10")
        XCTAssertEqual(d.title, "Midterm")
        XCTAssertTrue(d.isAllDay)
        XCTAssertEqual(d.start, cal.startOfDay(for: d.start!))
        XCTAssertEqual(dayOfMonth(d.start), 10)
    }

    func testTomorrowAtNoon() {
        let d = parse("meeting tomorrow at noon")
        XCTAssertEqual(d.title, "Meeting")
        XCTAssertEqual(hour(d.start), 12)
        XCTAssertFalse(d.isAllDay)
        XCTAssertTrue(cal.isDateInTomorrow(d.start!))
    }

    func testThisFridayAtSeven() {
        let d = parse("party this Friday at 7")
        XCTAssertEqual(d.title, "Party")
        XCTAssertEqual(weekday(d.start), 6)
        XCTAssertEqual(hour(d.start), 19)
    }

    // Past dates without a year: covered by tests/parser-cases.txt (needs a fixed "now").

    func testExplicitYearIsKept() {
        let d = parse("graduation june 12 2027 10am")
        XCTAssertEqual(cal.component(.year, from: d.start!), 2027)
        XCTAssertEqual(d.title, "Graduation")
    }

    /// A time with am/pm and no date: its next occurrence, and sure (explicit am/pm is always sure).
    func testTimeWithoutDateIsUpcomingAndSure() {
        let d = parse("call mom 11:30pm")
        XCTAssertEqual(d.title, "Call mom")
        XCTAssertEqual(d.dateConfidence, .confident)
        XCTAssertGreaterThan(d.start!, now.addingTimeInterval(-3600))
    }

    func testWeekdayThatDoesNotMatchDateIsAGuess() {
        // Find a month/day whose real weekday is NOT Monday, then claim it is Monday.
        var probe = cal.date(byAdding: .day, value: 10, to: now)!
        while weekday(probe) == 2 { probe = cal.date(byAdding: .day, value: 1, to: probe)! }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        let d = parse("seminar Monday, \(f.string(from: probe)) 2pm")
        XCTAssertEqual(d.dateConfidence, .guess)
        XCTAssertEqual(dayOfMonth(d.start), dayOfMonth(probe))
    }

    func testNoDateLeavesDateUnknown() {
        let d = parse("buy groceries")
        XCTAssertNil(d.start)
        XCTAssertEqual(d.dateConfidence, .unknown)
        XCTAssertFalse(d.canSave)
        XCTAssertEqual(d.title, "Buy groceries")
    }

    func testEmptyInput() {
        let d = parse("   ")
        XCTAssertNil(d.start)
        XCTAssertEqual(d.title, "")
        XCTAssertEqual(d.titleConfidence, .unknown)
    }

    // MARK: Deadlines

    func testDeadlineWithoutTimeIsAllDayDeadline() {
        let d = parse("essay due friday")
        XCTAssertEqual(d.title, "Essay")
        XCTAssertTrue(d.isDeadline)
        XCTAssertTrue(d.isAllDay)
        XCTAssertEqual(weekday(d.start), 6)
    }

    func testSubmitBy() {
        let d = parse("lab report submit by 12/5 5pm")
        XCTAssertEqual(d.title, "Lab report")
        XCTAssertTrue(d.isDeadline)
        XCTAssertEqual(hour(d.end), 17)
    }

    func testByTimeIsDeadline() {
        let d = parse("turn in hw 3 by 11:59pm friday")
        XCTAssertTrue(d.isDeadline)
        XCTAssertEqual(d.title, "Hw 3")
        XCTAssertEqual(hour(d.end), 23)
        XCTAssertEqual(weekday(d.end), 6)
    }

    func testWordByAloneIsNotDeadline() {
        let d = parse("stop by the lab fri 2pm")
        XCTAssertFalse(d.isDeadline)
    }

    // MARK: Locations

    func testAtSign() {
        let d = parse("study group sun 2pm @ powell library")
        XCTAssertEqual(d.location, "Powell Library")
        XCTAssertEqual(d.title, "Study group")
    }

    func testRoomAfterIn() {
        let d = parse("cs 161 lecture mon 10am in Royce 190")
        XCTAssertEqual(d.location, "Royce 190")
        XCTAssertEqual(d.title, "Cs 161 lecture")
    }

    func testCourseCodeIsNotALocation() {
        let d = parse("cs 161 midterm dec 9 8am")
        XCTAssertEqual(d.location, "")
        XCTAssertEqual(d.title, "Cs 161 midterm")
    }

    func testCapitalizedAfterAtIsAGuess() {
        let d = parse("coffee with Sam fri 3pm at Blue Bottle")
        XCTAssertEqual(d.location, "Blue Bottle")
        XCTAssertEqual(d.locationConfidence, .guess)
        XCTAssertEqual(d.title, "Coffee with Sam")
    }

    func testYearIsNotARoomNumber() {
        let d = parse("conference dec 4 2027")
        XCTAssertEqual(d.location, "")
    }

    // MARK: Notes

    func testNotesKeepFullText() {
        let d = parse("math 27b office hours thurs 3-4pm ms 4120")
        XCTAssertTrue(d.notes.hasPrefix("math 27b office hours thurs 3-4pm ms 4120"))
        XCTAssertTrue(d.notes.contains("Quick-added with Speedate on"))
    }
}

final class WhenRoundTripTests: XCTestCase {
    let parser = QuickAddParser()
    let cal = Calendar.current

    /// Whatever the When field shows must read back as the same event.
    func testRoundTrips() {
        for text in ["coffee wed 10-11am", "dinner fri 7pm", "PS6 due Thu Dec 4, 11:59pm", "midterm dec 10",
                     "essay due friday", "graduation june 12 2027 10am", "lab 12/3 11am-1:30pm", "late show sat 11pm"] {
            let d = parser.parse(text, now: Date(), calendar: cal)
            let shown = WhenFormatter.string(for: d.when, calendar: cal)
            let back = parser.parseWhen(shown, calendar: cal)
            XCTAssertEqual(back?.start, d.start, "start changed for “\(text)” shown as “\(shown)”")
            XCTAssertEqual(back?.end, d.end, "end changed for “\(text)” shown as “\(shown)”")
            XCTAssertEqual(back?.isAllDay, d.isAllDay, "all-day changed for “\(shown)”")
            XCTAssertEqual(back?.isDeadline, d.isDeadline, "deadline changed for “\(shown)”")
        }
    }

    func testFormats() {
        let start = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 15))!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 9))!
        let when = When(start: start, end: start.addingTimeInterval(3600), isAllDay: false, isDeadline: false, confidence: .confident)
        XCTAssertEqual(WhenFormatter.string(for: when, now: now, calendar: cal), "Thu Dec 3, 3:00–4:00 PM")

        let deadline = When(start: start, end: start.addingTimeInterval(900), isAllDay: false, isDeadline: true, confidence: .confident)
        XCTAssertEqual(WhenFormatter.string(for: deadline, now: now, calendar: cal), "Due Thu Dec 3, 3:15 PM")

        let day = cal.startOfDay(for: start)
        XCTAssertEqual(WhenFormatter.string(for: When(start: day, end: day, isAllDay: true, isDeadline: false, confidence: .confident), now: now, calendar: cal),
                       "Thu Dec 3, all day")
    }

    func testUnreadableWhenIsNil() {
        XCTAssertNil(parser.parseWhen("whenever"))
    }
}
