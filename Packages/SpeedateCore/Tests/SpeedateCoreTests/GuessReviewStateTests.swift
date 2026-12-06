import Foundation
import SpeedateCases
import XCTest
@testable import SpeedateCore

final class GuessReviewStateTests: XCTestCase {
    private let cal = CaseTable.calendar
    private var now: Date { date(1, 4, 10) }

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))!
    }

    private func list(waiting: Bool = false, amPMGuessed: Bool = false) -> Checklist {
        let events = (0..<5).map { i in
            var draft = EventDraft()
            draft.title = "Practice session \(i + 1)"
            draft.start = date(1, 18 + i, 19)
            draft.end = date(1, 18 + i, 20)
            draft.dateConfidence = .confident
            if i == 0 {
                draft.amPMGuessed = amPMGuessed
                draft.repeats = Repeat(weekdays: [2], until: date(3, 22), endConfidence: .guess)
                if waiting {
                    draft.repeats?.startConfidence = .guess
                    draft.pending = PendingDate(.classesStart, from: draft, calendar: cal)
                }
            }
            return CapturedEvent(draft: draft, isPast: false, reference: nil)
        }
        return Checklist(events: events, now: now, calendar: cal, questions: waiting ? [.termStart] : [])
    }

    private func checkFirstRow(_ c: inout Checklist) {
        c.focusRows()
        c.moveCursor(to: 0)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 0)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.rowsToCheck, 0)
    }

    private func edit(_ text: String, in c: inout Checklist) {
        c.moveCursor(to: 0)
        XCTAssertEqual(c.handle(.character(text)), .none)
        c.finishEditing()
    }

    func testChangedClassesStartAnswerReopensCheckedRepeatEnd() {
        var c = list(waiting: true)
        c.setAnswerText(0, "Jan 18 2027")
        XCTAssertTrue(c.submitAnswer(0))
        checkFirstRow(&c)

        c.setAnswerText(0, "Jan 25 2027")
        XCTAssertTrue(c.submitAnswer(0))

        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(3, 29))
        XCTAssertEqual(c.rows[0].draft.repeats?.endConfidence, .guess)
        XCTAssertEqual(c.rowsToCheck, 1)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 1 to check · ⏎ check them")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 0)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 1 to check · this one: repeats until Mon Mar 29 (end date guessed)")
    }

    func testUnchangedClassesStartAnswerKeepsRepeatEndChecked() {
        var c = list(waiting: true)
        c.setAnswerText(0, "Jan 18 2027")
        XCTAssertTrue(c.submitAnswer(0))
        checkFirstRow(&c)

        XCTAssertTrue(c.submitAnswer(0))

        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(3, 22))
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertEqual(c.guessReviewFooter, "✓ Guesses checked · ⏎ add 5")
    }

    func testStartOnlyEditDoesNotCheckAutomaticallyMovedRepeatEnd() {
        var c = list()
        XCTAssertEqual(c.handle(.enter), .none)

        edit("starting Jan 25 2027", in: &c)

        XCTAssertEqual(c.rows[0].draft.start, date(1, 25, 19))
        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(3, 29))
        XCTAssertEqual(c.rows[0].draft.repeats?.endConfidence, .guess)
        XCTAssertEqual(c.rowsToCheck, 1, "typing the start did not type the guessed end")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 0)
    }

    func testStartOnlyEditReopensPreviouslyCheckedRepeatEnd() {
        var c = list()
        checkFirstRow(&c)

        edit("starting Jan 25 2027", in: &c)

        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(3, 29))
        XCTAssertEqual(c.rowsToCheck, 1)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 1 to check · ⏎ check them")
    }

    func testWeekdayEditReopensAutomaticallyMovedRepeatEnd() {
        var c = list()
        checkFirstRow(&c)

        edit("every Tuesday", in: &c)

        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(3, 23))
        XCTAssertEqual(c.rowsToCheck, 1)
    }

    func testExplicitUntilDateChecksRepeatEndEvenWhenDateIsUnchanged() {
        var c = list()

        edit("until Mar 22 2027", in: &c)

        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(3, 22))
        XCTAssertEqual(c.rows[0].draft.repeats?.endConfidence, .confident)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertEqual(c.guessReviewFooter, "✓ Guesses checked · ⏎ add 5")
    }

    func testExplicitStartAndEndChecksRepeatEnd() {
        var c = list()

        edit("starting Jan 25 2027 until Apr 5 2027", in: &c)

        XCTAssertEqual(c.rows[0].draft.start, date(1, 25, 19))
        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(4, 5))
        XCTAssertEqual(c.rowsToCheck, 0)
    }

    func testExplicitTimeDoesNotCheckAnotherGuessThatMovedAutomatically() {
        var c = list(amPMGuessed: true)
        checkFirstRow(&c)

        edit("starting Jan 25 2027 7pm", in: &c)

        XCTAssertFalse(c.rows[0].draft.amPMGuessed)
        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(3, 29))
        XCTAssertEqual(c.rowsToCheck, 1, "the time was explicit, but the new repeat end was not")
    }

    func testExplicitTimeChecksRowWhenOtherGuessedValueDidNotMove() {
        var c = list(amPMGuessed: true)

        edit("7pm", in: &c)

        XCTAssertFalse(c.rows[0].draft.amPMGuessed)
        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(3, 22))
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertEqual(c.guessReviewFooter, "✓ Guesses checked · ⏎ add 5")
    }

    func testFullEditorReplacementReopensAutomaticallyMovedRepeatEnd() {
        var c = list()
        checkFirstRow(&c)
        let draft = QuickAddParser().edit(c.rows[0].draft, with: "starting Jan 25 2027", now: now, calendar: cal)

        c.replace(0, with: draft, isPast: false, alreadyAdded: false)

        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(3, 29))
        XCTAssertEqual(c.rowsToCheck, 1)
    }

    func testTitleEditPreservesPreviouslyCheckedGuesses() {
        var c = list(amPMGuessed: true)
        checkFirstRow(&c)

        edit("Updated practice session", in: &c)

        XCTAssertTrue(c.rows[0].draft.amPMGuessed)
        XCTAssertEqual(c.rows[0].draft.repeats?.until, date(3, 22))
        XCTAssertEqual(c.rowsToCheck, 0)
    }
}
