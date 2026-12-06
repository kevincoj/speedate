import SpeedateCases
import XCTest
@testable import SpeedateCore

/// The checklist's page questions and waiting rows (owner 2026-12-05/06): a row whose date isn't known can't be ticked
/// or added; the question box at the top starts with the page's suggestion but nothing changes until Enter; answering
/// fills in every waiting row; typing a date on a waiting row resolves just that row. All courses and rooms are made up.
final class ChecklistQuestionTests: XCTestCase {
    private let cal = CaseTable.calendar
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10))! }
    private func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: mi))!
    }

    /// 1 sure row, then 3 week-number rows waiting for "Week 1 starts"; the mixer suggests Tue Jan 5 2027.
    private func weekList() -> Checklist {
        let text = ["[24] CS 101 · Winter 2027", "Deadlines and exams, by week of the quarter", "",
                    "Welcome mixer: Tue Jan 5 2027, 5:00 PM, Oak Hall 5", "",
                    "Problem set 1 due Friday of week 2", "",
                    "Midterm: Week 5 Wed, 11:00 AM, Pine Hall 120", "",
                    "Final project due Friday of week 10"]
        let r = CaptureExtractor().extract(CaptureCases.layout(text), now: now, calendar: cal)
        XCTAssertEqual(r.questions, [.termStart])
        return Checklist(events: r.events, start: r.bestIndex, now: now, calendar: cal, questions: r.questions, suggestions: r.suggestions)
    }

    func testWaitingRowsCantBeTickedOrAdded() {
        var c = weekList()
        XCTAssertEqual(c.rows.map(\.isWaiting), [false, true, true, true])
        XCTAssertEqual(c.rows.map(\.ticked), [true, false, false, false])
        XCTAssertEqual(c.focusedQuestion, 0, "the cursor starts in the question box")
        c.focusRows()
        c.moveCursor(to: 1)
        XCTAssertEqual(c.handle(.space), .waiting)
        XCTAssertFalse(c.rows[1].ticked)
        c.setTicked(2, true)
        XCTAssertFalse(c.rows[2].ticked, "a click can't tick a waiting row either")
        _ = c.handle(.commandA)
        XCTAssertEqual(c.rows.map(\.ticked), [false, false, false, false], "⌘A: all tickable rows were ticked, so it unticks")
        _ = c.handle(.commandA)
        XCTAssertEqual(c.rows.map(\.ticked), [true, false, false, false], "⌘A never ticks a waiting row")
        guard case .add(let drafts) = c.handle(.commandEnter) else { return XCTFail("⌘Enter adds") }
        XCTAssertEqual(drafts.count, 1, "⌘Enter adds everything except waiting rows")
        XCTAssertEqual(c.waitingCount, 3)
    }

    func testSuggestionIsOnlyAPrefill() {
        var c = weekList()
        XCTAssertEqual(c.questions[0].text, "Tue Jan 5 2027", "pre-filled from the earliest dated row that isn't an exam")
        XCTAssertFalse(c.questions[0].answered)
        XCTAssertTrue(c.rows[1].isWaiting, "nothing is filled in before Enter")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertTrue(c.questions[0].answered)
        XCTAssertEqual(c.questions[0].summary, "Week 1: Mon Jan 4 – Sun Jan 10")
        XCTAssertNil(c.focusedQuestion, "answered: the cursor goes to the first row that was waiting")
        XCTAssertEqual(c.cursor, 1)
        XCTAssertEqual(c.rows[1].draft.end, day(2027, 1, 15), "Friday of week 2")
        XCTAssertTrue(c.rows[1].draft.isDeadline)
        XCTAssertEqual(c.rows[2].draft.start, day(2027, 2, 3, 11), "Week 5 Wed, 11 AM")
        XCTAssertEqual(c.rows.map(\.isWaiting), [false, false, false, false])
        XCTAssertEqual(c.rows.map(\.ticked), [true, true, true, true], "filled-in upcoming rows are ticked")
    }

    func testEditedAnswerAndBadAnswer() {
        var c = weekList()
        c.setAnswerText(0, "banana")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertFalse(c.questions[0].answered)
        XCTAssertNotNil(c.questions[0].problem, "says it couldn't read a date")
        XCTAssertTrue(c.rows[1].isWaiting)
        c.setAnswerText(0, "jan 11 2027")
        _ = c.handle(.enter)
        XCTAssertEqual(c.questions[0].summary, "Week 1: Mon Jan 11 – Sun Jan 17")
        XCTAssertEqual(c.rows[1].draft.end, day(2027, 1, 22))
    }

    func testTypingADateOnAWaitingRowResolvesOnlyThatRow() {
        var c = weekList()
        c.focusRows()
        c.moveCursor(to: 3)
        _ = c.handle(.character("mar 10 2027"))
        c.finishEditing()
        XCTAssertFalse(c.rows[3].isWaiting)
        XCTAssertEqual(c.rows[3].draft.end, day(2027, 3, 10))
        XCTAssertTrue(c.rows[3].ticked, "now upcoming and known: ticked")
        XCTAssertTrue(c.rows[1].isWaiting && c.rows[2].isWaiting, "the others still wait for the question")
        // A time alone doesn't say which week: still waiting.
        c.moveCursor(to: 2)
        _ = c.handle(.character("2pm"))
        c.finishEditing()
        XCTAssertTrue(c.rows[2].isWaiting)
        // Answering later leaves the typed row alone.
        c.focusQuestion(0)
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows[3].draft.end, day(2027, 3, 10))
        XCTAssertEqual(c.rows[1].draft.end, day(2027, 1, 15))
    }

    func testBackToTheQuestionAndReanswer() {
        var c = weekList()
        _ = c.handle(.enter)
        c.moveCursor(to: 0)
        _ = c.handle(.backTab)
        XCTAssertEqual(c.focusedQuestion, 0, "⇧Tab on the first row goes back to the question")
        c.setAnswerText(0, "Mon Jan 11 2027")
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows[1].draft.end, day(2027, 1, 22), "re-answering moves the rows it filled in")
        XCTAssertEqual(c.rows[2].draft.start, day(2027, 2, 10, 11))
        // A row typed over after the answer stays where it was typed.
        c.moveCursor(to: 2)
        _ = c.handle(.character("mar 1 2027"))
        c.finishEditing()
        c.focusQuestion(0)
        c.setAnswerText(0, "Mon Jan 4 2027")
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows[1].draft.end, day(2027, 1, 15))
        XCTAssertEqual(c.rows[2].draft.start, day(2027, 3, 1, 11), "typed over: left alone")
    }

    /// Review 2026-12-06: re-answering keeps a row you unticked unticked.
    func testReanswerKeepsUnticks() {
        var c = weekList()
        _ = c.handle(.enter)
        c.setTicked(2, false)
        c.focusQuestion(0)
        c.setAnswerText(0, "Mon Jan 11 2027")
        _ = c.handle(.enter)
        XCTAssertFalse(c.rows[2].ticked, "unticked by hand: stays unticked")
        XCTAssertTrue(c.rows[1].ticked)
    }

    /// Review 2026-12-06: a weekday row waiting on a list still shows the day and time that was read.
    func testWaitingWeekdayRowShowsWhatWasRead() {
        let text = ["[24] Study group", "Mon 4pm · Algebra review · Oak Hall 12", "Wed 4pm · Geometry · Oak Hall 12",
                    "Thu 6pm · Practice test · Oak Hall 12", "Sat 10am · Final review · Oak Hall 12"]
        let r = CaptureExtractor().extract(CaptureCases.layout(text), now: now, calendar: cal)
        XCTAssertEqual(r.events.map { $0.draft.pending?.label }, ["Mon 4pm · which week?", "Wed 4pm · which week?",
                                                                  "Thu 6pm · which week?", "Sat 10am · which week?"])
    }

    func testYearQuestion() {
        let text = ["[24] Review sessions",
                    "Session 1 | Oct 6 | 4:00–5:00 PM | Oak Hall 5",
                    "Session 2 | Nov 3 | 4:00–5:00 PM | Oak Hall 5",
                    "Session 3 | Dec 8 | 4:00–5:00 PM | Oak Hall 5",
                    "Session 4 | Jan 12 | 4:00–5:00 PM | Oak Hall 5"]
        let r = CaptureExtractor().extract(CaptureCases.layout(text), now: now, calendar: cal)
        var c = Checklist(events: r.events, start: r.bestIndex, now: now, calendar: cal, questions: r.questions, suggestions: r.suggestions)
        XCTAssertEqual(c.questions.map(\.kind), [.year])
        XCTAssertEqual(c.questions[0].text, "2026")
        XCTAssertEqual(c.waitingCount, 4)
        _ = c.handle(.enter)
        XCTAssertEqual(c.questions[0].summary, "Year: 2026")
        XCTAssertEqual(c.rows[3].draft.start, day(2027, 1, 12, 16), "Jan after Dec runs into the next year")
        XCTAssertEqual(c.rows.map(\.ticked), [false, false, true, true], "past rows stay unticked")
        XCTAssertEqual(c.rows.map(\.isPast), [true, true, false, false])
    }

    func testNoQuestionsStartOnTheRows() {
        let r = CaptureExtractor().extract(CaptureCases.layout(["Quiz Wed Dec 9 2026 10am, Oak Hall 5", "", "Lab Thu Dec 10 2026 2pm, Oak Hall 5"]),
                                           now: now, calendar: cal)
        let c = Checklist(events: r.events, start: r.bestIndex, now: now, calendar: cal, questions: r.questions, suggestions: r.suggestions)
        XCTAssertNil(c.focusedQuestion)
        XCTAssertTrue(c.questions.isEmpty)
    }
}
