import Foundation
import SpeedateCases
import XCTest
@testable import SpeedateCore

final class RelativeFromTypedAnswerTests: XCTestCase {
    private let calendar = CaseTable.calendar

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func answer(_ text: String, now: Date, kind: PageQuestion = .from,
                        file: StaticString = #filePath, line: UInt = #line) throws -> Date {
        let lines = ["Planning tomorrow 5pm", "Briefing in 2 days 5pm",
                     "Workshop in 3 days 5pm", "Review in a week 5pm"]
        let result = CaptureExtractor().extract(CaptureCases.layout(lines), now: now, calendar: calendar)
        var checklist = Checklist(events: result.events, now: now, calendar: calendar, questions: [kind])
        checklist.setAnswerText(0, text)
        XCTAssertTrue(checklist.submitAnswer(0), text, file: file, line: line)
        XCTAssertNil(checklist.questions[0].problem, file: file, line: line)
        switch checklist.questions[0].answer {
        case .from(let date)?, .termStart(let date)?: return date
        default:
            XCTFail("Expected a date answer", file: file, line: line)
            throw NSError(domain: "RelativeFromTypedAnswerTests", code: 1)
        }
    }

    func testYearlessDatesCountFromMostRecentOccurrence() throws {
        let now = day(2026, 12, 6)
        for text in ["Nov 30", "30 Nov", "11/30", "Mon Nov 30"] {
            XCTAssertEqual(try answer(text, now: now), day(2026, 11, 30), text)
        }
        XCTAssertEqual(try answer("Dec 20", now: now), day(2025, 12, 20))
        XCTAssertEqual(try answer("Jan 4", now: now), day(2026, 1, 4))
        XCTAssertEqual(try answer("Dec 6", now: now), now)
    }

    func testTodayYesterdayAndWeekdaysCountBackIncludingToday() throws {
        let now = day(2026, 12, 6)
        XCTAssertEqual(try answer("today", now: now), now)
        XCTAssertEqual(try answer("yesterday", now: now), day(2026, 12, 5))
        for (text, date) in [("mon", 30), ("tue", 1), ("wed", 2), ("thu", 3),
                             ("fri", 4), ("sat", 5), ("sun", 6)] {
            XCTAssertEqual(try answer(text, now: now), day(2026, date == 30 ? 11 : 12, date), text)
        }
        XCTAssertEqual(try answer("mon", now: day(2026, 12, 7)), day(2026, 12, 7))
    }

    func testWrittenYearsAreKeptEvenInFuture() throws {
        for text in ["Nov 30 2027", "11/30/27", "2027-11-30"] {
            XCTAssertEqual(try answer(text, now: day(2026, 12, 6)), day(2027, 11, 30), text)
        }
        XCTAssertEqual(try answer("Nov 30 2024", now: day(2026, 12, 6)), day(2024, 11, 30))
    }

    func testTermStartStillLooksForward() throws {
        let now = day(2026, 12, 6)
        XCTAssertEqual(try answer("Nov 30", now: now, kind: .termStart), day(2026, 11, 30))
        XCTAssertEqual(try answer("Jan 4", now: now, kind: .termStart), day(2027, 1, 4))
        XCTAssertEqual(try answer("mon", now: now, kind: .termStart), day(2026, 12, 7))
    }
}
