import Foundation
import SpeedateCases
import XCTest
@testable import SpeedateCore

final class RelativeDayCaptureTests: XCTestCase {
    private let calendar = CaseTable.calendar
    private var now: Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: 18))!
    }

    func testWeekAnswerOnlyResolvesWeekNumberRow() throws {
        let lines = ["week 3 friday review session", "dinner tmr", "dinner 2 days from now",
                     "dinner in 3 days", "dinner in a week"]
        let result = CaptureExtractor().extract(CaptureCases.layout(lines), now: now, calendar: calendar)
        XCTAssertEqual(result.events.map { $0.draft.title }, ["Review session"] + Array(repeating: "Dinner", count: 4))
        XCTAssertEqual(result.questions, [.termStart, .from])
        XCTAssertTrue(result.events.allSatisfy { $0.isUnknown && $0.draft.dateConfidence == .unknown })
        let weekOne = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 11)))
        let answered = result.answering(.termStart(weekOne), now: now, calendar: calendar)
        let first = try XCTUnwrap(answered.events.first)
        XCTAssertEqual(first.draft.start, calendar.date(from: DateComponents(year: 2027, month: 1, day: 29)))
        XCTAssertFalse(first.isUnknown)
        XCTAssertEqual(answered.questions, [.from])
        XCTAssertEqual(Array(answered.events.dropFirst()), Array(result.events.dropFirst()),
                       "Relative rows on an unstamped list still need the count-from answer after the week answer")
    }

    func testTomorrowShorthandKeepsMealAndAfterMidnightRules() throws {
        for hour in [1, 18] {
            let reference = try XCTUnwrap(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now))
            for screenText in [false, true] {
                let finder = DateFinder(screenText: screenText)
                let full = try XCTUnwrap(finder.find(in: "dinner tomorrow", now: reference, calendar: calendar).first)
                let short = try XCTUnwrap(finder.find(in: "dinner tmr", now: reference, calendar: calendar).first)
                XCTAssertEqual(short.start, full.start)
                XCTAssertEqual(short.confidence, full.confidence)
                XCTAssertEqual(short.basis, full.basis)
                XCTAssertEqual(short.hasTime, full.hasTime)
                XCTAssertEqual(calendar.component(.hour, from: short.start), 19)
                XCTAssertEqual(calendar.component(.day, from: short.start), hour < 4 ? 4 : 5)
            }
        }
    }
}
