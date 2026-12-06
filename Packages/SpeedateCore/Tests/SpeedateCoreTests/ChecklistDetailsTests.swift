import SpeedateCases
import XCTest
@testable import SpeedateCore

/// "Show details" (owner 2026-12-06): ⌘I (or the footer button) expands every row inline with what a row line can't
/// fit: the full place and which parts are guesses. All courses and rooms are made up.
final class ChecklistDetailsTests: XCTestCase {
    private let cal = CaseTable.calendar
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10))! }

    private func list() -> Checklist {
        let text = ["Quiz Wed Dec 9 2026 10am, Oak Hall 5", "",
                    "Lab friday 2pm", "", "Review session Thu Dec 10 2026 4pm"]
        let r = CaptureExtractor().extract(CaptureCases.layout(text), now: now, calendar: cal)
        return Checklist(events: r.events, start: r.bestIndex, now: now, calendar: cal, questions: r.questions, suggestions: r.suggestions)
    }

    func testCommandIToggles() {
        var c = list()
        XCTAssertFalse(c.showDetails)
        XCTAssertEqual(c.handle(.commandI), .none)
        XCTAssertTrue(c.showDetails)
        _ = c.handle(.commandI)
        XCTAssertFalse(c.showDetails)
        // While typing on a row too.
        _ = c.handle(.character("x"))
        _ = c.handle(.commandI)
        XCTAssertTrue(c.showDetails)
    }

    func testDetailLines() {
        let c = list()
        let quiz = c.rows.firstIndex { $0.draft.title.hasPrefix("Quiz") }!
        let lab = c.rows.firstIndex { $0.draft.title.hasPrefix("Lab") }!
        let review = c.rows.firstIndex { $0.draft.title.hasPrefix("Review") }!
        XCTAssertEqual(c.details(ofRow: quiz).first, "Where: Oak Hall 5")
        XCTAssertEqual(c.details(ofRow: review).first, "Where: no place found")
        XCTAssertTrue(c.details(ofRow: lab).last?.hasPrefix("Guesses: date") == true, "\(c.details(ofRow: lab))")
        XCTAssertFalse(c.details(ofRow: quiz).contains { $0.contains("date") }, "a written date isn't a guess")
    }
}
