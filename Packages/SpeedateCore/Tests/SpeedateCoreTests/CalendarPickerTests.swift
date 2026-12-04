import SpeedateCases
import XCTest
@testable import SpeedateCore

/// The calendar picker (⌘K) and the checklist's calendars: the footer's for the whole list, a row's own from ⌘E.
final class CalendarPickerTests: XCTestCase {
    private func cal(_ name: String, _ color: String? = "#7986cb") -> CalendarChoice {
        CalendarChoice(destination: Destination(provider: .google, calendarID: name.lowercased() + "@group", calendarName: name), colorHex: color)
    }
    private lazy var main = cal("Main calendar")
    private lazy var classes = cal("Classes", "#33b679")
    private lazy var work = cal("Work")
    private lazy var declassified = cal("Declassified")
    private lazy var ucla = cal("UCLA Classes")

    func testOpensOnTheCalendarInUseSoEnterKeepsIt() {
        var p = CalendarPicker(choices: [main, classes, work], current: work.destination)
        XCTAssertEqual(p.highlighted, 2)
        XCTAssertEqual(p.handle(.enter), .pick(work))
    }

    func testTypingFiltersWordStartsFirst() {
        var p = CalendarPicker(choices: [main, declassified, classes, work, ucla], current: main.destination)
        p.type("cla")
        XCTAssertEqual(p.shown.map(\.name), ["Classes", "UCLA Classes", "Declassified"])
        XCTAssertEqual(p.highlighted, 0)
        XCTAssertEqual(p.handle(.enter), .pick(classes))
        p.type("CLASSES")
        XCTAssertEqual(p.shown.map(\.name), ["Classes", "UCLA Classes"], "case doesn't matter")
        p.type("zzz")
        XCTAssertEqual(p.shown, [])
        XCTAssertEqual(p.handle(.enter), .none, "nothing to pick")
        p.type("")
        XCTAssertEqual(p.shown[p.highlighted], main, "cleared: back on the calendar in use")
    }

    func testArrowsStayInTheListAndEscCloses() {
        var p = CalendarPicker(choices: [main, classes, work], current: main.destination)
        _ = p.handle(.up)
        XCTAssertEqual(p.highlighted, 0)
        _ = p.handle(.down); _ = p.handle(.down); _ = p.handle(.down)
        XCTAssertEqual(p.highlighted, 2)
        XCTAssertEqual(p.handle(.escape), .close)
        XCTAssertEqual(p.pick(at: 1), .pick(classes))
        XCTAssertEqual(p.pick(at: 9), .none)
    }

    func testListArrivingLaterKeepsTheHighlight() {
        var p = CalendarPicker(choices: [main], current: classes.destination)
        p.setChoices([main, work, classes])
        XCTAssertEqual(p.shown[p.highlighted], classes)
        _ = p.handle(.up)
        p.setChoices([classes, main, work])
        XCTAssertEqual(p.shown[p.highlighted], work)
    }

    // MARK: The checklist's calendars

    private func list(_ added: [String: Set<String>] = [:]) -> Checklist {
        let lines = CaptureCases.layout([
            "Midterm 1:    11:00 am – 11:50 am Friday, December 11",
            "Midterm 2:    11:00 am – 11:50 am Friday, December 18",
            "Final exam:   11:30 am – 2:30 pm Monday, January 4, 2027",
        ])
        let events = CaptureExtractor().extract(lines, now: ChecklistTests.now, calendar: CaseTable.calendar).events
        return Checklist(events: events, now: ChecklistTests.now, calendar: CaseTable.calendar, destination: main.destination) { d, dest in
            added[dest?.calendarName ?? ""]?.contains(d.title) ?? false
        }
    }

    func testCommandKAndTabPastTheLastRowOpenThePicker() {
        var c = list()
        XCTAssertEqual(c.handle(.commandK), .pickCalendar)
        XCTAssertEqual(c.handle(.tab), .none)
        XCTAssertEqual(c.handle(.tab), .none)
        XCTAssertEqual(c.cursor, 2)
        XCTAssertEqual(c.handle(.tab), .pickCalendar, "Tab past the last row goes to the footer's calendar")
        XCTAssertEqual(c.cursor, 2)
        _ = c.handle(.character("f"))
        XCTAssertEqual(c.handle(.commandK), .pickCalendar, "⌘K while typing on a row finishes the edit first")
        XCTAssertNil(c.editing)
    }

    func testFooterMovesEveryRowExceptOnesChangedByHand() {
        var c = list()
        XCTAssertEqual((0..<3).map { c.destination(ofRow: $0) }, Array(repeating: main.destination, count: 3))
        c.setCalendar(work.destination, forRow: 1)
        XCTAssertEqual(c.ownCalendar(ofRow: 1), work.destination, "the row shows its own calendar's name")
        XCTAssertTrue(c.hasEdits, "a row's own calendar is a change Esc would lose")
        c.setCalendar(classes.destination)
        XCTAssertEqual((0..<3).map { c.destination(ofRow: $0) }, [classes.destination, work.destination, classes.destination])
        // Footer changed to the row's calendar: same place, so no name shown; it still stays on Work afterwards.
        c.setCalendar(work.destination)
        XCTAssertNil(c.ownCalendar(ofRow: 1))
        c.setCalendar(main.destination)
        XCTAssertEqual(c.destination(ofRow: 1), work.destination)
    }

    func testAddSaysWhichRowsSoEachGoesToItsCalendar() {
        var c = list()
        c.setCalendar(work.destination, forRow: 2)
        c.setTicked(1, false)
        XCTAssertEqual(c.handle(.enter), .add([c.rows[0].draft, c.rows[2].draft]))
        XCTAssertEqual(c.lastAddedRows.map { c.destination(ofRow: $0) }, [main.destination, work.destination])
    }

    func testAlreadyAddedFollowsEachRowsCalendar() {
        var c = list(["Classes": ["Midterm 1"]])
        XCTAssertEqual(c.rows.map(\.alreadyAdded), [false, false, false])
        c.setCalendar(classes.destination)
        XCTAssertEqual(c.rows.map(\.alreadyAdded), [true, false, false], "already in Classes")
        XCTAssertFalse(c.rows[0].ticked)
        c.setCalendar(work.destination, forRow: 0)
        XCTAssertFalse(c.rows[0].alreadyAdded, "this row goes to Work, where it isn't yet")
    }
}
