import Foundation
import SpeedateCases
import XCTest
@testable import SpeedateCore

/// Made-up capture text exercises the paths that supply a time or resolve an unknown date for many rows.
final class GuessReviewCaptureTests: XCTestCase {
    private let cal = CaseTable.calendar
    private var now: Date {
        cal.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: 10))!
    }

    private func capture(_ text: [String]) -> CaptureResult {
        CaptureExtractor().extract(CaptureCases.layout(text), now: now, calendar: cal)
    }

    private func checklist(_ result: CaptureResult) -> Checklist {
        Checklist(events: result.events, now: now, calendar: cal,
                  questions: result.questions, suggestions: result.suggestions)
    }

    private func beforeClassList() -> CaptureResult {
        capture((11...15).map { "Response \($0 - 10) due Jan \($0) before class" })
    }

    func testBeforeClassFallbackRemainsAStopAfterYearAnswer() {
        let result = beforeClassList()
        XCTAssertEqual(result.events.count, 5)
        XCTAssertEqual(result.questions, [.year])
        var c = checklist(result)
        XCTAssertEqual(c.waitingCount, 5)
        XCTAssertEqual(c.rowsToCheck, 0)
        c.setAnswerText(0, "2027")
        XCTAssertEqual(c.handle(.enter), .none)

        XCTAssertEqual(c.waitingCount, 0)
        XCTAssertTrue(c.rows.allSatisfy { $0.draft.dateConfidence == .confident && $0.draft.isAllDay })
        XCTAssertEqual(c.rowsToCheck, 5)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 5 to check · ⏎ check them")
        XCTAssertFalse(c.hasEdits)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 0)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 5 to check · this one: all day (class time not on the page)")
    }

    func testBeforeClassFallbackSurvivesDayEditButExplicitTimeFixesIt() {
        var c = checklist(beforeClassList())
        c.setAnswerText(0, "2027")
        XCTAssertTrue(c.submitAnswer(0))
        c.focusRows()
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.handle(.character("Jan 18 2027")), .none)
        c.finishEditing()
        XCTAssertEqual(c.rowsToCheck, 5, "a new day doesn't supply the missing class time")
        XCTAssertEqual(c.handle(.character("9am")), .none)
        c.finishEditing()
        XCTAssertFalse(c.rows[0].draft.isAllDay)
        XCTAssertEqual(c.rowsToCheck, 4)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 1)
    }

    func testBeforeClassFallbackRemainsAStopWhenPageSuppliesYear() {
        let result = capture(["[24] Reading deadlines · Winter 2027"]
                             + (11...15).map { "Response \($0 - 10) due Jan \($0) before class" })
        XCTAssertEqual(result.events.count, 5)
        XCTAssertTrue(result.questions.isEmpty)
        XCTAssertTrue(result.events.allSatisfy { $0.draft.dateConfidence == .confident })
        XCTAssertEqual(checklist(result).rowsToCheck, 5)
    }

    func testSharedWorkshopRangeCopiesAMPMGuessToEveryTimedRow() {
        let result = capture(["All workshops 7:00–8:00 in Cedar Hall 2", "Workshop | Date"]
                             + (11...15).map { "Workshop \($0 - 10) | Jan \($0) 2027" })
        XCTAssertEqual(result.events.count, 5)
        XCTAssertEqual(result.events.map { $0.draft.amPMGuessed }, Array(repeating: true, count: 5))
        XCTAssertTrue(result.events.allSatisfy { $0.draft.hasTimeRange })
        var c = checklist(result)
        XCTAssertEqual(c.rowsToCheck, 5)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 5 to check · this one: 7:00 PM–8:00 AM (AM/PM guessed)")
    }

    func testSharedTimeLeavesExplicitTimesAndAllDayExceptionsWithoutStops() {
        let explicit = capture(["All workshops 7:00–8:00 PM in Cedar Hall 2", "Workshop | Date"]
                               + (11...15).map { "Workshop \($0 - 10) | Jan \($0) 2027" })
        XCTAssertEqual(explicit.events.count, 5)
        XCTAssertTrue(explicit.events.allSatisfy { !$0.draft.amPMGuessed && $0.draft.hasTimeRange })
        XCTAssertEqual(checklist(explicit).rowsToCheck, 0)

        let exception = capture(["All workshops 7:00–8:00 in Cedar Hall 2", "Workshop | Date",
                                 "Sketching (all day) | Jan 11 2027"]
                                + (12...15).map { "Workshop \($0 - 10) | Jan \($0) 2027" })
        XCTAssertEqual(exception.events.count, 5)
        XCTAssertTrue(exception.events[0].draft.isAllDay)
        XCTAssertFalse(exception.events[0].draft.amPMGuessed)
        XCTAssertFalse(exception.events[0].draft.hasTimeRange)
        XCTAssertEqual(checklist(exception).rowsToCheck, 4)
    }

    func testSharedDeadlineTimeCopiesAMPMGuess() {
        let result = capture(["Sessions meet 1:00–2:00 PM in Cedar Hall 2.",
                              "Responses are due at 9:00 on the date shown.",
                              "Date | Topic | Due",
                              "Jan 11 2027 | Sketching | Jan 12 2027",
                              "Jan 13 2027 | Shading | Jan 14 2027",
                              "Jan 15 2027 | Lettering | Jan 16 2027"])
        XCTAssertEqual(result.events.count, 6)
        let deadlines = result.events.filter { $0.draft.isDeadline }
        XCTAssertEqual(deadlines.count, 3)
        XCTAssertTrue(deadlines.allSatisfy { $0.draft.amPMGuessed && !$0.draft.hasTimeRange })
        XCTAssertEqual(checklist(result).rowsToCheck, 3)
    }

    func testLineItemsAndOrdinalSentencesKeepAMPMGuessesAndRanges() {
        let stacked = capture((11...15).map { "Practice session Jan \($0) 2027 7–9" })
        XCTAssertEqual(stacked.events.count, 5)
        XCTAssertTrue(stacked.events.allSatisfy { $0.draft.amPMGuessed && $0.draft.hasTimeRange })
        XCTAssertEqual(checklist(stacked).rowsToCheck, 5)

        let ordinal = capture(["The first review session will be Jan 11 2027 at 7. "
                               + "The second will be Jan 12 2027 at 7. "
                               + "The third will be Jan 13 2027 at 7. "
                               + "The fourth will be Jan 14 2027 at 7. "
                               + "The final will be Jan 15 2027 at 7."])
        XCTAssertEqual(ordinal.events.count, 5)
        XCTAssertTrue(ordinal.events.allSatisfy { $0.draft.amPMGuessed && !$0.draft.hasTimeRange })
        XCTAssertEqual(checklist(ordinal).rowsToCheck, 5)
    }

    func testRepeatingRowsKeepAMPMGuessesAfterClassesStartAnswer() {
        let result = capture(["Lecture: Mon 7–9", "Discussion: Tue 7–9", "Lab: Wed 7–9",
                              "Seminar: Thu 7–9", "Office hours: Fri 7–9"])
        XCTAssertEqual(result.events.count, 5)
        XCTAssertTrue(result.events.allSatisfy { $0.draft.amPMGuessed && $0.draft.hasTimeRange })
        var c = checklist(result)
        c.setAnswerText(0, "Jan 11 2027")
        XCTAssertTrue(c.submitAnswer(0))
        c.focusRows()
        XCTAssertEqual(c.rowsToCheck, 5)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertTrue(c.guessReviewFooter?.contains("7:00 PM–9:00 AM (AM/PM guessed)") == true)
    }

    func testBeforeClassUsesAMPMGuessFromMatchingClass() {
        let result = capture(["Classes begin Jan 11 2027", "Last day of instruction Mar 12 2027", "",
                              "Lecture: Mon 7–9", "", "Response due Jan 18 2027 before class", "",
                              "Sketching Jan 19 2027 1pm", "Shading Jan 20 2027 2pm", "Lettering Jan 21 2027 3pm"])
        XCTAssertEqual(result.events.count, 5)
        guard let deadline = result.events.first(where: { $0.draft.isDeadline }) else {
            return XCTFail("missing before-class deadline")
        }
        XCTAssertFalse(deadline.draft.isAllDay)
        XCTAssertTrue(deadline.draft.amPMGuessed)
        XCTAssertFalse(deadline.draft.hasTimeRange)
        var c = checklist(result)
        c.moveCursor(to: 1)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 2 to check · this one: 7:00 PM (AM/PM guessed)")
    }
}
