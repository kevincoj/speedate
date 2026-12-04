import XCTest
@testable import SpeedateCore
import SpeedateCases

/// Captured schedules (milestone 6 step 2): typing on a repeating checklist row changes only the schedule,
/// and a schedule with no time starts unticked.
final class CaptureScheduleTests: XCTestCase {
    var cal: Calendar { CaseTable.calendar }
    let parser = QuickAddParser()

    func at(_ text: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = CaseTable.timeZone
        f.dateFormat = "EEE MMM d yyyy h:mm a"
        return f.date(from: text)!
    }
    var now: Date { at("Thu Dec 3 2026 10:00 AM") }

    func captured(_ lines: [String]) -> [CapturedEvent] {
        CaptureExtractor().extract(CaptureCases.layout(lines), now: now, calendar: cal).events
    }
    var lecture: EventDraft { captured(["Lecture: TR 2:00–3:15 PM, Royce 190"])[0].draft }
    func day(_ d: Date?) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = CaseTable.timeZone
        f.dateFormat = "EEE MMM d yyyy h:mm a"
        return d.map(f.string) ?? "-"
    }

    func testCapturedLectureStartsAsAGuess() {
        let d = lecture
        XCTAssertEqual(d.title, "Lecture")
        XCTAssertEqual(d.location, "Royce 190")
        XCTAssertEqual(d.repeats?.startConfidence, .guess)
        XCTAssertEqual(day(d.start), "Thu Dec 3 2026 2:00 PM")
    }

    func testStartingMovesTheStartAndAGuessedEnd() {
        let d = parser.edit(lecture, with: "starting jan 5", now: now, calendar: cal)
        XCTAssertEqual(day(d.start), "Tue Jan 5 2027 2:00 PM")
        XCTAssertEqual(day(d.end), "Tue Jan 5 2027 3:15 PM")
        XCTAssertEqual(d.repeats?.startConfidence, .confident)
        XCTAssertEqual(day(d.repeats?.until), "Thu Mar 11 2027 12:00 AM")  // 10 weeks from Jan 5, still a guess
        XCTAssertEqual(d.repeats?.endConfidence, .guess)
        XCTAssertEqual(d.title, "Lecture")
        XCTAssertEqual(d.location, "Royce 190")
    }

    /// Owner 2026-12-03: "starts jan 2 and ends march 25" moved the start to Mar 30 and renamed the row "Ends".
    func testFirstAndLastDayWrittenAnyWay() {
        for typed in ["from jan 2 until march 25", "from jan 2 to march 25", "jan 2 to march 25", "jan 2 - march 25",
                      "starts jan 2 and ends march 25", "starts jan 2, ends march 25", "begins jan 2 ends march 25"] {
            let d = parser.edit(lecture, with: typed, now: now, calendar: cal)
            XCTAssertEqual(day(d.start), "Tue Jan 5 2027 2:00 PM", typed)
            XCTAssertEqual(day(d.repeats?.until), "Thu Mar 25 2027 12:00 AM", typed)
            XCTAssertEqual(d.repeats?.endConfidence, .confident, typed)
            XCTAssertEqual(d.repeats?.startConfidence, .confident, typed)
            XCTAssertEqual(d.title, "Lecture", typed)
            XCTAssertEqual(d.location, "Royce 190", typed)
        }
    }

    /// Review 2026-12-03: typing a new start or new days on a row dropped the holidays read from the capture.
    func testSkippedDaysSurviveRowTyping() {
        let lines = ["Lecture: MWF 10:00–10:50 AM, Royce 190", "Holiday: Dec 14", "No class Tue Dec 15"]
            .enumerated().map { OCRLine(text: $1, x: 20, y: 20 + Double($0) * 22, width: 400, height: 16) }
        guard let row = CaptureExtractor().extract(lines, now: now, calendar: cal).events.first?.draft, let first = row.start else {
            return XCTFail("no class read")
        }
        func active(_ d: EventDraft) -> [String] { d.repeats.map { r in r.activeSkips(first: d.start!, calendar: cal).map { day($0) } } ?? [] }
        XCTAssertEqual(active(row), ["Mon Dec 14 2026 12:00 AM"], "\(first)")
        XCTAssertEqual(active(parser.edit(row, with: "starting dec 7", now: now, calendar: cal)), ["Mon Dec 14 2026 12:00 AM"])
        XCTAssertEqual(active(parser.edit(row, with: "tth", now: now, calendar: cal)), ["Tue Dec 15 2026 12:00 AM"])
        XCTAssertEqual(active(parser.edit(row, with: "11am", now: now, calendar: cal)), ["Mon Dec 14 2026 12:00 AM"])
    }

    func testUntilChangesOnlyTheEnd() {
        let d = parser.edit(lecture, with: "until mar 12", now: now, calendar: cal)
        XCTAssertEqual(day(d.start), "Thu Dec 3 2026 2:00 PM")
        XCTAssertEqual(day(d.repeats?.until), "Fri Mar 12 2027 12:00 AM")  // as typed, like quick-add
        XCTAssertEqual(d.repeats?.endConfidence, .confident)
        XCTAssertEqual(d.repeats?.startConfidence, .guess)
        XCTAssertEqual(d.repeats?.weekdays, [3, 5])
    }

    func testForWeeks() {
        let d = parser.edit(lecture, with: "for 8 weeks", now: now, calendar: cal)
        XCTAssertEqual(day(d.repeats?.until), "Tue Jan 26 2027 12:00 AM")
        XCTAssertEqual(d.repeats?.endConfidence, .confident)
    }

    func testNewDaysAndTime() {
        let d = parser.edit(lecture, with: "mwf 9am", now: now, calendar: cal)
        XCTAssertEqual(d.repeats?.weekdays, [2, 4, 6])
        XCTAssertEqual(day(d.start), "Fri Dec 4 2026 9:00 AM")
        XCTAssertEqual(d.title, "Lecture")
    }

    /// Review 2026-12-03: a day typed without "starting" left the row half-changed; a new time cut the class to an hour.
    func testAWeekdayChangesTheDaysAndKeepsTheLength() {
        let d = parser.edit(lecture, with: "fri 3pm", now: now, calendar: cal)
        XCTAssertEqual(d.repeats?.weekdays, [6])
        XCTAssertEqual(day(d.start), "Fri Dec 4 2026 3:00 PM")
        XCTAssertEqual(day(d.end), "Fri Dec 4 2026 4:15 PM")
    }

    func testADateIsTheNewStart() {
        let d = parser.edit(lecture, with: "jan 5", now: now, calendar: cal)
        XCTAssertEqual(day(d.start), "Tue Jan 5 2027 2:00 PM")
        XCTAssertEqual(d.repeats?.weekdays, [3, 5])
        XCTAssertEqual(d.repeats?.startConfidence, .confident)
        XCTAssertEqual(day(d.repeats?.until), "Thu Mar 11 2027 12:00 AM")
        XCTAssertEqual(d.repeats?.endConfidence, .guess)
    }

    func testNewDaysWithATimeKeepTheLength() {
        let d = parser.edit(lecture, with: "tue/thu 3pm", now: now, calendar: cal)
        XCTAssertEqual(day(d.start), "Thu Dec 3 2026 3:00 PM")
        XCTAssertEqual(day(d.end), "Thu Dec 3 2026 4:15 PM")
    }

    func testOneOffRowsAreUnchangedByThis() {
        var one = parser.parse("dentist fri 3pm", now: now, calendar: cal)
        one = parser.edit(one, with: "sat 4pm", now: now, calendar: cal)
        XCTAssertNil(one.repeats)
        XCTAssertEqual(day(one.start), "Sat Dec 5 2026 4:00 PM")
    }

    /// Review 2026-12-03: a wrapped table cell joins its row; a chat message tucked under a name doesn't.
    func testWrappedCellsJoinButChatLinesDont() {
        let wrapped = CaptureExtractor.rows(from: [
            OCRLine(text: "Dis 2A", x: 150, y: 100, width: 60, height: 17),
            OCRLine(text: "12pm-12:50pm", x: 590, y: 100, width: 120, height: 17),
            OCRLine(text: "Science Learning", x: 800, y: 84, width: 190, height: 21),
            OCRLine(text: "Center 1020", x: 800, y: 106, width: 110, height: 20),
        ])
        XCTAssertEqual(wrapped.count, 1)
        XCTAssertTrue(wrapped[0].text.contains("Science Learning Center 1020"), wrapped[0].text)
        let chat = CaptureExtractor.rows(from: [
            OCRLine(text: "Sam", x: 20, y: 100, width: 40, height: 18),
            OCRLine(text: "9:41 PM", x: 300, y: 100, width: 60, height: 18),
            OCRLine(text: "lunch tomorrow at noon?", x: 20, y: 115, width: 200, height: 18),
        ])
        XCTAssertEqual(chat.count, 2)
    }

    func testNoTimeStartsUnticked() {
        let events = captured(["Lectures meet Mon/Wed/Fri", "", "Midterm: Thu Feb 4, 11:00 AM–12:15 PM"])
        XCTAssertEqual(events.count, 2)
        let list = Checklist(events: events, now: now, calendar: cal)
        XCTAssertEqual(list.rows.map(\.ticked), [false, true])
    }
}
