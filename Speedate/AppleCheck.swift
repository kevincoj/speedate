import EventKit
import Foundation
import SpeedateCore

/// `Speedate.app --apple-check <folder>` (scripts/apple-check.sh): /move, /delete and Undo against real Apple Calendar
/// events, in a throwaway "Speedate Check" calendar in iCloud (On My Mac if there's no iCloud; never another account),
/// read back through Calendar after every step, then removed. Writes <folder>/report.txt. Never active otherwise.
@MainActor
final class AppleCheck {
    static var isRequested: Bool { CommandLine.arguments.contains("--apple-check") }
    static let calendarName = "Speedate Check"
    static let prefix = "Speedate check"

    private let out: URL
    private let store = EKEventStore()
    private lazy var apple = AppleCalendarProvider(store: store)
    private lazy var runner = CommandRunner(editor: apple)
    private var calendar: EKCalendar?
    private var report: [String] = []
    private var failures = 0
    private let cal = Calendar.current
    private var idFile: URL { out.appendingPathComponent(".check-calendar-id") }

    struct Stop: Error { let message: String; init(_ m: String) { message = m } }

    static func run() {
        let folder = CommandLine.arguments.drop { $0 != "--apple-check" }.dropFirst().first.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Safety stop: a stuck run ends (its calendar is removed by the next run).
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
            let line = "STOP the Apple check didn't finish within 2 minutes; run scripts/apple-check.sh again (it removes the leftover calendar).\n"
            try? line.write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
            exit(2)
        }
        Task { @MainActor in
            let check = AppleCheck(out: folder)
            exit(await check.main() ? 0 : 1)
        }
    }

    private init(out: URL) { self.out = out }

    private func note(_ s: String) { report.append(s); print(s) }
    private func expect(_ ok: Bool, _ what: String) {
        if !ok { failures += 1 }
        note((ok ? "PASS  " : "FAIL  ") + what)
    }

    private func main() async -> Bool {
        do {
            try await makeCalendar()
            try await checks()
        } catch let stop as Stop {
            failures += 1
            note("STOP  " + stop.message)
        } catch {
            failures += 1
            note("STOP  " + error.localizedDescription)
        }
        removeCalendar()
        note(failures == 0 ? "RESULT all Apple Calendar checks passed" : "RESULT \(failures) problem(s)")
        try? (report.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        return failures == 0
    }

    // MARK: The throwaway calendar

    private func makeCalendar() async throws {
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined { _ = try? await store.requestFullAccessToEvents() }
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            throw Stop("Speedate needs full Calendar access (System Settings › Privacy & Security › Calendars).")
        }
        for c in store.calendars(for: .event) where c.title == Self.calendarName {
            guard isLeftover(c) else {
                throw Stop("A calendar named “\(Self.calendarName)” already holds events this check didn't make; it won't be used or changed. Rename or delete it in Calendar.")
            }
            try store.removeCalendar(c, commit: true)
            note("Removed “\(Self.calendarName)” left by an interrupted run")
        }
        // iCloud (owner's OK, 2026-12-02); On My Mac only if there's no iCloud. Never Google or another account.
        let iCloud = store.sources.first { $0.sourceType == .calDAV && $0.title == "iCloud" }
        let local = store.sources.first { $0.sourceType == .local }
        guard let source = iCloud ?? local else { throw Stop("No iCloud or On My Mac calendars on this Mac; nothing was created.") }
        let c = EKCalendar(for: .event, eventStore: store)
        c.title = Self.calendarName
        c.source = source
        try store.saveCalendar(c, commit: true)
        calendar = c
        try? c.calendarIdentifier.write(to: idFile, atomically: true, encoding: .utf8)
        note("Calendar “\(Self.calendarName)” created \(source.sourceType == .local ? "On My Mac" : "in iCloud") (removed at the end)")
    }

    private func isLeftover(_ c: EKCalendar) -> Bool {
        guard c.source?.sourceType == .local || (c.source?.sourceType == .calDAV && c.source?.title == "iCloud") else { return false }
        if let id = try? String(contentsOf: idFile, encoding: .utf8), id == c.calendarIdentifier { return true }
        // Otherwise only if it holds this check's events and nothing else (an empty calendar of that name is left alone).
        let p = store.predicateForEvents(withStart: Date().addingTimeInterval(-86_400 * 365), end: Date().addingTimeInterval(86_400 * 365), calendars: [c])
        let events = store.events(matching: p)
        return !events.isEmpty && events.allSatisfy { ($0.title ?? "").hasPrefix(Self.prefix) }
    }

    private func removeCalendar() {
        guard let made = calendar else { return }
        store.reset()
        let c = store.calendar(withIdentifier: made.calendarIdentifier) ?? made
        do {
            try store.removeCalendar(c, commit: true)
            try? FileManager.default.removeItem(at: idFile)
            store.refreshSourcesIfNecessary()
            let gone = !store.calendars(for: .event).contains { $0.calendarIdentifier == c.calendarIdentifier }
            expect(gone, "Cleanup: “\(Self.calendarName)” and its events are removed")
        } catch {
            failures += 1
            note("WARN couldn't remove “\(Self.calendarName)”: \(error.localizedDescription) (delete it in Calendar; the next run also removes it)")
        }
        calendar = nil
    }

    // MARK: The checks

    private func day(_ offset: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        let d = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: Date()))!
        return cal.date(bySettingHour: hour, minute: minute, second: 0, of: d)!
    }

    /// What Calendar now holds in the check calendar with this title, soonest first.
    private func readBack(_ title: String) -> [EKEvent] {
        guard let c = calendar else { return [] }
        store.reset()  // read from Calendar again, not from this store's memory
        let p = store.predicateForEvents(withStart: day(-1), end: day(60), calendars: [store.calendar(withIdentifier: c.calendarIdentifier) ?? c])
        return store.events(matching: p).filter { $0.title == title }.sorted { $0.startDate < $1.startDate }
    }

    /// Searches like the popup: every upcoming event Speedate can change, then the popup's matching; the popup then closes.
    private func search(_ text: String) async throws -> [CalendarEvent] {
        let all = try await apple.upcoming(EventSearch.window(now: Date()))
        let found = EventSearch.matches(all.filter { $0.destination.calendarID == Self.calendarName }, query: text, now: Date())
        apple.forgetFound()  // the popup closed: the change must find the event again on its own
        return found
    }

    private func add(_ title: String, start: Date, end: Date, allDay: Bool = false, weekly: Int? = nil) throws {
        let e = EKEvent(eventStore: store)
        e.calendar = calendar
        e.title = title
        e.isAllDay = allDay
        e.startDate = start
        e.endDate = end
        e.location = "Room 101"
        e.url = URL(string: "https://example.com/check")
        e.addAlarm(EKAlarm(relativeOffset: -900))
        if let weekly { e.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: EKRecurrenceEnd(occurrenceCount: weekly))) }
        try store.save(e, span: .thisEvent, commit: true)
    }

    private func checks() async throws {
        var recent = RecentlyAdded()
        let one = "\(Self.prefix) one-off", weekly = "\(Self.prefix) weekly", allDay = "\(Self.prefix) trip"
        try add(one, start: day(1, 14), end: day(1, 15))
        try add(weekly, start: day(2, 10), end: day(2, 11), weekly: 4)
        try add(allDay, start: day(3), end: day(4), allDay: true)  // two days: EventKit's end is on the last day
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d h:mm a"
        func when(_ e: EKEvent?) -> String { e.map { "\(f.string(from: $0.startDate))–\(f.string(from: $0.endDate))" } ?? "none" }

        // Search
        let found = try await search("check one")
        expect(found.count == 1 && found.first?.title == one, "Search: “check one” finds the one-off event (\(found.map(\.title)))")
        let series = try await search("check weekly")
        guard series.count == 4 else { throw Stop("expected 4 occurrences of the weekly event, found \(series.count)") }
        expect(series.count == 4 && series.allSatisfy(\.isRecurring), "Search: the weekly event's 4 occurrences, each marked repeating (\(series.count))")

        // Move a one-off, keep its length, then Undo
        guard let target = found.first else { throw Stop("nothing to move") }
        let plan = MovePlanner.plan(target, typed: "\(f.weekdaySymbols[cal.component(.weekday, from: day(5)) - 1]) 4pm", now: Date())!
        let moved = try await runner.run(.move(target, start: plan.start, end: plan.end, isAllDay: false), now: Date(), recent: &recent)
        var back = readBack(one)
        expect(back.count == 1 && back.first?.startDate == day(5, 16) && back.first?.endDate == day(5, 17),
               "Move: the one-off is now \(when(back.first)), 1 hour as before, and still one event")
        try await runner.undo(moved, recent: &recent)
        back = readBack(one)
        expect(back.count == 1 && back.first?.startDate == day(1, 14) && back.first?.endDate == day(1, 15), "Undo move: back at \(when(back.first))")

        // Delete a one-off, then Undo (a copy with the same details)
        guard let again = try await search("check one").first else { throw Stop("the one-off event wasn't found after Undo") }
        let deleted = try await runner.run(.delete(again), now: Date(), recent: &recent)
        expect(readBack(one).isEmpty, "Delete: the one-off is gone from Calendar")
        expect(runner.undoDeleteItem(now: Date()) == "Undo delete “\(one)”", "Delete: the menu offers “Undo delete” for 10 minutes")
        try await runner.undoLastDelete(now: Date(), recent: &recent)
        back = readBack(one)
        let r = back.first
        expect(back.count == 1 && r?.startDate == day(1, 14) && r?.endDate == day(1, 15) && r?.location == "Room 101"
               && r?.url?.absoluteString == "https://example.com/check" && r?.alarms?.count == 1,
               "Undo delete: back at \(when(r)) with its place, link and alert (\(r?.alarms?.count ?? 0) alert)")

        // Move one occurrence of a repeating event: the others stay
        let second = series[1]
        let movedOcc = try await runner.run(.move(second, start: second.start.addingTimeInterval(3600), end: second.end.addingTimeInterval(3600), isAllDay: false), now: Date(), recent: &recent)
        back = readBack(weekly)
        let starts = back.map(\.startDate)
        let expected = [day(2, 10), day(9, 11), day(16, 10), day(23, 10)]
        expect(starts == expected, "Repeating move: only the 2nd occurrence moved to 11 AM; the others stay at 10 AM (\(back.map(when)))")
        try await runner.undo(movedOcc, recent: &recent)
        expect(readBack(weekly).map(\.startDate) == [day(2, 10), day(9, 10), day(16, 10), day(23, 10)], "Repeating move Undo: all 4 at 10 AM again")

        // Delete one occurrence: the others stay; Undo puts back a one-off at that time
        let occurrences = try await search("check weekly")
        guard occurrences.count == 4 else { throw Stop("expected 4 occurrences before the delete, found \(occurrences.count)") }
        let third = occurrences[2]
        let deletedOcc = try await runner.run(.delete(third), now: Date(), recent: &recent)
        expect(readBack(weekly).map(\.startDate) == [day(2, 10), day(9, 10), day(23, 10)], "Repeating delete: only the 3rd occurrence is gone (\(readBack(weekly).count) left)")
        try await runner.undo(deletedOcc, recent: &recent)
        back = readBack(weekly)
        expect(back.map(\.startDate) == [day(2, 10), day(9, 10), day(16, 10), day(23, 10)] && back.count == 4 && back[2].hasRecurrenceRules == false,
               "Repeating delete Undo: the 3rd is back at 10 AM, as a one-off event")

        // An all-day, two-day event: moved by day, keeps two days
        let trip = try await search("check trip")
        guard let t = trip.first else { throw Stop("all-day event not found") }
        let tripPlan = MovePlanner.plan(t, typed: f.string(from: day(10)).components(separatedBy: " ").prefix(3).joined(separator: " "), now: Date())!
        let movedTrip = try await runner.run(.move(t, start: tripPlan.start, end: tripPlan.end, isAllDay: true), now: Date(), recent: &recent)
        back = readBack(allDay)
        expect(back.count == 1 && back.first?.isAllDay == true && cal.startOfDay(for: back[0].startDate) == day(10) && cal.startOfDay(for: back[0].endDate) == day(11),
               "All-day move: still all-day, \(when(back.first)) (two days kept)")
        try await runner.undo(movedTrip, recent: &recent)
        back = readBack(allDay)
        expect(back.count == 1 && cal.startOfDay(for: back[0].startDate) == day(3) && cal.startOfDay(for: back[0].endDate) == day(4), "All-day Undo: back on its two days")
        _ = deleted

        // Quick-add of a repeating event (milestone 6): saved as one repeating event, and Undo removes the whole series.
        let typed = "\(Self.prefix) class mwf 10am for 2 weeks"
        let draft = QuickAddParser().parse(typed, now: Date())
        let classTitle = draft.title
        expect(draft.repeats?.weekdays == [2, 4, 6], "Repeating add: “\(typed)” reads as Mon, Wed, Fri")
        let item = OutboxItem(draft: draft, sourceText: typed,
                              destination: Destination(provider: .apple, calendarID: Self.calendarName, calendarName: Self.calendarName))
        guard case .sent(let eventID) = await apple.send(item) else { throw Stop("the repeating event couldn't be saved") }
        back = readBack(classTitle)
        let days = Set(back.map { cal.component(.weekday, from: $0.startDate) })
        expect(back.count == 6 && days == [2, 4, 6] && back.allSatisfy { cal.component(.hour, from: $0.startDate) == 10 } && back[0].hasRecurrenceRules,
               "Repeating add: 6 classes over 2 weeks, all Mon/Wed/Fri at 10 AM, one repeating event (\(back.map(when)))")
        try apple.delete(eventID: eventID)
        expect(readBack(classTitle).isEmpty, "Repeating add Undo: the whole series is gone")

        // Skipped days (holidays, "no class"): Apple's rules can't leave days out, so each one is that occurrence deleted.
        var skipping = draft
        let skipDays = [back[0].startDate, back[3].startDate].map { cal.startOfDay(for: $0) }  // the first class too
        skipping.repeats?.skips = skipDays
        let skipItem = OutboxItem(draft: skipping, sourceText: typed,
                                  destination: Destination(provider: .apple, calendarID: Self.calendarName, calendarName: Self.calendarName))
        guard case .sent(let skipID) = await apple.send(skipItem) else { throw Stop("the repeating event with skipped days couldn't be saved") }
        back = readBack(classTitle)
        expect(back.count == 4 && !back.contains { e in skipDays.contains { cal.isDate(e.startDate, inSameDayAs: $0) } }
               && back.allSatisfy(\.hasRecurrenceRules),
               "Skipped days: 4 of 6 classes, none on the 2 skipped days (\(skipDays.count)), still one repeating event (\(back.map(when)))")
        try apple.delete(eventID: skipID)
        expect(readBack(classTitle).isEmpty, "Skipped days Undo: the whole series is gone, nothing left on other days")
    }
}
