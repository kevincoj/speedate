import SpeedateCases
import XCTest
@testable import SpeedateCore

/// Typing a weekday on a checklist row that's already on that weekday (demo scene 3, 2026-12-04): "fri 3pm" on the
/// review session of Fri Oct 16 keeps Oct 16 and sets the time; it doesn't jump to the coming Friday (Oct 9).
final class RowEditWeekdayTests: XCTestCase {
    private let cal = CaseTable.calendar
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 10, day: 6, hour: 18))! }
    private func day(_ d: Int, _ h: Int = 0, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 10, day: d, hour: h, minute: m))! }
    private func row(on d: Int) -> EventDraft {
        var e = EventDraft()
        e.title = "CS 101 Review session"
        e.apply(When(start: day(d), end: day(d), isAllDay: true, isDeadline: false, confidence: .confident))
        return e
    }

    func testSameWeekdayKeepsTheRowsDay() {
        let edited = QuickAddParser().edit(row(on: 16), with: "fri 3pm", now: now, calendar: cal)
        XCTAssertEqual(edited.start, day(16, 15))
        XCTAssertEqual(edited.end, day(16, 16))
        XCTAssertFalse(edited.isAllDay)
        XCTAssertEqual(edited.title, "CS 101 Review session")
        XCTAssertEqual(QuickAddParser().edit(row(on: 16), with: "friday", now: now, calendar: cal).start, day(16), "the day alone: nothing moves")
    }

    func testOtherWeekdaysAndNextStillMove() {
        XCTAssertEqual(QuickAddParser().edit(row(on: 16), with: "thu 3pm", now: now, calendar: cal).start, day(8, 15), "another weekday: the coming one, as before")
        XCTAssertEqual(QuickAddParser().edit(row(on: 16), with: "tmr 3pm", now: now, calendar: cal).start, day(7, 15))
        XCTAssertEqual(QuickAddParser().edit(row(on: 9), with: "fri 3pm", now: now, calendar: cal).start, day(9, 15))
    }

    /// Review 2026-12-05: a weekday typed with its own date is taken as written.
    func testWeekdayWithADateIsTakenAsWritten() {
        for typed in ["fri oct 9 3pm", "fri 10/9 3pm", "friday the 9th 3pm", "Fri, Oct 9 at 3pm"] {
            XCTAssertEqual(QuickAddParser().edit(row(on: 16), with: typed, now: now, calendar: cal).start, day(9, 15), typed)
        }
    }
}
