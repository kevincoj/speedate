import Foundation
import SpeedateCases
import XCTest
@testable import SpeedateCore

final class RelativeFromDSTDeadlineTests: XCTestCase {
    func testUnzonedDueClockMovesFromSpringTransitionToAnsweredDay() throws {
        let calendar = CaseTable.calendar
        func day(_ date: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 3, day: date, hour: hour, minute: minute))!
        }
        let now = day(7, 18, 30)
        let result = CaptureExtractor().extract(CaptureCases.layout([
            "Assignment due tomorrow 3am", "Briefing in 2 days 5pm",
            "Practice in 3 days 5pm", "Review in a week 5pm"
        ]), now: now, calendar: calendar)
        var checklist = Checklist(events: result.events, start: result.bestIndex, now: now, calendar: calendar,
                                  questions: result.questions, suggestions: result.suggestions)
        let question = try XCTUnwrap(checklist.questions.firstIndex { $0.kind == .from })
        checklist.setAnswerText(question, "Mon Mar 9 2026")
        _ = checklist.handle(.enter)
        XCTAssertEqual(checklist.rows[0].draft.end, day(10, 3))
        XCTAssertEqual(checklist.rows[0].draft.start, day(10, 2, 45))
        XCTAssertFalse(checklist.rows[0].isWaiting)
    }
}
