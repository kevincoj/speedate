import Foundation
import SpeedateCases
import XCTest
@testable import SpeedateCore

final class SmallTextAndFooterTests: XCTestCase {
    private let cal = CaseTable.calendar

    private func list(guesses: Set<Int> = [], added: Bool = false, waiting: Bool = false) -> Checklist {
        let events = (0..<5).map { i in
            var d = EventDraft()
            d.title = "Practice session \(i + 1)"
            d.start = cal.date(from: DateComponents(year: 2027, month: 1, day: 11 + i, hour: 19))!
            d.end = cal.date(byAdding: .hour, value: 1, to: d.start!)!
            d.dateConfidence = .confident
            d.amPMGuessed = guesses.contains(i)
            if waiting { d.pending = PendingDate(.year(month: 1, day: 11 + i), from: d, calendar: cal) }
            return CapturedEvent(draft: d, isPast: false, reference: nil)
        }
        let now = cal.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: 10))!
        return Checklist(events: events, now: now, calendar: cal, alreadyAdded: { _ in added },
                         questions: waiting ? [.year] : [])
    }

    func testFiveRowsWithoutStopsUseUsualFooter() {
        let c = list()
        XCTAssertEqual(c.tickedCount, 5)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertNil(c.guessReviewFooter)
    }

    func testAllAlreadyAddedWithGuessesUseUsualFooter() {
        let c = list(guesses: [0, 3], added: true)
        XCTAssertEqual(c.tickedCount, 0)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertNil(c.guessReviewFooter, "No addable rows must never show add 0")
    }

    func testAllWaitingWithGuessesUseUsualFooter() {
        let c = list(guesses: [0, 3], waiting: true)
        XCTAssertEqual(c.waitingCount, 5)
        XCTAssertEqual(c.tickedCount, 0)
        XCTAssertNil(c.guessReviewFooter)
    }

    func testCheckedStopsShowNumberOfTickedRows() {
        var c = list(guesses: [0, 3])
        c.setTicked(4, false)
        XCTAssertEqual(c.guessReviewFooter, "⚠ 2 to check · ⏎ check them")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 0)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewRow, 3)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.rowsToCheck, 0)
        XCTAssertEqual(c.guessReviewFooter, "✓ Guesses checked · ⏎ add 4")
    }

    func testCheckedStopsThenAllAddedUseUsualFooter() {
        var c = list(guesses: [0])
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.guessReviewFooter, "✓ Guesses checked · ⏎ add 5")
        c.refreshAlreadyAdded { _ in true }
        XCTAssertEqual(c.tickedCount, 0)
        XCTAssertNil(c.guessReviewFooter, "Remembering a check must not leave an add 0 footer")
    }
}
