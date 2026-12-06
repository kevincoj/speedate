import Foundation
import SpeedateCases
import XCTest
@testable import SpeedateCore

final class GuessReviewFixTests: XCTestCase {
    private let cal = CaseTable.calendar
    private var now: Date { date(4, 10) }

    private func date(_ day: Int, _ hour: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))!
    }

    private func list(amPMGuessed: Bool = true) -> Checklist {
        let events = (0..<5).map { i in
            var draft = EventDraft()
            draft.title = "Practice session \(i + 1)"
            draft.start = date(11 + i, 19)
            draft.end = date(11 + i, 20)
            draft.dateConfidence = .confident
            draft.amPMGuessed = i == 0 && amPMGuessed
            return CapturedEvent(draft: draft, isPast: false, reference: nil)
        }
        return Checklist(events: events, now: now, calendar: cal)
    }

    private func fullEditorTime(_ text: String, in checklist: inout Checklist) {
        var draft = checklist.rows[0].draft
        draft.apply(QuickAddParser().parseWhen(text, now: now, calendar: cal))
        checklist.replace(0, with: draft, isPast: false, alreadyAdded: false)
    }

    func testFullEditorExplicitTimeClearsGuessEvenWhenInstantIsUnchanged() {
        var c = list()
        let original = c.rows[0].draft
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.handle(.commandE), .edit(0))

        fullEditorTime("Mon Jan 11 2027 7pm", in: &c)

        XCTAssertEqual(c.rows[0].draft.start, original.start)
        XCTAssertEqual(c.rows[0].draft.end, original.end)
        XCTAssertFalse(c.rows[0].draft.amPMGuessed)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertEqual(c.guessReviewFooter, "✓ Guesses checked · ⏎ add 5")
        XCTAssertEqual(c.handle(.enter), .add(c.rows.map(\.draft)))
    }

    func testFullEditorAmbiguousHourCreatesAnUncheckedStop() {
        var c = list(amPMGuessed: false)
        XCTAssertNil(c.guessReviewFooter)

        fullEditorTime("Mon Jan 11 2027 7", in: &c)

        XCTAssertTrue(c.rows[0].draft.amPMGuessed)
        XCTAssertEqual(c.rowsToCheck, 1)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 1 to check · ⏎ check them")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 0)
    }

    func testFullEditorAmbiguousHourReopensAPreviouslyCheckedRow() {
        var c = list()
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.rowsToCheck, 0)

        fullEditorTime("Mon Jan 11 2027 7pm", in: &c)
        XCTAssertFalse(c.rows[0].draft.amPMGuessed)
        fullEditorTime("Mon Jan 11 2027 9", in: &c)

        XCTAssertTrue(c.rows[0].draft.amPMGuessed)
        XCTAssertEqual(c.rowsToCheck, 1)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 1 to check · ⏎ check them")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 0)
    }

    func testFullEditorTitleOnlyReplacementLeavesTimeGuessUnchecked() {
        var c = list()
        XCTAssertEqual(c.handle(.enter), .none)
        var draft = c.rows[0].draft
        draft.title = "Updated practice session"
        c.replace(0, with: draft, isPast: false, alreadyAdded: false)

        XCTAssertTrue(c.rows[0].draft.amPMGuessed)
        XCTAssertEqual(c.rowsToCheck, 1)
        XCTAssertEqual(c.guessReviewRow, 0)
    }

    func testGuessedRangeFooterShowsBothEndpoints() {
        let result = CaptureExtractor().extract(CaptureCases.layout([
            "Practice session Mon Jan 11 2027 7–9",
            "Workshop Tue Jan 12 2027 2pm",
            "Lab Wed Jan 13 2027 3pm",
            "Study group Thu Jan 14 2027 4pm",
            "Review session Fri Jan 15 2027 5pm",
        ]), now: now, calendar: cal)
        XCTAssertEqual(result.events.count, 5)
        var c = Checklist(events: result.events, now: now, calendar: cal)

        XCTAssertEqual(c.rowsToCheck, 1)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 1 to check · this one: 7:00 PM–9:00 AM (AM/PM guessed)")
    }

    func testSingleGuessedHourFooterDoesNotShowDefaultLengthAsARange() {
        var c = list()
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 1 to check · this one: 7:00 PM (AM/PM guessed)")
    }
}
