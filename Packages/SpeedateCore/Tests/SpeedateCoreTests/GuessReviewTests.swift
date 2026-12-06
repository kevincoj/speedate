import Foundation
import SpeedateCases
import XCTest
@testable import SpeedateCore

/// Accuracy step 3: big capture lists stop on guesses about when. These fixtures are made-up drafts;
/// the one capture-table case below checks that the AM/PM marker survives reading screen text.
/// Contract for the implementation round: EventDraft.amPMGuessed; Checklist.rowsToCheck,
/// guessReviewRow (the row marked "this row"), and guessReviewFooter (nil when review doesn't apply).
final class GuessReviewTests: XCTestCase {
    private let cal = CaseTable.calendar
    private var now: Date { date(4, 10) }

    private func date(_ day: Int, _ hour: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))!
    }

    private func drafts(_ count: Int = 5, amPMGuesses: Set<Int> = []) -> [EventDraft] {
        (0..<count).map { i in
            var d = EventDraft()
            d.title = "Practice session \(i + 1)"
            d.titleConfidence = .confident
            d.start = date(11 + i, 19)
            d.end = date(11 + i, 20)
            d.dateConfidence = amPMGuesses.contains(i) ? .guess : .confident
            d.amPMGuessed = amPMGuesses.contains(i)
            d.location = "Pine Hall 120"
            d.locationConfidence = .confident
            return d
        }
    }

    private func list(_ drafts: [EventDraft], start: Int = 0, beforeClassRows: Set<Int> = [],
                      questions: [PageQuestion] = []) -> Checklist {
        let events = drafts.enumerated().map { i, d in
            var e = CapturedEvent(draft: d, isPast: false, reference: nil)
            e.beforeClass = beforeClassRows.contains(i)
            return e
        }
        return Checklist(events: events, start: start, now: now, calendar: cal, questions: questions)
    }

    func testFiveRowsReviewTwoAMPMGuessesThenEnterAdds() {
        var c = list(drafts(amPMGuesses: [1, 3]))
        let expected = c.rows.map(\.draft)
        XCTAssertEqual(c.rowsToCheck, 2)
        XCTAssertNil(c.guessReviewRow, "a cursor on a row isn't a review acknowledgement")

        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.cursor, 1)
        XCTAssertEqual(c.guessReviewRow, 1)
        XCTAssertEqual(c.rowsToCheck, 2, "first Enter presents the guess without checking it")
        XCTAssertTrue(c.lastAddedRows.isEmpty)

        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.cursor, 3)
        XCTAssertEqual(c.guessReviewRow, 3)
        XCTAssertEqual(c.rowsToCheck, 1)

        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertNil(c.guessReviewRow)
        XCTAssertEqual(c.guessReviewFooter, "✓ Guesses checked · ⏎ add 5")
        XCTAssertEqual(c.rows.map(\.draft), expected, "checking never changes a draft")
        XCTAssertEqual(c.handle(.enter), .add(expected))
        XCTAssertEqual(c.lastAddedRows, [0, 1, 2, 3, 4])
    }

    func testFourRowsWithGuessesEnterAddsWithoutReview() {
        var c = list(drafts(4, amPMGuesses: [0, 1, 2, 3]))
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertNil(c.guessReviewRow)
        XCTAssertNil(c.guessReviewFooter)
        XCTAssertEqual(c.handle(.enter), .add(c.rows.map(\.draft)))
    }

    func testTitlePlaceAndDefaultLengthGuessesAreNotStops() {
        var ds = drafts()
        ds[0].titleConfidence = .guess
        ds[1].locationConfidence = .guess
        // A one-hour default and a general date-confidence guess aren't an AM/PM marker.
        ds[2].dateConfidence = .guess
        ds[2].notes = "Practice session at 7pm · 1 hour, assumed"
        var c = list(ds)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertNil(c.guessReviewFooter)
        XCTAssertEqual(c.handle(.enter), .add(ds))
    }

    func testRepeatingClassGuessedEndIsAStop() {
        var ds = drafts()
        ds[2].repeats = Repeat(weekdays: [4], until: date(31), endConfidence: .guess)
        ds[2].repeats?.startConfidence = .confident
        var c = list(ds)
        XCTAssertEqual(c.rowsToCheck, 1)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.cursor, 2)
        XCTAssertEqual(c.guessReviewRow, 2)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertEqual(c.handle(.enter), .add(ds))
    }

    func testRepeatingClassGuessedStartAloneIsNotAStop() {
        var ds = drafts()
        ds[2].repeats = Repeat(weekdays: [4], until: date(31))
        ds[2].repeats?.startConfidence = .guess
        var c = list(ds)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertNil(c.guessReviewFooter)
        XCTAssertEqual(c.handle(.enter), .add(ds))
    }

    func testBeforeClassAllDayFallbackIsAStop() {
        var ds = drafts()
        ds[2].title = "Reading response"
        ds[2].start = date(13)
        ds[2].end = date(13)
        ds[2].isAllDay = true
        ds[2].isDeadline = true
        ds[2].dateConfidence = .guess
        ds[2].notes = "Reading response due Wed Jan 13 2027 before class"
        var c = list(ds, beforeClassRows: [2])
        XCTAssertEqual(c.rowsToCheck, 1)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 2)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertEqual(c.handle(.enter), .add(ds))
    }

    func testCommandEnterAddsImmediatelyWithUncheckedGuesses() {
        var c = list(drafts(amPMGuesses: [1, 3]))
        XCTAssertEqual(c.handle(.commandEnter), .add(c.rows.map(\.draft)))
        XCTAssertEqual(c.lastAddedRows, [0, 1, 2, 3, 4])
        XCTAssertFalse(c.hasEdits)
    }

    func testUntickingAndRetickingAdjustCountAndSkipUntickedRows() {
        var c = list(drafts(amPMGuesses: [1, 3]))
        c.setTicked(1, false)
        XCTAssertEqual(c.rowsToCheck, 1)
        c.setTicked(1, true)
        XCTAssertEqual(c.rowsToCheck, 2)
        c.moveCursor(to: 1)
        XCTAssertEqual(c.handle(.space), .none)
        XCTAssertEqual(c.rowsToCheck, 1, "Space removes the row just like a click")
        c.moveCursor(to: 0)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 3, "the unticked guess isn't visited")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertEqual(c.guessReviewFooter, "✓ Guesses checked · ⏎ add 4")
        XCTAssertEqual(c.handle(.enter), .add([0, 2, 3, 4].map { c.rows[$0].draft }))
    }

    func testReviewVisitsInListOrderAndWrapsFromCursor() {
        var c = list(drafts(amPMGuesses: [1, 3]), start: 2)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 3)
        XCTAssertEqual(c.cursor, 3)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 1, "wrap once to the first unchecked guess")
        XCTAssertEqual(c.cursor, 1)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertEqual(c.handle(.enter), .add(c.rows.map(\.draft)))
    }

    func testTypingExplicitTimeChecksTheCurrentGuess() {
        var c = list(drafts(amPMGuesses: [1, 3]))
        XCTAssertEqual(c.handle(.enter), .none)
        let before = c.rows[1].draft
        XCTAssertEqual(c.handle(.character("7pm")), .none)
        XCTAssertEqual(c.handle(.enter), .none, "Enter finishes a row edit without adding")
        XCTAssertNil(c.editing)
        XCTAssertEqual(c.rows[1].draft.start, before.start, "confirming 7 PM can keep the same instant")
        XCTAssertEqual(c.rows[1].draft.end, before.end)
        XCTAssertFalse(c.rows[1].draft.amPMGuessed)
        XCTAssertEqual(c.rowsToCheck, 1)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 3, "the fixed row is skipped")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.rowsToCheck, 0)
    }

    func testEditingOnlyTitleDoesNotCheckTheTimeGuess() {
        var c = list(drafts(amPMGuesses: [1, 3]))
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.handle(.character("Updated practice session")), .none)
        c.finishEditing()
        XCTAssertEqual(c.rows[1].draft.title, "Updated practice session")
        XCTAssertTrue(c.rows[1].draft.amPMGuessed)
        XCTAssertEqual(c.rowsToCheck, 2, "only an edit to the guessed part checks it")
    }

    func testCheckingGuessesDoesNotCountAsEditsOrRequireDiscardWarning() {
        var c = list(drafts(amPMGuesses: [1, 3]))
        let expected = c.rows.map(\.draft)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.rowsToCheck, 1)
        XCTAssertEqual(c.rows.map(\.draft), expected)
        XCTAssertFalse(c.hasEdits)
        XCTAssertTrue(c.closesOnClickAway)
        XCTAssertEqual(c.handle(.commandE), .edit(3), "the existing full-row editor still opens")
        XCTAssertEqual(c.handle(.escape), .cancel)
        XCTAssertFalse(c.escapeArmed)
    }

    func testWaitingRowsAreNotReviewStopsAndNeverAdded() {
        var ds = drafts(amPMGuesses: [1])
        ds[1].pending = PendingDate(.year(month: 1, day: 12), from: ds[1], calendar: cal)
        ds[1].repeats = Repeat(weekdays: [3], until: date(31), endConfidence: .guess)
        var c = list(ds, questions: [.year])
        c.focusRows()
        XCTAssertEqual(c.waitingCount, 1)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertNil(c.guessReviewRow)
        XCTAssertNil(c.guessReviewFooter)
        c.setTicked(1, true)
        XCTAssertFalse(c.rows[1].ticked)
        let expected = [0, 2, 3, 4].map { ds[$0] }
        XCTAssertEqual(c.handle(.enter), .add(expected))
        XCTAssertEqual(c.handle(.commandEnter), .add(expected))
        XCTAssertEqual(c.lastAddedRows, [0, 2, 3, 4])
    }

    func testReviewFooterMatchesApprovedCountCurrentAndDoneText() {
        var c = list(drafts(amPMGuesses: [1, 3, 4]))
        XCTAssertEqual(c.guessReviewFooter, "⚠ 3 to check · ⏎ check them")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 3 to check · this one: 7:00 PM (AM/PM guessed)")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 2 to check · this one: 7:00 PM (AM/PM guessed)")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewFooter, "✓ Guesses checked · ⏎ add 5")
    }

    func testMultipleWhenGuessesOnOneRowCountAsOneStop() {
        var ds = drafts(amPMGuesses: [2])
        ds[2].repeats = Repeat(weekdays: [4], until: date(31), endConfidence: .guess)
        var c = list(ds)
        XCTAssertEqual(c.rowsToCheck, 1, "count rows, not guessed fields")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 2)
        XCTAssertEqual(c.handle(.enter), .none, "one acknowledgement checks the whole row")
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertEqual(c.handle(.enter), .add(ds))
    }

    func testCaptureCaseMarksOnlyAmbiguousAMPMHours() throws {
        let fixture = try XCTUnwrap(CaptureCases.load().first {
            $0.name == "Guess review: only ambiguous hours get an AM/PM marker"
        })
        let result = CaptureExtractor().extract(CaptureCases.layout(fixture.text), now: fixture.now, calendar: cal)
        let checked = CaptureCases.check(fixture, result)
        XCTAssertTrue(checked.passed, checked.mismatches.joined(separator: "\n"))
        XCTAssertEqual(result.events.count, 5)
        XCTAssertEqual(result.events.map { $0.draft.amPMGuessed }, [true, false, false, true, false],
                       "bare 7 and 9–10 are guesses; 7pm, 19:00 and 9–10am are explicit")
    }
}
