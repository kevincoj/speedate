import Foundation
import SpeedateCases
import XCTest
@testable import SpeedateCore

final class RelativeFromDeadlineTests: XCTestCase {
    private let calendar = CaseTable.calendar
    private let otherRows = ["Briefing in 2 days 5pm", "Practice in 3 days 5pm", "Review in a week 5pm"]

    private func day(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func extract(_ lines: [String], now: Date) -> CaptureResult {
        CaptureExtractor().extract(CaptureCases.layout(lines), now: now, calendar: calendar)
    }

    private func checklist(_ text: String, now: Date) -> Checklist {
        let result = extract([text] + otherRows, now: now)
        return Checklist(events: result.events, start: result.bestIndex, now: now, calendar: calendar,
                         questions: result.questions, suggestions: result.suggestions)
    }

    func testAcceptingSuggestedDayKeepsMidnightDeadlineOnItsStatedDay() throws {
        let now = day(12, 6, 18, 30)
        let text = "Assignment due tomorrow 12am"
        var c = checklist(text, now: now)
        let question = try XCTUnwrap(c.questions.firstIndex { $0.kind == .from })
        XCTAssertEqual(c.waitingCount, 4)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertTrue(c.questions[question].answered)
        XCTAssertEqual(c.waitingCount, 0)

        let deadline = try XCTUnwrap(c.rows.first?.draft)
        let stamped = extract(["Sent: Sun Dec 6 2026 6:30 PM", text] + otherRows, now: now)
        let expected = try XCTUnwrap(stamped.events.first?.draft)
        let quick = QuickAddParser().parse(text, now: now, calendar: calendar)
        XCTAssertTrue(deadline.isDeadline)
        XCTAssertFalse(deadline.isAllDay)
        XCTAssertEqual(deadline.end, day(12, 7))
        XCTAssertEqual(deadline.start, day(12, 6, 23, 45))
        XCTAssertEqual(deadline.start, expected.start)
        XCTAssertEqual(deadline.end, expected.end)
        XCTAssertEqual(deadline.start, quick.start)
        XCTAssertEqual(deadline.end, quick.end)
    }

    func testReansweringMovesMidnightDeadlineAndKeepsItsLength() throws {
        var c = checklist("Assignment due tomorrow 12am", now: day(12, 6, 18, 30))
        let question = try XCTUnwrap(c.questions.firstIndex { $0.kind == .from })
        _ = c.handle(.enter)
        for (answer, start, end) in [
            ("Mon Nov 30 2026", day(11, 30, 23, 45), day(12, 1)),
            ("Mon Dec 14 2026", day(12, 14, 23, 45), day(12, 15))
        ] {
            c.focusQuestion(question)
            c.setAnswerText(question, answer)
            _ = c.handle(.enter)
            XCTAssertEqual(c.rows[0].draft.start, start)
            XCTAssertEqual(c.rows[0].draft.end, end)
        }
    }

    func testWrittenZoneResolvesAgainstAnsweredDayAcrossDaylightSaving() throws {
        var c = checklist("Assignment due tomorrow 1am EST", now: day(12, 6, 18, 30))
        let question = try XCTUnwrap(c.questions.firstIndex { $0.kind == .from })
        XCTAssertEqual(c.waitingCount, 4)
        let writtenTime = c.rows[0].draft.writtenTime
        XCTAssertEqual(writtenTime, "1 AM EST")

        for (answer, due) in [
            ("Mon Jul 6 2026", day(7, 6, 22)),
            ("Mon Dec 14 2026", day(12, 14, 22)),
            ("Mon Jul 6 2026", day(7, 6, 22))
        ] {
            c.focusQuestion(question)
            c.setAnswerText(question, answer)
            _ = c.handle(.enter)
            let deadline = c.rows[0].draft
            XCTAssertEqual(deadline.end, due, "1 AM Eastern on the following day: \(answer)")
            XCTAssertEqual(deadline.start, due.addingTimeInterval(-QuickAddParser.deadlineLength))
            XCTAssertTrue(deadline.isDeadline)
            XCTAssertFalse(deadline.isAllDay)
            XCTAssertNil(deadline.pending)
            XCTAssertEqual(deadline.writtenTime, writtenTime)
        }
    }

    func testWrittenZoneResolvesAcrossDifferentLocalDaylightSavingTransitions() throws {
        var c = checklist("Assignment due tomorrow 3am ET", now: day(12, 6, 18, 30))
        let question = try XCTUnwrap(c.questions.firstIndex { $0.kind == .from })
        c.setAnswerText(question, "Sat Mar 7 2026")
        _ = c.handle(.enter)
        // Eastern has switched to daylight time at 3 AM; Los Angeles is still on standard time.
        let due = day(3, 7, 23)
        XCTAssertEqual(c.rows[0].draft.end, due)
        XCTAssertEqual(c.rows[0].draft.start, due.addingTimeInterval(-QuickAddParser.deadlineLength))
    }

    func testWrittenEasternClockFollowsAnsweredSeasonWhenLocalZoneHasNoDaylightSaving() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Phoenix"))
        let now = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 18, minute: 30)))
        let result = CaptureExtractor().extract(CaptureCases.layout(["Assignment due tomorrow 1am EST"] + otherRows),
                                               now: now, calendar: local)
        var c = Checklist(events: result.events, start: result.bestIndex, now: now, calendar: local,
                          questions: result.questions, suggestions: result.suggestions)
        let question = try XCTUnwrap(c.questions.firstIndex { $0.kind == .from })
        c.setAnswerText(question, "Mon Jul 6 2026")
        _ = c.handle(.enter)
        let due = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 7, day: 6, hour: 22)))
        XCTAssertEqual(c.rows[0].draft.end, due)
        XCTAssertEqual(c.rows[0].draft.start, due.addingTimeInterval(-QuickAddParser.deadlineLength))
    }

    func testAfterMidnightCaptureDoesNotApplyItsClockToTheAnsweredDay() throws {
        for hour in [1, 18] {
            let now = day(12, 6, hour, 30)
            for text in ["Assignment due tomorrow 12am", "Assignment due tomorrow 1am", "Meeting tomorrow 1am"] {
                var c = checklist(text, now: now)
                let question = try XCTUnwrap(c.questions.firstIndex { $0.kind == .from })
                _ = c.handle(.enter)
                let expected = QuickAddParser().parse(text, now: day(12, 6, 18, 30), calendar: calendar)
                XCTAssertEqual(c.rows[0].draft.start, expected.start, "\(text), captured at hour \(hour)")
                XCTAssertEqual(c.rows[0].draft.end, expected.end, "\(text), captured at hour \(hour)")

                c.focusQuestion(question)
                c.setAnswerText(question, "Mon Nov 30 2026")
                _ = c.handle(.enter)
                let older = QuickAddParser().parse(text, now: day(11, 30, 18, 30), calendar: calendar)
                XCTAssertEqual(c.rows[0].draft.start, older.start, "\(text), answered with an older day")
                XCTAssertEqual(c.rows[0].draft.end, older.end, "\(text), answered with an older day")
            }
        }
    }
}
