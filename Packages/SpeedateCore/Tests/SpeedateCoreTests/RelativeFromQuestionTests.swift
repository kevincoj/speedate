import Foundation
import SpeedateCases
import XCTest
@testable import SpeedateCore

/// Owner 2026-12-06: one page answer supplies the day that all waiting relative dates count from.
final class RelativeFromQuestionTests: XCTestCase {
    private let calendar = CaseTable.calendar
    private var now: Date { day(2026, 12, 6, 18, 30) }
    private let dinnerLines = ["dinner tmr", "dinner 2 days from now", "dinner in 3 days", "dinner in a week"]
    private let phrases = ["tomorrow", "tmr", "in 3 days", "2 days from now", "next week", "in a week",
                           "the day after tomorrow"]
    private var phraseLines: [String] {
        // Distinct titles keep equivalent days (tomorrow/tmr, next week/in a week) from merging as duplicates.
        zip(["Planning", "Briefing", "Workshop", "Practice", "Rehearsal", "Presentation", "Review"], phrases)
            .map { "\($0.0) \($0.1)" }
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func extract(_ lines: [String]) -> CaptureResult {
        CaptureExtractor().extract(CaptureCases.layout(lines), now: now, calendar: calendar)
    }

    private func checklist(_ lines: [String]) -> Checklist {
        let result = extract(lines)
        return Checklist(events: result.events, start: result.bestIndex, now: now, calendar: calendar,
                         questions: result.questions, suggestions: result.suggestions)
    }

    // Find the question through its specified wording so these tests compile before its enum case exists.
    private func fromQuestion(_ checklist: Checklist, file: StaticString = #filePath, line: UInt = #line) throws -> Int {
        try XCTUnwrap(checklist.questions.firstIndex { $0.prompt == "Relative dates count from:" },
                      "Waiting relative rows ask one 'Relative dates count from:' question", file: file, line: line)
    }

    func testWaitingRelativeRowsShareOneQuestion() throws {
        var c = checklist(dinnerLines)
        let q = try fromQuestion(c)
        XCTAssertEqual(c.questions.count, 1)
        XCTAssertEqual(c.rows.count, 4)
        XCTAssertEqual(c.focusedQuestion, q)
        XCTAssertEqual(c.rows.map(\.isWaiting), [true, true, true, true])
        XCTAssertEqual(c.rows.map(\.ticked), [false, false, false, false])
        c.focusRows()
        c.moveCursor(to: 0)
        XCTAssertEqual(c.handle(.space), .waiting)
        c.setTicked(1, true)
        XCTAssertFalse(c.rows[1].ticked)
    }

    func testTodayIsSuggestedButRowsWaitUntilEnter() throws {
        let result = extract(dinnerLines)
        let c = checklist(dinnerLines)
        let q = try fromQuestion(c)
        let suggestion = try XCTUnwrap(result.suggestions[c.questions[q].kind])
        XCTAssertEqual(Checklist.text(of: suggestion, calendar: calendar), "Sun Dec 6 2026")
        XCTAssertEqual(c.questions[q].text, "Sun Dec 6 2026", "the same date-box notation as the week question")
        XCTAssertFalse(c.questions[q].answered)
        XCTAssertEqual(c.waitingCount, 4, "a prefilled answer has not been accepted yet")
    }

    func testEnterAcceptsTodayAndDatesAllRelativeRows() throws {
        var c = checklist(dinnerLines)
        let q = try fromQuestion(c)
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertTrue(c.questions[q].answered)
        XCTAssertNil(c.focusedQuestion)
        XCTAssertEqual(c.waitingCount, 0)
        XCTAssertEqual(c.rows.map { $0.draft.start },
                       [day(2026, 12, 7, 19), day(2026, 12, 8, 19), day(2026, 12, 9, 19), day(2026, 12, 13, 19)])
        XCTAssertEqual(c.rows.map { $0.draft.end },
                       [day(2026, 12, 7, 20), day(2026, 12, 8, 20), day(2026, 12, 9, 20), day(2026, 12, 13, 20)])
        XCTAssertEqual(c.rows.map { $0.draft.isAllDay }, [false, false, false, false])
        XCTAssertTrue(c.rows.allSatisfy { $0.draft.dateConfidence == .confident })
        XCTAssertEqual(c.rows.map(\.ticked), [true, true, true, true])
        c.setTicked(1, false)
        XCTAssertFalse(c.rows[1].ticked, "an answered row can be unticked and ticked again")
        c.setTicked(1, true)
        guard case .add(let drafts) = c.handle(.commandEnter) else { return XCTFail("answered rows can be added") }
        XCTAssertEqual(drafts.count, 4)
    }

    func testTypingAnOlderDayDatesEverySupportedPhraseFromThatDay() throws {
        var c = checklist(phraseLines.map { "\($0) 5pm" })
        let q = try fromQuestion(c)
        c.setAnswerText(q, "Nov 30")
        _ = c.handle(.enter)
        XCTAssertTrue(c.questions[q].answered)
        XCTAssertEqual(c.waitingCount, 0)
        XCTAssertEqual(c.rows.map { $0.draft.start },
                       [day(2026, 12, 1, 17), day(2026, 12, 1, 17), day(2026, 12, 3, 17),
                        day(2026, 12, 2, 17), day(2026, 12, 7, 17), day(2026, 12, 7, 17), day(2026, 12, 2, 17)],
                       "a typed count-from day can be in the past; tomorrow means the next calendar day")
        XCTAssertEqual(c.rows.map { $0.draft.end },
                       [day(2026, 12, 1, 18), day(2026, 12, 1, 18), day(2026, 12, 3, 18),
                        day(2026, 12, 2, 18), day(2026, 12, 7, 18), day(2026, 12, 7, 18), day(2026, 12, 2, 18)])
        XCTAssertEqual(c.rows.map(\.isPast), [true, true, true, true, false, false, true])
        XCTAssertEqual(c.rows.map(\.ticked), [false, false, false, false, true, true, false])
    }

    func testBackTabAndClickCanReanswerAndMoveAllRelativeRows() throws {
        var c = checklist(dinnerLines)
        let q = try fromQuestion(c)
        _ = c.handle(.enter)
        c.moveCursor(to: 0)
        _ = c.handle(.backTab)
        XCTAssertEqual(c.focusedQuestion, q, "same Shift-Tab key as the week question")
        c.setAnswerText(q, "Mon Dec 14 2026")
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows.map { $0.draft.start },
                       [day(2026, 12, 15, 19), day(2026, 12, 16, 19), day(2026, 12, 17, 19), day(2026, 12, 21, 19)])
        XCTAssertEqual(c.rows[0].draft.end, day(2026, 12, 15, 20), "keeps the dinner default and duration")
        c.focusQuestion(q) // The same focus action used when clicking the week question.
        c.setAnswerText(q, "Mon Nov 30 2026")
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows.map { $0.draft.start },
                       [day(2026, 12, 1, 19), day(2026, 12, 2, 19), day(2026, 12, 3, 19), day(2026, 12, 7, 19)])
    }

    func testDayTypedOnWaitingRowIsKeptWhenPageIsAnsweredAndReanswered() throws {
        var c = checklist(dinnerLines)
        let q = try fromQuestion(c)
        c.focusRows()
        c.moveCursor(to: 0)
        _ = c.handle(.character("Dec 20 2026"))
        c.finishEditing()
        XCTAssertFalse(c.rows[0].isWaiting)
        XCTAssertEqual(c.rows[0].draft.start, day(2026, 12, 20, 19))
        XCTAssertEqual(c.waitingCount, 3)
        c.focusQuestion(q)
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows[0].draft.start, day(2026, 12, 20, 19))
        c.focusQuestion(q)
        c.setAnswerText(q, "Mon Dec 14 2026")
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows[0].draft.start, day(2026, 12, 20, 19), "the owner's explicit date stays put")
        XCTAssertEqual(c.rows[1].draft.start, day(2026, 12, 16, 19), "other relative rows still move")
    }

    func testDayTypedAfterAnswerIsKeptWhenPageIsReanswered() throws {
        var c = checklist(dinnerLines)
        let q = try fromQuestion(c)
        _ = c.handle(.enter)
        c.moveCursor(to: 0)
        _ = c.handle(.character("Dec 20 2026"))
        c.finishEditing()
        c.focusQuestion(q)
        c.setAnswerText(q, "Mon Dec 14 2026")
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows[0].draft.start, day(2026, 12, 20, 19))
        XCTAssertEqual(c.rows[1].draft.start, day(2026, 12, 16, 19))
    }

    func testWeekAnswerLeavesRelativeRowsWaiting() throws {
        var c = checklist(["week 3 friday review session"] + dinnerLines)
        let from = try fromQuestion(c)
        let week = try XCTUnwrap(c.questions.firstIndex { $0.kind == .termStart })
        XCTAssertEqual(c.questions.count, 2)
        let relativeRows = Array(c.rows.dropFirst())
        c.focusQuestion(week)
        c.setAnswerText(week, "Mon Jan 4 2027")
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows[0].draft.start, day(2027, 1, 22))
        XCTAssertFalse(c.rows[0].isWaiting)
        XCTAssertEqual(Array(c.rows.dropFirst()), relativeRows, "the week answer leaves every relative row alone")
        XCTAssertFalse(c.questions[from].answered)
        XCTAssertEqual(c.waitingCount, 4)
    }

    func testFromAnswerLeavesWeekRowWaitingAndWeekReanswerLeavesRelativeDatesAlone() throws {
        var c = checklist(["week 3 friday review session"] + dinnerLines)
        let from = try fromQuestion(c)
        let week = try XCTUnwrap(c.questions.firstIndex { $0.kind == .termStart })
        let weekRow = c.rows[0]
        c.focusQuestion(from)
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows[0], weekRow, "the count-from answer leaves the week-number row alone")
        XCTAssertFalse(c.questions[week].answered)
        XCTAssertEqual(c.waitingCount, 1)
        XCTAssertEqual(c.rows.dropFirst().map { $0.draft.start },
                       [day(2026, 12, 7, 19), day(2026, 12, 8, 19), day(2026, 12, 9, 19), day(2026, 12, 13, 19)])
        let datedRelativeRows = Array(c.rows.dropFirst())
        for answer in ["Mon Jan 4 2027", "Mon Jan 11 2027"] {
            c.focusQuestion(week)
            c.setAnswerText(week, answer)
            _ = c.handle(.enter)
            XCTAssertEqual(Array(c.rows.dropFirst()), datedRelativeRows)
        }
        XCTAssertEqual(c.rows[0].draft.start, day(2027, 1, 29))
        XCTAssertEqual(c.waitingCount, 0)
    }

    func testWaitingLabelsKeepEachRelativePhrase() {
        let c = checklist(phraseLines)
        XCTAssertEqual(c.rows.map { $0.draft.pending?.label },
                       ["tomorrow", "tomorrow", "in 3 days", "2 days from now", "next week", "in a week",
                        "the day after tomorrow"].map { "\($0) · counts from the date above" })
    }

    func testTimestampedListDoesNotAskAndCountsFromTimestamp() {
        let c = checklist(["[24] Dinner plan", "Sent: Tue Dec 1 2026 6:30 PM", ""] + dinnerLines)
        XCTAssertTrue(c.questions.isEmpty)
        XCTAssertNil(c.focusedQuestion)
        XCTAssertEqual(c.waitingCount, 0)
        XCTAssertEqual(c.rows.map { $0.draft.start },
                       [day(2026, 12, 2, 19), day(2026, 12, 3, 19), day(2026, 12, 4, 19), day(2026, 12, 8, 19)])
        XCTAssertTrue(c.rows.allSatisfy { $0.draft.dateConfidence != .unknown })
    }

    func testCaptureUnderFourRowsDoesNotAskAndCountsFromNowAsGuesses() {
        let c = checklist(Array(dinnerLines.prefix(3)))
        XCTAssertTrue(c.questions.isEmpty)
        XCTAssertNil(c.focusedQuestion)
        XCTAssertEqual(c.waitingCount, 0)
        XCTAssertEqual(c.rows.map { $0.draft.start }, [day(2026, 12, 7, 19), day(2026, 12, 8, 19), day(2026, 12, 9, 19)])
        XCTAssertTrue(c.rows.allSatisfy { $0.draft.dateConfidence == .guess })
    }

    func testFullyDatedListDoesNotAsk() {
        let c = checklist(["Meeting Mon Dec 7 2026 5pm", "Meeting Tue Dec 8 2026 5pm",
                           "Meeting Wed Dec 9 2026 5pm", "Meeting Thu Dec 10 2026 5pm"])
        XCTAssertEqual(c.rows.count, 4)
        XCTAssertTrue(c.questions.isEmpty)
        XCTAssertEqual(c.waitingCount, 0)
    }

    func testWaitingWeekdaysDoNotCreateFromQuestion() {
        let c = checklist(["Meeting Mon 5pm", "Meeting Tue 5pm", "Meeting Wed 5pm", "Meeting Thu 5pm"])
        XCTAssertEqual(c.waitingCount, 4)
        XCTAssertTrue(c.questions.isEmpty, "bare weekdays still require their own typed dates")
    }
}
