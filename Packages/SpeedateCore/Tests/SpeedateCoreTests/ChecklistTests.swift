import SpeedateCases
import XCTest
@testable import SpeedateCore

/// Milestone 3 step 2: the checklist (keys, editing mode, already added) and the batch summary.
final class ChecklistTests: XCTestCase {
    /// The owner's Math 61 exam times, captured on Tue Dec 1 2026: both midterms past, the final upcoming.
    private func exams() -> [CapturedEvent] {
        let lines = CaptureCases.layout([
            "Midterm 1:    11:00 am – 11:50 am Friday, October 23",
            "Midterm 2:    11:00 am – 11:50 am Friday, November 20",
            "Final exam:   11:30 am – 2:30 pm Monday, December 7",
        ])
        let now = CaseTable.calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9))!
        let result = CaptureExtractor().extract(lines, now: now, calendar: CaseTable.calendar)
        XCTAssertEqual(result.events.map(\.draft.title), ["Midterm 1", "Midterm 2", "Final exam"])
        return result.events
    }

    private func list(alreadyAdded: (EventDraft) -> Bool = { _ in false }) -> Checklist {
        let events = exams()
        return Checklist(events: events, start: events.firstIndex { !$0.isPast }, alreadyAdded: alreadyAdded)
    }

    // MARK: Ticks and keys

    func testUpcomingTickedPastUnticked() {
        let c = list()
        XCTAssertEqual(c.rows.map(\.ticked), [false, false, true])
        XCTAssertEqual(c.cursor, 2, "cursor starts on the first upcoming event")
    }

    func testEnterAddsTickedCommandEnterAddsAll() {
        var c = list()
        XCTAssertEqual(c.handle(.enter), .add([c.rows[2].draft]))
        XCTAssertEqual(c.handle(.commandEnter), .add(c.rows.map(\.draft)), "⌘Enter adds past ones too")
    }

    func testArrowsAndSpace() {
        var c = list()
        _ = c.handle(.up)
        XCTAssertEqual(c.cursor, 1)
        _ = c.handle(.space)
        XCTAssertTrue(c.rows[1].ticked, "Space ticks a past row")
        XCTAssertEqual(c.handle(.enter), .add([c.rows[1].draft, c.rows[2].draft]))
        _ = c.handle(.up); _ = c.handle(.up)
        XCTAssertEqual(c.cursor, 0, "stops at the top")
        XCTAssertEqual(c.handle(.escape), .cancel)
        XCTAssertEqual(c.handle(.commandE), .edit(0))
    }

    func testNothingTickedEnterDoesNothing() {
        var c = list()
        _ = c.handle(.space)  // untick the final
        XCTAssertEqual(c.handle(.enter), .none)
    }

    // MARK: Editing mode

    func testTypingStartsEditingAndSpaceTypesASpace() {
        var c = list()
        XCTAssertEqual(c.handle(.character("M")), .none)
        XCTAssertEqual(c.editing, 2, "typing a letter starts editing the row's title")
        XCTAssertEqual(c.rows[2].draft.title, "M", "the letter replaces the title")
        _ = c.handle(.character("a")); _ = c.handle(.character("t")); _ = c.handle(.character("h"))
        _ = c.handle(.space)
        _ = c.handle(.character("6")); _ = c.handle(.character("1"))
        XCTAssertEqual(c.rows[2].draft.title, "Math 61", "Space types a space while editing")
        XCTAssertTrue(c.rows[2].ticked, "Space didn't untick the row while editing")
        XCTAssertEqual(c.rows[2].draft.titleConfidence, .confident)
    }

    func testEnterAndTabFinishEditingWithoutAdding() {
        var c = list()
        _ = c.handle(.character("X"))
        XCTAssertEqual(c.handle(.enter), .none, "Enter finishes the title and adds nothing")
        XCTAssertNil(c.editing)
        XCTAssertEqual(c.rows[2].draft.title, "X")
        _ = c.handle(.character("Y"))
        XCTAssertEqual(c.handle(.tab), .none, "Tab finishes too")
        XCTAssertNil(c.editing)
        XCTAssertEqual(c.handle(.enter), .add([c.rows[2].draft]), "after finishing, Enter adds")
    }

    func testEscapeUndoesTheTitleChange() {
        var c = list()
        _ = c.handle(.character("Q"))
        _ = c.handle(.character("z"))
        XCTAssertEqual(c.handle(.escape), .none, "Esc while editing doesn't close the list")
        XCTAssertNil(c.editing)
        XCTAssertEqual(c.rows[2].draft.title, "Final exam")
        XCTAssertEqual(c.handle(.escape), .cancel, "a second Esc closes it")
    }

    func testCommandEnterWhileEditingOnlyFinishes() {
        var c = list()
        _ = c.handle(.character("Z"))
        XCTAssertEqual(c.handle(.commandEnter), .none)
        XCTAssertNil(c.editing)
    }

    func testArrowsFinishEditingThenMove() {
        var c = list()
        _ = c.handle(.character("Z"))
        _ = c.handle(.up)
        XCTAssertNil(c.editing)
        XCTAssertEqual(c.cursor, 1)
        XCTAssertEqual(c.rows[2].draft.title, "Z")
    }

    func testTextFieldKeepsListInStep() {
        var c = list()
        c.beginEditing(at: 0)
        c.setEditingTitle("Midterm one")
        XCTAssertEqual(c.rows[0].draft.title, "Midterm one")
        _ = c.handle(.escape)
        XCTAssertEqual(c.rows[0].draft.title, "Midterm 1", "Esc restores the title from before editing")
    }

    // MARK: Already added

    func testAlreadyAddedRowsAreUntickedAndNotInAddAll() {
        let final = exams()[2].draft
        var c = list { AddedHistory.sameEvent($0, final) }
        XCTAssertEqual(c.rows.map(\.alreadyAdded), [false, false, true])
        XCTAssertFalse(c.rows[2].ticked, "already added → unticked")
        XCTAssertEqual(c.handle(.enter), .none)
        XCTAssertEqual(c.handle(.commandEnter), .add([c.rows[0].draft, c.rows[1].draft]), "⌘Enter skips already-added rows")
        _ = c.handle(.space)  // tick it by hand: then it's added again
        XCTAssertEqual(c.handle(.enter), .add([c.rows[2].draft]))
    }

    @MainActor
    func testHistoryMatchesSameTitleStartAndCalendar() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("added.json")
        let speedate = Destination(provider: .google, calendarID: "cal-1", calendarName: "Speedate")
        let other = Destination(provider: .google, calendarID: "cal-2", calendarName: "Other")
        let final = exams()[2].draft

        let history = AddedHistory(fileURL: file)
        XCTAssertFalse(history.contains(final, in: speedate))
        history.record(final, in: speedate)
        XCTAssertTrue(history.contains(final, in: speedate))
        var shouty = final
        shouty.title = "  FINAL   exam "
        XCTAssertTrue(history.contains(shouty, in: speedate), "case and spaces don't matter")
        XCTAssertFalse(history.contains(final, in: other), "another calendar isn't a duplicate")
        var moved = final
        moved.start = moved.start?.addingTimeInterval(3600)
        XCTAssertFalse(history.contains(moved, in: speedate), "another start isn't a duplicate")

        // Kept across restarts, and only as fingerprints: no titles in the file.
        XCTAssertTrue(AddedHistory(fileURL: file).contains(final, in: speedate))
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(saved.lowercased().contains("final"), "the file holds fingerprints, not titles")

        history.remove(final, in: speedate)  // Undo
        XCTAssertFalse(history.contains(final, in: speedate))
        XCTAssertFalse(AddedHistory(fileURL: file).contains(final, in: speedate))
    }

    // MARK: Partial failures

    func testBatchSummary() {
        XCTAssertEqual(BatchSummary(results: [.sent(eventID: "a"), .sent(eventID: "b"), .sent(eventID: "c")]).title, "Added 3 events")
        XCTAssertEqual(BatchSummary(results: [.sent(eventID: "a"), .sent(eventID: "b"), .offline("No internet")]).title,
                       "Added 2 of 3 · 1 waiting")
        XCTAssertEqual(BatchSummary(results: [.sent(eventID: "a"), .needsSignIn("expired"), .needsSignIn("expired")]).title,
                       "Added 1 of 3 · 2 waiting")
        XCTAssertEqual(BatchSummary(results: [.offline("x"), .offline("x")]).title, "Couldn't add 2 events yet · 2 waiting")
        XCTAssertEqual(BatchSummary(results: [.sent(eventID: "a"), .failed("No calendar")]).title, "Added 1 of 2 · 1 needs you")
    }
}

/// Review findings for the checklist.
final class ChecklistReviewTests: XCTestCase {
    func testNavigationKeysAreNotTyping() {
        // What AppKit sends for ← → Home End Page Down F1 fn-Delete.
        for key in ["\u{F702}", "\u{F703}", "\u{F729}", "\u{F72B}", "\u{F72D}", "\u{F704}", "\u{F728}"] {
            XCTAssertFalse(Checklist.isTyping(key), "U+\(String(key.unicodeScalars.first!.value, radix: 16)) isn't typing")
        }
        for key in [" ", "\r", "\t", "\u{1B}", "\u{7F}"] { XCTAssertFalse(Checklist.isTyping(key)) }
        for key in ["a", "Z", "7", "é", "-", "("] { XCTAssertTrue(Checklist.isTyping(key), key) }
    }

    func testEditedPastRowMovedToUpcomingIsTicked() {
        var past = EventDraft()
        past.title = "Midterm 1"
        past.start = Date().addingTimeInterval(-86400 * 30)
        var c = Checklist(events: [CapturedEvent(draft: past, isPast: true, reference: nil)])
        XCTAssertFalse(c.rows[0].ticked)
        var moved = past
        moved.start = Date().addingTimeInterval(86400 * 3)
        c.replace(0, with: moved, isPast: false, alreadyAdded: false)
        XCTAssertTrue(c.rows[0].ticked, "now upcoming → ticked")
        c.replace(0, with: past, isPast: true, alreadyAdded: false)
        XCTAssertFalse(c.rows[0].ticked, "back in the past → unticked")
    }
}
