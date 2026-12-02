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

    static let now = CaseTable.calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9))!

    private func list(alreadyAdded: @escaping (EventDraft) -> Bool = { _ in false }) -> Checklist {
        let events = exams()
        return Checklist(events: events, start: events.firstIndex { !$0.isPast }, now: Self.now, calendar: CaseTable.calendar,
                         alreadyAdded: alreadyAdded)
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
        XCTAssertEqual(c.rows[2].draft.title, "Final exam", "“M” could still become “mon”: the title waits")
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

    // MARK: No flicker while typing a date word

    func testPartialDateWordWaits() {
        var c = list()
        c.beginEditing(at: 1)
        c.setEditingText("")
        c.setEditingText("f")
        XCTAssertEqual(c.rows[1].draft.title, "Midterm 2", "“f” could still become “fri”: the row doesn't change yet")
        c.setEditingText("fr")
        XCTAssertEqual(c.rows[1].draft.title, "Midterm 2")
        c.setEditingText("fri")
        XCTAssertEqual(c.rows[1].draft.title, "Midterm 2", "a whole date word applies at once")
        XCTAssertEqual(CaseTable.calendar.component(.weekday, from: c.rows[1].draft.start!), 6, "moved to Friday")
        c.setEditingText("fri 3pm t")
        XCTAssertEqual(CaseTable.calendar.component(.hour, from: c.rows[1].draft.start!), 15, "what's complete applies; “t” waits")
        XCTAssertEqual(c.rows[1].draft.title, "Midterm 2")
    }

    func testPauseOrFinishAppliesTheWaitingWord() {
        var c = list()
        c.beginEditing(at: 1)
        c.setEditingText("F")
        XCTAssertEqual(c.rows[1].draft.title, "Midterm 2")
        XCTAssertTrue(c.isHoldingWord)
        c.settleEditing()  // the app calls this after ~150 ms without typing
        XCTAssertEqual(c.rows[1].draft.title, "F", "after a pause the word is read as it stands")
        XCTAssertFalse(c.isHoldingWord)

        c.setEditingText("Th")
        _ = c.handle(.enter)
        XCTAssertEqual(c.rows[1].draft.title, "Th", "Enter reads what's typed, even a partial word")

        _ = c.handle(.character("s"))
        _ = c.handle(.escape)
        XCTAssertEqual(c.rows[1].draft.title, "Th", "Esc still puts the row back")
    }

    func testOtherWordsApplyAtOnce() {
        var c = list()
        c.beginEditing(at: 1)
        c.setEditingText("Midt")
        XCTAssertEqual(c.rows[1].draft.title, "Midt", "not the start of a date word: shows at once")
        c.setEditingText("Lab 6")
        XCTAssertEqual(c.rows[1].draft.title, "Lab 6", "numbers show at once")
        c.setEditingText("review ")
        XCTAssertEqual(c.rows[1].draft.title, "Review", "a space ends the word")
        c.setEditingText("No t")
        XCTAssertEqual(c.rows[1].draft.title, "No", "the complete words apply, the partial one waits")
    }

    func testTextFieldKeepsListInStep() {
        var c = list()
        c.beginEditing(at: 0)
        XCTAssertEqual(c.editText, "Midterm 1", "a click in the title opens the box with the title in it")
        c.setEditingText("Midterm one")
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

/// Typing on a row reads the phrase like quick-add and changes only what it names; ⌘A; Esc with changes.
final class ChecklistRowEditTests: XCTestCase {
    private let cal = CaseTable.calendar
    private func list(alreadyAdded: @escaping (EventDraft) -> Bool = { _ in false }) -> Checklist {
        let lines = CaptureCases.layout([
            "Midterm 1:    11:00 am – 11:50 am Friday, October 23",
            "Midterm 2:    11:00 am – 11:50 am Friday, November 20",
            "Final exam:   11:30 am – 2:30 pm Monday, December 7",
        ])
        let events = CaptureExtractor().extract(lines, now: ChecklistTests.now, calendar: cal).events
        return Checklist(events: events, start: 2, now: ChecklistTests.now, calendar: cal, alreadyAdded: alreadyAdded)
    }
    private func type(_ text: String, on row: Int, _ c: inout Checklist) {
        while c.cursor > row { _ = c.handle(.up) }
        while c.cursor < row { _ = c.handle(.down) }
        for ch in text { _ = c.handle(ch == " " ? .space : .character(String(ch))) }
    }
    private func date(_ day: Int, _ month: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    func testDateAndTimeOnlyKeepTheTitle() {
        var c = list()
        type("fri 3pm", on: 1, &c)
        let d = c.rows[1].draft
        XCTAssertEqual(d.title, "Midterm 2", "a date and time alone keep the title")
        XCTAssertEqual(d.start, date(4, 12, 15), "Fri Dec 4, 3 PM")
        XCTAssertEqual(d.end, date(4, 12, 15, 50), "keeps the event's length (50 min)")
        XCTAssertFalse(c.rows[1].isPast)
        XCTAssertTrue(c.rows[1].ticked, "a past row moved to an upcoming date is ticked")
        XCTAssertEqual(c.editing, 1, "still editing until Enter or Tab")
    }

    func testPlaceOnlyKeepsTitleAndDate() {
        var c = list()
        let before = c.rows[2].draft
        type("in Royce 190", on: 2, &c)
        XCTAssertEqual(c.rows[2].draft.location, "Royce 190")
        XCTAssertEqual(c.rows[2].draft.title, "Final exam")
        XCTAssertEqual(c.rows[2].draft.start, before.start)
        XCTAssertEqual(c.rows[2].draft.end, before.end)
    }

    func testTitleWordsReplaceTheTitle() {
        var c = list()
        let before = c.rows[2].draft
        type("Math 61 final", on: 2, &c)
        XCTAssertEqual(c.rows[2].draft.title, "Math 61 final")
        XCTAssertEqual(c.rows[2].draft.start, before.start, "no date typed: the date stays")
        XCTAssertEqual(c.rows[2].draft.titleConfidence, .confident)
    }

    func testTitlesWithNumbersStayTitles() {
        for (phrase, title) in [("midterm 2", "Midterm 2"), ("Lab 6", "Lab 6"), ("Midterm 2", "Midterm 2")] {
            var c = list()
            let before = c.rows[2].draft
            type(phrase, on: 2, &c)
            XCTAssertEqual(c.rows[2].draft.title, title, phrase)
            XCTAssertEqual(c.rows[2].draft.start, before.start, "“\(phrase)”: the number isn't a time")
            XCTAssertEqual(c.rows[2].draft.end, before.end, phrase)
        }
        var c = list()
        type("Lab 6 fri 3pm", on: 2, &c)
        XCTAssertEqual(c.rows[2].draft.title, "Lab 6")
        XCTAssertEqual(c.rows[2].draft.start, date(4, 12, 15))
        c = list()
        type("Midterm 2 thu", on: 2, &c)
        XCTAssertEqual(c.rows[2].draft.title, "Midterm 2")
        XCTAssertEqual(c.rows[2].draft.start, date(3, 12, 11, 30), "a day alone keeps the time")
    }

    func testTimeOnlyKeepsDayAndLength() {
        var c = list()
        type("3pm", on: 2, &c)
        XCTAssertEqual(c.rows[2].draft.start, date(7, 12, 15), "same day (Mon Dec 7), new time")
        XCTAssertEqual(c.rows[2].draft.end, date(7, 12, 18), "same length (3 hours)")
        XCTAssertEqual(c.rows[2].draft.title, "Final exam")
    }

    func testRowChangesLiveAsYouType() {
        var c = list()
        type("thu", on: 2, &c)
        XCTAssertEqual(c.rows[2].draft.start, date(3, 12, 11, 30), "after “thu” the row already shows Thursday")
        type(" in Royce 190", on: 2, &c)
        XCTAssertEqual(c.rows[2].draft.location, "Royce 190")
        XCTAssertEqual(c.rows[2].draft.start, date(3, 12, 11, 30))
        XCTAssertEqual(c.rows[2].draft.title, "Final exam")
    }

    func testEscUndoesTheWholeEdit() {
        var c = list()
        let before = c.rows[1]
        type("fri 3pm in Royce 190", on: 1, &c)
        XCTAssertNotEqual(c.rows[1], before)
        XCTAssertEqual(c.handle(.escape), .none)
        XCTAssertEqual(c.rows[1], before, "date, place and tick are all back")
        XCTAssertNil(c.editing)
    }

    func testMovedIntoThePastIsUnticked() {
        var c = list()
        type("nov 2", on: 2, &c)
        XCTAssertTrue(c.rows[2].isPast)
        XCTAssertFalse(c.rows[2].ticked)
        XCTAssertEqual(c.rows[2].draft.start, date(2, 11, 11, 30), "Nov 2, same time")
    }

    func testAPlaceWordAloneIsATitle() {
        var c = list()
        type("physics lab", on: 2, &c)
        XCTAssertEqual(c.rows[2].draft.title, "Physics lab")
        XCTAssertEqual(c.rows[2].draft.location, "")
    }

    func testBuildingWithRoomIsAPlaceEvenWithoutIn() {
        for (phrase, place) in [("thu 3pm ms 6229", "MS 6229"), ("ms 6229", "MS 6229"), ("in Royce 190", "Royce 190")] {
            var c = list()
            type(phrase, on: 2, &c)
            XCTAssertEqual(c.rows[2].draft.title, "Final exam", "“\(phrase)”: the title stays")
            XCTAssertEqual(c.rows[2].draft.location, place, phrase)
        }
    }

    func testPlaceWordSetsThePlaceWithoutIn() {
        let cases = [("thu 3pm Royce Hall", "Royce Hall", true), ("Royce Hall", "Royce Hall", false),
                     ("thu 3pm Ackerman Grand Ballroom", "Ackerman Grand Ballroom", true), ("Student Activities Center", "Student Activities Center", false),
                     ("Powell Library", "Powell Library", false), ("Boelter Lab 2444", "Boelter Lab 2444", false),
                     ("thu 3pm Math Sciences Building", "Math Sciences Building", true)]
        for (phrase, place, moves) in cases {
            var c = list()
            let before = c.rows[2].draft
            type(phrase, on: 2, &c)
            XCTAssertEqual(c.rows[2].draft.location, place, phrase)
            XCTAssertEqual(c.rows[2].draft.title, "Final exam", "“\(phrase)”: the title stays")
            if moves {
                XCTAssertEqual(c.rows[2].draft.start, date(3, 12, 15), "“\(phrase)”: Thu Dec 3, 3 PM")
            } else {
                XCTAssertEqual(c.rows[2].draft.start, before.start, phrase)
            }
        }
    }

    func testWeakPlaceWordsWithoutARoomStayTitles() {
        for phrase in ["physics lab", "Lab 6", "lab 6 thu 3pm", "study room"] {
            var c = list()
            type(phrase, on: 2, &c)
            XCTAssertEqual(c.rows[2].draft.location, "", phrase)
            XCTAssertNotEqual(c.rows[2].draft.title, "Final exam", "“\(phrase)” is a new title")
        }
    }

    func testClickAwayClosesOnlyWithoutChanges() {
        var c = list()
        XCTAssertTrue(c.closesOnClickAway, "no changes: clicking away closes")
        _ = c.handle(.space)
        XCTAssertTrue(c.closesOnClickAway, "ticks alone aren't changes")
        type("3pm", on: 2, &c)
        XCTAssertFalse(c.closesOnClickAway, "an edit in progress keeps it open")
        _ = c.handle(.enter)
        XCTAssertFalse(c.closesOnClickAway, "changes: clicking away keeps it open")
    }

    func testTabAndShiftTabMoveBetweenRows() {
        var c = list()
        XCTAssertEqual(c.cursor, 2)
        _ = c.handle(.backTab)
        XCTAssertEqual(c.cursor, 1, "⇧Tab moves up, like ↑")
        _ = c.handle(.backTab)
        _ = c.handle(.backTab)
        XCTAssertEqual(c.cursor, 0, "stops at the top")
        _ = c.handle(.tab)
        XCTAssertEqual(c.cursor, 1, "Tab moves down, like ↓")
        XCTAssertNil(c.editing)
    }

    func testTabInTheBoxSavesAndOpensTheNextRow() {
        var c = list()
        type("fri", on: 0, &c)
        XCTAssertEqual(c.handle(.tab), .none, "Tab never adds")
        XCTAssertEqual(c.rows[0].draft.start, date(4, 12, 11), "the edit is kept")
        XCTAssertEqual(c.editing, 1, "the next row's box opens right away")
        XCTAssertEqual(c.cursor, 1)
        XCTAssertEqual(c.editText, "", "the new box starts empty: typing a date changes only the date")
        type("thu", on: 1, &c)
        XCTAssertEqual(c.rows[1].draft.start, date(3, 12, 11))
        _ = c.handle(.escape)
        XCTAssertEqual(c.rows[1].draft.start, list().rows[1].draft.start, "Esc undoes only this row's edit")
        XCTAssertEqual(c.rows[0].draft.start, date(4, 12, 11), "the row before keeps its edit")
        XCTAssertNil(c.editing)
    }

    func testShiftTabInTheBoxSavesAndOpensThePreviousRow() {
        var c = list()
        type("3pm", on: 2, &c)
        _ = c.handle(.backTab)
        XCTAssertEqual(c.rows[2].draft.start, date(7, 12, 15))
        XCTAssertEqual(c.editing, 1)
        _ = c.handle(.backTab)
        XCTAssertEqual(c.editing, 0)
        _ = c.handle(.backTab)
        XCTAssertNil(c.editing, "on the first row, ⇧Tab saves and closes the box")
        XCTAssertEqual(c.cursor, 0)
    }

    func testTabOnTheLastRowSavesAndCloses() {
        var c = list()
        type("3pm", on: 2, &c)
        _ = c.handle(.tab)
        XCTAssertNil(c.editing)
        XCTAssertEqual(c.cursor, 2)
        XCTAssertEqual(c.rows[2].draft.start, date(7, 12, 15))
    }

    func testEnterSavesAndStays() {
        var c = list()
        type("3pm", on: 1, &c)
        _ = c.handle(.enter)
        XCTAssertNil(c.editing)
        XCTAssertEqual(c.cursor, 1)
    }

    func testCourseCodeAloneIsATitle() {
        // A 3-digit room only counts after "in"/"at" (the quick-add rule), so a course code stays a title.
        var c = list()
        type("CS 161", on: 2, &c)
        XCTAssertEqual(c.rows[2].draft.title, "CS 161")
        XCTAssertEqual(c.rows[2].draft.location, "")
    }

    func testDueMakesADeadline() {
        var c = list()
        type("due fri", on: 2, &c)
        XCTAssertTrue(c.rows[2].draft.isDeadline, "“due” makes it a deadline, as in quick-add")
        XCTAssertEqual(c.rows[2].draft.title, "Final exam")
        XCTAssertEqual(c.rows[2].draft.start, date(4, 12, 0))
    }

    func testClickInTitleAddsToIt() {
        var c = list()
        c.beginEditing(at: 2)
        c.setEditingText(c.editText + " 3pm")
        XCTAssertEqual(c.rows[2].draft.title, "Final exam")
        XCTAssertEqual(c.rows[2].draft.start, date(7, 12, 15))
    }

    func testCommandATicksAllThenUnticksAll() {
        var c = list()
        XCTAssertEqual(c.handle(.commandA), .none)
        XCTAssertEqual(c.rows.map(\.ticked), [true, true, true], "⌘A ticks all, past ones too")
        _ = c.handle(.commandA)
        XCTAssertEqual(c.rows.map(\.ticked), [false, false, false], "all ticked: ⌘A unticks all")
        _ = c.handle(.commandA)
        XCTAssertEqual(c.rows.map(\.ticked), [true, true, true], "some unticked: ⌘A ticks all")
    }

    func testCommandADoesNotTickAlreadyAdded() {
        let final = list().rows[2].draft
        var c = list { AddedHistory.sameEvent($0, final) }
        _ = c.handle(.commandA)
        XCTAssertEqual(c.rows.map(\.ticked), [true, true, false], "already added stays unticked")
        _ = c.handle(.commandA)
        XCTAssertEqual(c.rows.map(\.ticked), [false, false, false])
    }

    func testEscWithChangesAsksFirst() {
        var c = list()
        XCTAssertFalse(c.hasEdits)
        XCTAssertEqual(c.handle(.escape), .cancel, "no changes: Esc closes at once")

        c = list()
        _ = c.handle(.space)  // ticks alone aren't changes
        XCTAssertEqual(c.handle(.escape), .cancel)

        c = list()
        type("3pm", on: 2, &c)
        _ = c.handle(.enter)
        XCTAssertTrue(c.hasEdits)
        XCTAssertEqual(c.handle(.escape), .confirmDiscard, "changes: the first Esc only warns")
        XCTAssertTrue(c.escapeArmed)
        XCTAssertEqual(c.handle(.escape), .cancel, "Esc again closes")

        c = list()
        type("3pm", on: 2, &c)
        _ = c.handle(.enter)
        _ = c.handle(.escape)
        _ = c.handle(.down)
        XCTAssertEqual(c.handle(.escape), .confirmDiscard, "another key in between: it warns again")
        c.disarmEscape()  // the warning timed out
        XCTAssertEqual(c.handle(.escape), .confirmDiscard)

        c = list()
        type("3pm", on: 2, &c)
        _ = c.handle(.escape)  // undoes the edit
        XCTAssertFalse(c.hasEdits)
        XCTAssertEqual(c.handle(.escape), .cancel, "edit undone: nothing to lose")
    }

    func testFullPopupEditsCount() {
        var c = list()
        var d = c.rows[2].draft
        d.title = "Final"
        c.replace(2, with: d, isPast: false, alreadyAdded: false)
        XCTAssertTrue(c.hasEdits)
        XCTAssertEqual(c.handle(.escape), .confirmDiscard)
    }
}
