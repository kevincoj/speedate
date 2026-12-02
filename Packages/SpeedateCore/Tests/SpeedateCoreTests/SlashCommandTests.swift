import XCTest
@testable import SpeedateCore

/// Milestone 5: "/move" and "/delete" in quick-add. "Now" is fixed at Tue Oct 6 2026, 6:00 PM Los Angeles.
final class SlashCommandTests: XCTestCase {
    static let la = TimeZone(identifier: "America/Los_Angeles")!
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = la; return c }()
    lazy var now = date(10, 6, 18)

    func date(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0, year: Int = 2026) -> Date {
        cal.date(from: DateComponents(year: year, month: m, day: d, hour: h, minute: min))!
    }

    let classes = Destination(provider: .google, calendarID: "classes@group.calendar.google.com", calendarName: "Classes")
    let mac = Destination(provider: .apple, calendarID: "Home", calendarName: "Home")

    func event(_ title: String, _ start: Date, minutes: Int = 60, id: String? = nil, in dest: Destination? = nil,
               allDay: Bool = false, guests: Int = 0, recurring: Bool = false, byOther: Bool = false, notYours: Bool = false) -> CalendarEvent {
        let end = allDay ? cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: start))! : start.addingTimeInterval(Double(minutes) * 60)
        return CalendarEvent(id: id ?? "\(title)-\(Int(start.timeIntervalSince1970))", destination: dest ?? classes, title: title,
                             start: allDay ? cal.startOfDay(for: start) : start, end: end, isAllDay: allDay,
                             guestCount: guests, isRecurring: recurring, organizedByOther: byOther, notYours: notYours)
    }

    // MARK: Commands and aliases

    func testCommandMenuAndAliases() {
        XCTAssertEqual(SlashCommand.read("dinner tmr 7"), .notCommand)
        XCTAssertEqual(SlashCommand.read("/"), .choosing(""))
        XCTAssertEqual(SlashCommand.options(matching: "").map(\.command), [.move, .delete])
        XCTAssertEqual(SlashCommand.options(matching: "re").map(\.label), ["/move (reschedule)"])
        XCTAssertEqual(SlashCommand.options(matching: "c").map(\.label), ["/delete (cancel)"])
        XCTAssertEqual(SlashCommand.options(matching: "d").map(\.label), ["/delete"])
        XCTAssertEqual(SlashCommand.options(matching: "MO").map(\.label), ["/move"])
        XCTAssertTrue(SlashCommand.options(matching: "zz").isEmpty)
        for (typed, command) in [("move", SlashCommand.move), ("mv", .move), ("reschedule", .move),
                                 ("delete", .delete), ("del", .delete), ("rm", .delete), ("cancel", .delete)] {
            XCTAssertEqual(SlashCommand.read("/\(typed) midterm"), .command(command, word: typed, query: "midterm"), typed)
        }
        XCTAssertEqual(SlashCommand.read("/move "), .command(.move, word: "move", query: ""))
        XCTAssertEqual(SlashCommand.read("/move"), .choosing("move"))
        XCTAssertEqual(SlashCommand.read("/foo bar"), .unknown("foo"))
    }

    // MARK: Search matching

    func testWordStartsAnyCaseSoonestFirst() {
        let events = [
            event("Midterm 2", date(11, 20, 11), minutes: 50),
            event("Midterm 1", date(10, 23, 11), minutes: 50),
            event("Math 61 midterm review", date(10, 22, 16)),
            event("Dinner with Sam", date(10, 7, 19)),
        ]
        func titles(_ q: String) -> [String] { EventSearch.matches(events, query: q, now: now, calendar: cal).map(\.title) }
        XCTAssertEqual(titles("mid"), ["Math 61 midterm review", "Midterm 1", "Midterm 2"])
        XCTAssertEqual(titles("mid 2"), ["Midterm 2"])
        XCTAssertEqual(titles("MIDTERM 1"), ["Midterm 1"])
        XCTAssertEqual(titles("term"), [])  // the middle of a word doesn't count
        XCTAssertEqual(titles("dinner sam"), ["Dinner with Sam"])
        XCTAssertEqual(titles(""), ["Dinner with Sam", "Math 61 midterm review", "Midterm 1", "Midterm 2"])
    }

    func testOnlyUpcomingAtMostFiveWithin60Days() {
        var events = (1...8).map { event("Lab \($0)", date(10, 6, 18).addingTimeInterval(Double($0) * 86_400)) }
        events.append(event("Lab past", date(10, 6, 9)))                     // ended this morning
        events.append(event("Lab now", date(10, 6, 17, 30)))                 // still going: counts
        events.append(event("Lab far", date(10, 6, 18).addingTimeInterval(70 * 86_400)))  // past 60 days
        let found = EventSearch.matches(events, query: "lab", now: now, calendar: cal)
        // Still going counts, but after the ones that haven't started (owner, 2026-12-02), so the top 5 are all upcoming.
        XCTAssertEqual(found.map(\.title), ["Lab 1", "Lab 2", "Lab 3", "Lab 4", "Lab 5"])
        XCTAssertEqual(EventSearch.matches(events, query: "lab now", now: now, calendar: cal).map(\.title), ["Lab now"])
        XCTAssertFalse(EventSearch.matches(events, query: "lab far", now: now, calendar: cal).contains { $0.title == "Lab far" })
    }

    func testInvitationsFromOthersAreLeftOut() {
        let events = [event("Team sync", date(10, 8, 10), byOther: true), event("Team lunch", date(10, 8, 12))]
        XCTAssertEqual(EventSearch.matches(events, query: "team", now: now, calendar: cal).map(\.title), ["Team lunch"])
    }

    // MARK: Dates in the search

    /// A twice-weekly class: "tue" picks only next Tuesday's occurrence.
    func testDayWordPicksOneOccurrenceOfATwiceWeeklyClass() {
        var events: [CalendarEvent] = []
        for week in 0..<8 {
            for (day, label) in [(13, "tue"), (8, "thu")] {
                let start = cal.date(byAdding: .day, value: week * 7, to: date(10, day, 10))!
                events.append(event("Math 61 lecture", start, minutes: 75, id: "math61_\(label)_\(week)", recurring: true))
            }
        }
        // Today's class (Tue Oct 6, 10–11:15 AM) is already over.
        events.append(event("Math 61 lecture", date(10, 6, 10), minutes: 75, id: "math61_today", recurring: true))
        // Tuesday Oct 6 at 6 PM: today's 10 AM class is over, so "tue" is next Tuesday, Oct 13.
        let tue = EventSearch.matches(events, query: "math 61 tue", now: now, calendar: cal)
        XCTAssertEqual(tue.map(\.id), ["math61_tue_0"])
        let thu = EventSearch.matches(events, query: "math 61 thu", now: now, calendar: cal)
        XCTAssertEqual(thu.map(\.id), ["math61_thu_0"])
        let all = EventSearch.matches(events, query: "math 61", now: now, calendar: cal)
        XCTAssertEqual(all.count, 5)
    }

    func testDateWordsLikeQuickAdd() {
        let events = [
            event("Lecture", date(12, 15, 10), id: "dec15"),
            event("Lecture", date(12, 17, 10), id: "dec17"),
            event("Standup", date(10, 12, 9), minutes: 15, id: "mon12"),
            event("Standup", date(10, 13, 9), minutes: 15, id: "tue13"),
            event("Standup", date(10, 19, 9), minutes: 15, id: "mon19"),
        ]
        XCTAssertEqual(EventSearch.matches(events, query: "lecture dec 15", now: now, calendar: cal).map(\.id), ["dec15"])
        XCTAssertEqual(EventSearch.matches(events, query: "standup mon", now: now, calendar: cal).map(\.id), ["mon12"])
        let nextMon = EventSearch.parse("standup next mon", now: now, calendar: cal).day!
        XCTAssertEqual(EventSearch.matches(events, query: "standup next mon", now: now, calendar: cal).map(\.id),
                       events.filter { cal.isDate($0.start, inSameDayAs: nextMon) }.map(\.id))
        XCTAssertEqual(EventSearch.parse("standup next mon", now: now, calendar: cal).words, ["standup"])
    }

    func testNumbersInTitlesAreNotTimes() {
        let q = EventSearch.parse("midterm 2", now: now, calendar: cal)
        XCTAssertEqual(q.words, ["midterm", "2"])
        XCTAssertNil(q.day)
        let math = EventSearch.parse("math 61 tue", now: now, calendar: cal)
        XCTAssertEqual(math.words, ["math", "61"])
        XCTAssertEqual(math.day, date(10, 6, 0))       // "tue" on a Tuesday is today, as in quick-add…
        XCTAssertEqual(math.nextWeek, date(10, 13, 0))  // …and next Tuesday if nothing is left today
        XCTAssertNil(EventSearch.parse("math 61 today", now: now, calendar: cal).nextWeek)
    }

    /// A date past the 60 days asks for that day to be fetched.
    func testSearchingWithAFarDateLooksBeyond60Days() async {
        var asked: [DateInterval] = []
        let far = event("Final exam", date(12, 14, 8, year: 2026).addingTimeInterval(86_400 * 60), id: "feb")  // ~Feb 12, 2027
        let session = await SlashSession(now: { self.now }, calendar: cal) { range in
            asked.append(range)
            return [far].filter { range.contains($0.start) }
        }
        await session.textChanged("/delete final")
        await session.waitForFetches()
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked[0].start, cal.startOfDay(for: now))
        XCTAssertEqual(asked[0].end, cal.date(byAdding: .day, value: 61, to: cal.startOfDay(for: now)))
        await session.textChanged("/delete final feb 12")
        await session.waitForFetches()
        XCTAssertEqual(asked.count, 2)
        XCTAssertTrue(asked[1].contains(date(2, 12, 12, year: 2027)))
        let state = await session.state
        guard case .results(_, let events, _, _) = state else { return XCTFail("\(state)") }
        XCTAssertEqual(events.map(\.id), ["feb"])
    }

    // MARK: The move parser (keeps the length)

    func testMoveKeepsTheLength() {
        let midterm = event("Midterm 2", date(11, 20, 11), minutes: 50)
        let plan = MovePlanner.plan(midterm, typed: "fri 3pm", now: now, calendar: cal)!
        XCTAssertEqual(plan.start, date(10, 9, 15))
        XCTAssertEqual(plan.end, date(10, 9, 15, 50))
        XCTAssertFalse(plan.isAllDay)
        XCTAssertEqual(plan.notes, [])
    }

    func testMoveDayOnlyKeepsTheTimeAndTimeOnlyKeepsTheDay() {
        let midterm = event("Midterm 2", date(11, 20, 11), minutes: 50)
        let dayOnly = MovePlanner.plan(midterm, typed: "fri", now: now, calendar: cal)!
        XCTAssertEqual(dayOnly.start, date(10, 9, 11))
        XCTAssertEqual(dayOnly.end, date(10, 9, 11, 50))
        let timeOnly = MovePlanner.plan(midterm, typed: "3pm", now: now, calendar: cal)!
        XCTAssertEqual(timeOnly.start, date(11, 20, 15))
        XCTAssertEqual(timeOnly.end, date(11, 20, 15, 50))
        let dated = MovePlanner.plan(midterm, typed: "dec 1 9:30am", now: now, calendar: cal)!
        XCTAssertEqual(dated.start, date(12, 1, 9, 30))
    }

    func testMoveTypedRangeSetsTheLength() {
        let standup = event("Standup", date(10, 12, 9), minutes: 15)
        let plan = MovePlanner.plan(standup, typed: "fri 3-5pm", now: now, calendar: cal)!
        XCTAssertEqual(plan.start, date(10, 9, 15))
        XCTAssertEqual(plan.end, date(10, 9, 17))
    }

    func testMoveAllDayChangesOnlyTheDay() {
        let trip = event("Field trip", date(10, 20, 0), allDay: true)
        let plan = MovePlanner.plan(trip, typed: "fri", now: now, calendar: cal)!
        XCTAssertTrue(plan.isAllDay)
        XCTAssertEqual(plan.start, date(10, 9, 0))
        XCTAssertEqual(plan.end, date(10, 10, 0))
        let withTime = MovePlanner.plan(trip, typed: "fri 3pm", now: now, calendar: cal)!
        XCTAssertEqual(withTime.start, date(10, 9, 0))
        XCTAssertEqual(withTime.notes, ["All-day event: only the day changes."])
        XCTAssertNil(MovePlanner.plan(trip, typed: "3pm", now: now, calendar: cal))  // needs a day
        // Only the day changes, so a bare hour doesn't make it a guess (owner, 2026-12-02).
        XCTAssertFalse(MovePlanner.plan(trip, typed: "fri at 9", now: now, calendar: cal)!.isGuess)
    }

    func testMoveIntoThePastIsFlagged() {
        let dinner = event("Dinner", date(10, 7, 19))
        let plan = MovePlanner.plan(dinner, typed: "today 9am", now: now, calendar: cal)!
        XCTAssertEqual(plan.start, date(10, 6, 9))
        XCTAssertEqual(plan.notes, ["⚠ This time has passed"])
    }

    func testMoveWithoutADateOrTimeIsNotReady() {
        let dinner = event("Dinner", date(10, 7, 19))
        XCTAssertNil(MovePlanner.plan(dinner, typed: "", now: now, calendar: cal))
        XCTAssertNil(MovePlanner.plan(dinner, typed: "later", now: now, calendar: cal))
    }

    // MARK: Warnings: guests, repeating events, Apple guests

    func testGuestWarning() {
        XCTAssertEqual(CommandChecks.notes(for: event("Review", date(10, 8, 10), guests: 3), command: .move), ["Has 3 guests: they won't be notified."])
        XCTAssertEqual(CommandChecks.notes(for: event("Review", date(10, 8, 10), guests: 1), command: .delete), ["Has 1 guest: they won't be notified."])
        XCTAssertEqual(CommandChecks.notes(for: event("Review", date(10, 8, 10)), command: .move), [])
        XCTAssertNil(CommandChecks.blocked(event("Review", date(10, 8, 10), guests: 3)))
    }

    // MARK: Calendars that aren't yours (owner, 2026-12-02: a shared "valerie" calendar showed up)

    func testOthersCalendarWarnsBeforeConfirming() {
        // Apple only now: Google searches only calendars you own (owner, 2026-12-02).
        let shared = Destination(provider: .apple, calendarID: "valerie", calendarName: "valerie")
        let e = event("ARCH 202a", date(10, 8, 10), in: shared, recurring: true, notYours: true)
        XCTAssertEqual(CommandChecks.notes(for: e, command: .delete),
                       ["⚠ This is on “valerie” — it changes their calendar too.", "Repeating event: only this one is deleted."])
        XCTAssertEqual(CommandChecks.notes(for: e, command: .move).first, "⚠ This is on “valerie” — it changes their calendar too.")
        XCTAssertEqual(CommandChecks.notes(for: event("Mine", date(10, 8, 10)), command: .move), [])
    }

    /// Only calendars you own (owner, 2026-12-02): your main calendar, or one Google records you as the data owner of.
    /// Google's "owner" access level also goes to people a calendar is shared with under "manage sharing", so it doesn't
    /// count; shared calendars are never requested, so no error or message can come from them.
    func testGoogleSearchesOnlyCalendarsYouOwn() throws {
        let json = """
        {"items": [
          {"id": "me@example.com", "summary": "me@example.com", "accessRole": "owner", "primary": true},
          {"id": "c_own@group.calendar.google.com", "summary": "Speedate", "accessRole": "owner", "dataOwner": "me@example.com"},
          {"id": "c_manage@group.calendar.google.com", "summary": "speedtest manage", "accessRole": "owner", "dataOwner": "friend@example.com"},
          {"id": "c_changes@group.calendar.google.com", "summary": "speedtest-share-test-MAKE CHANGES", "accessRole": "writer", "dataOwner": "friend@example.com"},
          {"id": "c_view@group.calendar.google.com", "summary": "speedtest view only", "accessRole": "reader", "dataOwner": "friend@example.com"},
          {"id": "valerie@example.com", "summary": "valerie@example.com", "accessRole": "writer"},
          {"id": "c_renamed@group.calendar.google.com", "summary": "ugly name", "summaryOverride": "Work", "accessRole": "owner", "dataOwner": "me@example.com"}
        ]}
        """
        let list = try GoogleEventRequests.ownedCalendars(Data(json.utf8))
        XCTAssertEqual(list.map(\.name), ["Main calendar", "Speedate", "Work"])
        XCTAssertFalse(list.contains { $0.name.contains("speedtest") })
        XCTAssertTrue(GoogleEventRequests.calendarList.contains("minAccessRole=owner"))
    }


    /// A shared calendar is never searched, so nothing is said about it (owner, 2026-12-02).
    @MainActor
    func testNoMessageAboutSharedCalendars() async {
        let mine = event("Studio review", date(10, 8, 10))
        let session = SlashSession(now: { self.now }, calendar: cal) { _ in [mine] }
        session.textChanged("/delete studio")
        await session.waitForFetches()
        XCTAssertNil(session.message)
        session.textChanged("/delete auto cad")
        XCTAssertEqual(session.message, "No upcoming events match “auto cad”.")
    }

    /// An hour that can't be read is said, not ignored (owner, 2026-12-02): "wed night 2" kept the old time silently.
    @MainActor
    func testUnreadableHourIsSaid() async {
        let lab = event("Office hours", date(10, 7, 9))
        let session = SlashSession(now: { self.now }, calendar: cal) { _ in [lab] }
        session.textChanged("/move office")
        await session.waitForFetches()
        _ = session.enter()
        session.textChanged("/move Office hours to wed night 2")
        guard case .move(_, nil, _, _) = session.state else { return XCTFail("\(session.state)") }
        XCTAssertEqual(session.message, "Couldn't read “2”: type 2am or 2pm")
        XCTAssertNil(session.enter())  // nothing to confirm
        session.textChanged("/move Office hours to wed 2pm")
        XCTAssertNil(session.message)
        XCTAssertNil(MovePlanner.unreadableHour(in: "dec 15", now: now, calendar: cal))
        XCTAssertNil(MovePlanner.unreadableHour(in: "in 2 days", now: now, calendar: cal))
        XCTAssertNil(MovePlanner.unreadableHour(in: "fri 3-5pm", now: now, calendar: cal))
        // Not hours (review 2026-12-02): counts of days, weeks, hours; "week 2"; an am/pm already typed.
        for typed in ["2 weeks", "next 2 weeks", "2 days later", "3 days from now", "in 3 hours", "week 3", "fri week 2",
                      "fri 2 hours later", "wed 9 30 am", "wed at 3 room 2", "wed 1:30 2", "next mon 9am", "the 5th", "12/5", "noon"] {
            XCTAssertNil(MovePlanner.unreadableHour(in: typed, now: now, calendar: cal), typed)
        }
        // A part-of-day word that can't use the hour: said, not silently replaced by its default time.
        XCTAssertEqual(MovePlanner.unreadableHour(in: "wed evening 2", now: now, calendar: cal), "Couldn't read “2”: type 2am or 2pm")
        // A meal or context word sets am/pm (owner, 2026-12-02): not flagged.
        for typed in ["tmr dinner 9", "fri dinner 8", "tmr breakfast 8", "wed lunch 1", "wed lunch 11", "wed lunch 12"] {
            XCTAssertNil(MovePlanner.unreadableHour(in: typed, now: now, calendar: cal), typed)
        }
        XCTAssertNil(MovePlanner.unreadableHour(in: "wed brunch 11", now: now, calendar: cal))
        // All-day events only change day, so the hour doesn't matter there.
        XCTAssertNotNil(MovePlanner.plan(event("Trip", date(10, 20, 0), allDay: true), typed: "wed night 2", now: now, calendar: cal))
    }

    // MARK: Order: events that already started come after those that haven't

    func testStartedEventsComeAfterUpcomingOnes() {
        let enrollment = event("Winter 2027 enrollment", date(10, 1, 9), minutes: 60 * 24 * 20)  // Oct 1–21, under way
        let party = event("Winter party", date(10, 10, 19))
        let fair = event("Winter fair", date(10, 7, 12))
        XCTAssertEqual(EventSearch.matches([enrollment, party, fair], query: "winter", now: now, calendar: cal).map(\.title),
                       ["Winter fair", "Winter party", "Winter 2027 enrollment"])
    }

    // MARK: A bare hour in /move is read from the event (owner, 2026-12-02: "tmr at 9" moved a 7 PM dinner to 9 AM)

    @MainActor
    func testMoveBareHourFollowsTheEventAndIsMarkedAsAGuess() async {
        let dinner = event("Dinner with bibbi", date(10, 7, 19))
        let session = SlashSession(now: { self.now }, calendar: cal) { _ in [dinner] }
        session.textChanged("/move din")
        await session.waitForFetches()
        XCTAssertEqual(session.enter(), .setText("/move Dinner with bibbi to "))
        session.textChanged("/move Dinner with bibbi to tmr at 9")
        XCTAssertEqual(session.oldToNew, "Wed Oct 7, 7:00–8:00 PM  →  Wed Oct 7, 9:00–10:00 PM (guess)")
        session.textChanged("/move Dinner with bibbi to tmr at 9pm")
        XCTAssertEqual(session.oldToNew, "Wed Oct 7, 7:00–8:00 PM  →  Wed Oct 7, 9:00–10:00 PM")
    }

    func testAppleEventsWithGuestsAreRefused() {
        let e = event("Review", date(10, 8, 10), in: mac, guests: 2)
        XCTAssertEqual(CommandChecks.blocked(e), "Has guests: change it in Calendar so you control the notices.")
        XCTAssertNil(CommandChecks.blocked(event("Review", date(10, 8, 10), in: mac)))
    }

    func testRepeatingEventNote() {
        let lecture = event("Lecture", date(10, 13, 10), guests: 2, recurring: true)
        XCTAssertEqual(CommandChecks.notes(for: lecture, command: .move),
                       ["Has 2 guests: they won't be notified.", "Repeating event: only this one changes."])
        XCTAssertEqual(CommandChecks.notes(for: event("Lecture", date(10, 13, 10), recurring: true), command: .delete),
                       ["Repeating event: only this one is deleted."])
    }

    // MARK: The popup's flow (search on "/", filter locally, pick, confirm)

    @MainActor
    func testFetchesOnceOnSlashThenFiltersLocally() async {
        var fetches = 0
        var clock = now
        let events = [event("Midterm 1", date(10, 23, 11), minutes: 50), event("Midterm 2", date(11, 20, 11), minutes: 50)]
        let session = SlashSession(now: { clock }, calendar: cal) { _ in fetches += 1; return events }
        session.textChanged("/")
        await session.waitForFetches()
        XCTAssertEqual(fetches, 1)
        guard case .commands(let options, 0, nil) = session.state else { return XCTFail("\(session.state)") }
        XCTAssertEqual(options.map(\.command), [.move, .delete])
        for text in ["/m", "/mo", "/move", "/move ", "/move m", "/move mid", "/move mid 2"] { session.textChanged(text) }
        await session.waitForFetches()
        XCTAssertEqual(fetches, 1)
        guard case .results(.move, let found, 0, nil) = session.state else { return XCTFail("\(session.state)") }
        XCTAssertEqual(found.map(\.title), ["Midterm 2"])

        // Over a minute later it fetches again.
        clock = now.addingTimeInterval(61)
        session.refreshIfStale()
        await session.waitForFetches()
        XCTAssertEqual(fetches, 2)
        // Closing the popup forgets everything.
        session.reset()
        XCTAssertEqual(session.state, .inactive)
        XCTAssertEqual(session.cachedCount, 0)
    }

    @MainActor
    func testPickMoveAndConfirm() async {
        let midterm = event("Midterm 2", date(11, 20, 11), minutes: 50, guests: 3, recurring: true)
        let session = SlashSession(now: { self.now }, calendar: cal) { _ in [midterm, self.event("Midterm 1", self.date(10, 23, 11))] }
        session.textChanged("/")
        XCTAssertEqual(session.enter(), .setText("/move "))  // Enter fills in the command
        session.textChanged("/mv mid")
        await session.waitForFetches()
        session.down()
        XCTAssertEqual(session.enter(), .setText("/mv Midterm 2 to "))
        session.textChanged("/mv Midterm 2 to ")
        guard case .move(let picked, nil, _, nil) = session.state else { return XCTFail("\(session.state)") }
        XCTAssertEqual(picked, midterm)
        XCTAssertNil(session.enter())
        XCTAssertEqual(session.message, "Type the new day or time, e.g. “fri 3pm”.")
        session.textChanged("/mv Midterm 2 to fri 3pm")
        guard case .move(_, let plan?, let notes, nil) = session.state else { return XCTFail("\(session.state)") }
        XCTAssertEqual(plan.start, date(10, 9, 15))
        XCTAssertEqual(notes, ["Has 3 guests: they won't be notified.", "Repeating event: only this one changes."])
        XCTAssertEqual(session.oldToNew, "Fri Nov 20, 11:00–11:50 AM  →  Fri Oct 9, 3:00–3:50 PM")
        XCTAssertEqual(session.enter(), .perform(.move(midterm, start: date(10, 9, 15), end: date(10, 9, 15, 50), isAllDay: false)))

        // Backspace into the event's name goes back to searching.
        session.textChanged("/mv Midterm ")
        guard case .results(.move, let again, _, _) = session.state else { return XCTFail("\(session.state)") }
        XCTAssertEqual(again.map(\.title), ["Midterm 1", "Midterm 2"])
    }

    @MainActor
    func testPickDeleteAndConfirm() async {
        let dinner = event("Dinner with Sam", date(10, 7, 19))
        let session = SlashSession(now: { self.now }, calendar: cal) { _ in [dinner] }
        session.textChanged("/cancel din")
        await session.waitForFetches()
        XCTAssertEqual(session.enter(), .setText("/cancel Dinner with Sam"))
        session.textChanged("/cancel Dinner with Sam")
        guard case .delete(dinner, [], nil) = session.state else { return XCTFail("\(session.state)") }
        XCTAssertEqual(session.confirmText, "Delete “Dinner with Sam” · Wed Oct 7?   ⏎ to confirm")
        XCTAssertEqual(session.enter(), .perform(.delete(dinner)))
    }

    @MainActor
    func testRefusedAndEmptyStates() async {
        let review = event("Review", date(10, 8, 10), in: mac, guests: 2)
        let session = SlashSession(now: { self.now }, calendar: cal) { _ in [review] }
        session.textChanged("/delete zebra")
        await session.waitForFetches()
        XCTAssertEqual(session.message, "No upcoming events match “zebra”.")
        session.textChanged("/delete rev")
        XCTAssertEqual(session.enter(), .setText("/delete Review"))
        session.textChanged("/delete Review")
        XCTAssertNil(session.enter())  // refused: nothing happens
        XCTAssertEqual(session.message, "Has guests: change it in Calendar so you control the notices.")
        session.textChanged("/frobnicate x")
        XCTAssertEqual(session.message, "No command “/frobnicate”. Try /move or /delete.")
    }

    @MainActor
    func testSearchFailureIsShown() async {
        struct Offline: LocalizedError { var errorDescription: String? { "No internet connection." } }
        let session = SlashSession(now: { self.now }, calendar: cal) { _ in throw Offline() }
        session.textChanged("/move x")
        await session.waitForFetches()
        XCTAssertEqual(session.message, "Couldn't search your calendar: No internet connection.")
    }

    // MARK: Running, Undo, the 10-minute "Undo delete", Recently added

    @MainActor
    final class FakeCalendar: CalendarEditing {
        var events: [String: CalendarEvent]
        var log: [String] = []
        init(_ list: [CalendarEvent]) { events = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) }) }
        func move(_ e: CalendarEvent, start: Date, end: Date, isAllDay: Bool) async throws -> CalendarEvent {
            var moved = events[e.id]!
            moved.start = start; moved.end = end; moved.isAllDay = isAllDay
            events[e.id] = moved
            log.append("move \(e.id)")
            return moved
        }
        func delete(_ e: CalendarEvent) async throws {
            events[e.id] = nil
            log.append("delete \(e.id)")
        }
        func restore(_ e: CalendarEvent) async throws -> CalendarEvent {
            var back = e
            back.id = e.id + "-restored"
            events[back.id] = back
            log.append("restore \(e.id)")
            return back
        }
    }

    @MainActor
    func testUndoMove() async throws {
        let midterm = event("Midterm 2", date(11, 20, 11), minutes: 50)
        let fake = FakeCalendar([midterm])
        var recent = RecentlyAdded(timeZone: Self.la)
        let runner = CommandRunner(editor: fake)
        let done = try await runner.run(.move(midterm, start: date(10, 9, 15), end: date(10, 9, 15, 50), isAllDay: false), now: now, recent: &recent)
        XCTAssertEqual(fake.events[midterm.id]?.start, date(10, 9, 15))
        XCTAssertEqual(done.bubbleTitle, "Moved “Midterm 2”")
        XCTAssertEqual(done.bubbleDetail(calendar: cal), "Fri Oct 9, 3:00 PM")
        XCTAssertEqual(recent.items.map { recent.line(for: $0).detail }, ["Fri Oct 9, 3:00 PM"])  // to the top, new time
        try await runner.undo(done, recent: &recent)
        XCTAssertEqual(fake.events[midterm.id]?.start, date(11, 20, 11))
        XCTAssertEqual(fake.events[midterm.id]?.end, date(11, 20, 11, 50))
        XCTAssertTrue(recent.items.isEmpty)  // it wasn't listed before
    }

    @MainActor
    func testUndoMoveOfAListedEventPutsBackItsOldLine() async throws {
        let dinner = event("Dinner", date(10, 7, 19), id: "d1")
        var draft = EventDraft(); draft.title = "Dinner"; draft.start = dinner.start; draft.end = dinner.end
        var recent = RecentlyAdded(timeZone: Self.la)
        recent.add(draft, eventID: "d1", in: classes)
        let runner = CommandRunner(editor: FakeCalendar([dinner]))
        let done = try await runner.run(.move(dinner, start: date(10, 8, 19), end: date(10, 8, 20), isAllDay: false), now: now, recent: &recent)
        XCTAssertEqual(recent.items.map { recent.line(for: $0).detail }, ["Thu Oct 8, 7:00 PM"])
        try await runner.undo(done, recent: &recent)
        XCTAssertEqual(recent.items.map { recent.line(for: $0).detail }, ["Wed Oct 7, 7:00 PM"])
    }

    @MainActor
    func testUndoDeleteAndTheTenMinuteMenuItem() async throws {
        let dinner = event("Dinner", date(10, 7, 19), id: "d1")
        var draft = EventDraft(); draft.title = "Dinner"; draft.start = dinner.start; draft.end = dinner.end
        var recent = RecentlyAdded(timeZone: Self.la)
        recent.add(draft, eventID: "d1", in: classes)
        let fake = FakeCalendar([dinner])
        let runner = CommandRunner(editor: fake)
        let done = try await runner.run(.delete(dinner), now: now, recent: &recent)
        XCTAssertNil(fake.events["d1"])
        XCTAssertEqual(done.bubbleTitle, "Deleted “Dinner”")
        XCTAssertTrue(recent.items.isEmpty)
        XCTAssertEqual(runner.undoDeleteItem(now: now.addingTimeInterval(9 * 60)), "Undo delete “Dinner”")
        XCTAssertNil(runner.undoDeleteItem(now: now.addingTimeInterval(10 * 60 + 1)))  // gone after 10 minutes

        try await runner.undoLastDelete(now: now.addingTimeInterval(60), recent: &recent)
        XCTAssertEqual(fake.log, ["delete d1", "restore d1"])
        XCTAssertNotNil(fake.events["d1-restored"])
        XCTAssertEqual(recent.items.map(\.eventID), ["d1-restored"])  // back in the list
        XCTAssertNil(runner.undoDeleteItem(now: now.addingTimeInterval(61)))  // used up
        // The bubble's Undo can't restore it a second time.
        try await runner.undo(done, recent: &recent)
        XCTAssertEqual(fake.log, ["delete d1", "restore d1"])
    }

    // MARK: Google requests: never notify guests, change only the one occurrence

    func testGoogleRequests() {
        let instance = event("Lecture", date(10, 13, 10), id: "abc123_20261013T170000Z", recurring: true)
        let list = GoogleEventRequests.list(calendarID: "classes@group.calendar.google.com",
                                            range: DateInterval(start: date(10, 6, 0), end: date(12, 6, 0)), pageToken: nil)
        let query = Dictionary(uniqueKeysWithValues: URLComponents(string: list)!.queryItems!.map { ($0.name, $0.value ?? "") })
        XCTAssertTrue(list.hasPrefix("calendars/classes%40group.calendar.google.com/events?"))
        XCTAssertEqual(query["singleEvents"], "true")  // occurrences one by one
        XCTAssertEqual(query["orderBy"], "startTime")
        XCTAssertEqual(query["timeMin"], "2026-10-06T07:00:00Z")
        XCTAssertEqual(query["timeMax"], "2026-12-06T08:00:00Z")

        let patch = GoogleEventRequests.change(instance)
        XCTAssertEqual(patch, "calendars/classes%40group.calendar.google.com/events/abc123_20261013T170000Z?sendUpdates=none")
        let body = GoogleEventRequests.moveBody(start: date(10, 16, 10), end: date(10, 16, 11), isAllDay: false, timeZone: Self.la)
        XCTAssertEqual((body["start"] as? [String: String])?["dateTime"], "2026-10-16T10:00:00-07:00")
        XCTAssertEqual((body["end"] as? [String: String])?["timeZone"], "America/Los_Angeles")
        let allDay = GoogleEventRequests.moveBody(start: date(10, 16, 0), end: date(10, 17, 0), isAllDay: true, timeZone: Self.la)
        XCTAssertEqual(allDay["start"] as? [String: String], ["date": "2026-10-16"])
        XCTAssertEqual(allDay["end"] as? [String: String], ["date": "2026-10-17"])
        XCTAssertEqual(GoogleEventRequests.restoreBody["status"] as? String, "confirmed")
    }

    func testGoogleEventListParsing() throws {
        let json = """
        {"items":[
          {"id":"a1","status":"confirmed","summary":"Midterm 2","location":"Pine Hall 120",
           "start":{"dateTime":"2026-11-20T11:00:00-08:00"},"end":{"dateTime":"2026-11-20T11:50:00-08:00"},
           "organizer":{"email":"classes@group.calendar.google.com","self":true},
           "attendees":[{"email":"me@example.com","self":true},{"email":"a@example.com"},{"email":"b@example.com"},
                        {"email":"room@resource.calendar.google.com","resource":true}]},
          {"id":"b2_20261013T170000Z","status":"confirmed","summary":"Lecture","recurringEventId":"b2",
           "start":{"dateTime":"2026-10-13T10:00:00-07:00"},"end":{"dateTime":"2026-10-13T11:15:00-07:00"}},
          {"id":"c3","status":"confirmed","summary":"Field trip","start":{"date":"2026-10-20"},"end":{"date":"2026-10-21"}},
          {"id":"d4","status":"cancelled","summary":"Gone","start":{"date":"2026-10-20"},"end":{"date":"2026-10-21"}},
          {"id":"e5","status":"confirmed","summary":"Their meeting",
           "start":{"dateTime":"2026-10-14T09:00:00-07:00"},"end":{"dateTime":"2026-10-14T10:00:00-07:00"},
           "organizer":{"email":"boss@example.com"},"attendees":[{"email":"me@example.com","self":true}]},
          {"id":"f6","status":"confirmed","eventType":"workingLocation","summary":"Home",
           "start":{"date":"2026-10-15"},"end":{"date":"2026-10-16"}}
        ],"nextPageToken":"p2"}
        """
        let page = try GoogleEventRequests.parse(Data(json.utf8), destination: classes, timeZone: Self.la)
        XCTAssertEqual(page.nextPageToken, "p2")
        XCTAssertEqual(page.events.map(\.id), ["a1", "b2_20261013T170000Z", "c3", "e5"])
        XCTAssertEqual(page.events[0].guestCount, 2)  // not you, not the room
        XCTAssertEqual(page.events[0].location, "Pine Hall 120")
        XCTAssertEqual(page.events[0].end, date(11, 20, 11, 50))
        XCTAssertTrue(page.events[1].isRecurring)
        XCTAssertTrue(page.events[2].isAllDay)
        XCTAssertEqual(page.events[2].start, date(10, 20, 0))
        XCTAssertEqual(page.events[2].end, date(10, 21, 0))
        XCTAssertTrue(page.events[3].organizedByOther)
        XCTAssertFalse(page.events[0].organizedByOther)
    }
}
