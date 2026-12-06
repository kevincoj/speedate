import SpeedateCases
import XCTest
@testable import SpeedateCore

/// History (accuracy step 4, owner's plan 2026-12-05): every batch of adds, moves and deletes, kept 60 days on this Mac;
/// "Undo this batch" works days later and warns when events were changed since. All events are made up.
@MainActor
final class BatchHistoryTests: XCTestCase {
    private let cal = CaseTable.calendar
    private func at(_ m: Int, _ d: Int, _ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: h))! }
    private let classes = Destination(provider: .google, calendarID: "c1", calendarName: "Classes")
    private func event(_ id: String, _ title: String, _ start: Date) -> CalendarEvent {
        CalendarEvent(id: id, destination: classes, title: title, start: start, end: start.addingTimeInterval(3600))
    }

    /// A stand-in calendar: what's there now, and what was done to it.
    final class FakeCalendar: HistoryEditing {
        var events: [String: CalendarEvent] = [:]
        var log: [String] = []
        func current(_ e: CalendarEvent) async throws -> CalendarEvent? { events[e.id] }
        func deleteAdded(_ e: CalendarEvent) async throws { events[e.id] = nil; log.append("delete \(e.id)") }
        func move(_ e: CalendarEvent, start: Date, end: Date, isAllDay: Bool) async throws -> CalendarEvent {
            var m = e; m.start = start; m.end = end; m.isAllDay = isAllDay; events[e.id] = m; log.append("move \(e.id)"); return m
        }
        func delete(_ e: CalendarEvent) async throws { events[e.id] = nil; log.append("delete one \(e.id)") }
        func restore(_ e: CalendarEvent) async throws -> CalendarEvent { events[e.id] = e; log.append("restore \(e.id)"); return e }
    }

    private func addedBatch() -> HistoryEntry {
        HistoryEntry(date: at(12, 5, 16), kind: .added, source: "CS 101 · Winter 2027",
                     items: [.init(event: event("a", "Quiz 1", at(12, 9, 10))), .init(event: event("b", "Midterm", at(12, 10, 11)))])
    }

    func testKeepsSixtyDaysAndSaves() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = BatchHistory(fileURL: url)
        store.add(HistoryEntry(date: at(10, 1, 9), kind: .deleted, source: "Old", items: [.init(event: event("x", "Old", at(10, 2, 9)))]), now: at(12, 5, 16))
        store.add(addedBatch(), now: at(12, 5, 16))
        XCTAssertEqual(store.entries.map(\.source), ["CS 101 · Winter 2027"], "older than 60 days: dropped; newest first")
        XCTAssertEqual(BatchHistory(fileURL: url).entries.map(\.source), ["CS 101 · Winter 2027"], "kept on disk")
        XCTAssertEqual(store.entries[0].summary, "Added 2 events")
        XCTAssertEqual(store.entries[0].calendars, "Classes")
    }

    func testUndoAddedBatch() async throws {
        let fake = FakeCalendar()
        let batch = addedBatch()
        for i in batch.items { fake.events[i.event.id] = i.event }
        let check = try await BatchUndo.check(batch, editor: fake)
        XCTAssertTrue(check.changed.isEmpty && check.gone.isEmpty)
        let result = await BatchUndo.undo(batch, items: check.ready, editor: fake)
        XCTAssertEqual(result.failed.count, 0)
        XCTAssertEqual(Set(fake.log), ["delete a", "delete b"])
    }

    func testChangedSinceIsFlaggedAndCanBeSkipped() async throws {
        let fake = FakeCalendar()
        let batch = addedBatch()
        for i in batch.items { fake.events[i.event.id] = i.event }
        fake.events["b"]!.start = at(12, 11, 11)   // moved by hand since
        fake.events["a"] = nil                        // already deleted by hand
        let check = try await BatchUndo.check(batch, editor: fake)
        XCTAssertEqual(check.changed.map(\.event.id), ["b"])
        XCTAssertEqual(check.gone.map(\.event.id), ["a"])
        XCTAssertTrue(check.ready.isEmpty)
        // "Skip changed": nothing else to do. "Undo anyway": the changed one goes too.
        _ = await BatchUndo.undo(batch, items: check.ready, editor: fake)
        XCTAssertEqual(fake.log, [])
        _ = await BatchUndo.undo(batch, items: check.ready + check.changed, editor: fake)
        XCTAssertEqual(fake.log, ["delete b"])
    }

    func testUndoMovesAndDeletes() async throws {
        let fake = FakeCalendar()
        let old = event("m", "Review", at(12, 9, 10))
        var new = old; new.start = at(12, 10, 14); new.end = at(12, 10, 15)
        fake.events["m"] = new
        let moved = HistoryEntry(date: at(12, 5, 16), kind: .moved, source: "Review", items: [.init(event: new, before: old)])
        XCTAssertEqual(moved.summary, "Moved “Review”")
        var check = try await BatchUndo.check(moved, editor: fake)
        _ = await BatchUndo.undo(moved, items: check.ready, editor: fake)
        XCTAssertEqual(fake.events["m"]?.start, at(12, 9, 10), "moved back")

        let gone = event("d", "Lab", at(12, 11, 9))
        let deleted = HistoryEntry(date: at(12, 5, 16), kind: .deleted, source: "Lab", items: [.init(event: gone)])
        check = try await BatchUndo.check(deleted, editor: fake)
        XCTAssertEqual(check.ready.count, 1)
        _ = await BatchUndo.undo(deleted, items: check.ready, editor: fake)
        XCTAssertEqual(fake.events["d"]?.title, "Lab", "put back")
    }

    /// Review 2026-12-06: History keeps no captured text and no notes, except a deleted event's (needed to put it back).
    func testKeepsNoNotesExceptDeletedEvents() {
        let store = BatchHistory(fileURL: nil)
        var draft = EventDraft(); draft.title = "Quiz 1"; draft.notes = "WHOLE CAPTURED PAGE"
        var added = event("a", "Quiz 1", at(12, 9, 10)); added.notes = "WHOLE CAPTURED PAGE"
        store.add(HistoryEntry(date: at(12, 5, 16), kind: .added, source: "Page", items: [.init(event: added, draft: draft)]), now: at(12, 5, 16))
        var old = event("m", "Review", at(12, 9, 10)); old.notes = "Existing description"
        store.add(HistoryEntry(date: at(12, 5, 16), kind: .moved, source: "Review", items: [.init(event: old, before: old)]), now: at(12, 5, 16))
        store.add(HistoryEntry(date: at(12, 5, 16), kind: .deleted, source: "Review", items: [.init(event: old)]), now: at(12, 5, 16))
        let added0 = store.entries[2].items[0], moved0 = store.entries[1].items[0], deleted0 = store.entries[0].items[0]
        XCTAssertEqual([added0.draft?.notes, added0.event.notes, moved0.event.notes, moved0.before?.notes], ["", "", "", ""])
        XCTAssertEqual(deleted0.event.notes, "Existing description", "a deleted event keeps its notes, to be put back")
    }

    func testMarkUndone() {
        let store = BatchHistory(fileURL: nil)
        store.add(addedBatch(), now: at(12, 5, 16))
        store.markUndone(store.entries[0].id, at: at(12, 6, 9))
        XCTAssertNotNil(store.entries[0].undoneAt)
    }
}
