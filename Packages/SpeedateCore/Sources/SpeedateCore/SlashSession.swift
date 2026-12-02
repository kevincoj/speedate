import Foundation

/// A search that worked except for calendars that couldn't be read (e.g. Google won't let Speedate read one shared
/// with you): the events found, and those calendars' names, shown under the results.
public struct SearchGaps: Error, Sendable {
    public var events: [CalendarEvent]
    public var unreadable: [String]
    public init(events: [CalendarEvent], unreadable: [String]) {
        self.events = events
        self.unreadable = unreadable
    }
}

/// What a confirmed command asks for.
public enum SlashRequest: Equatable, Sendable {
    case move(CalendarEvent, start: Date, end: Date, isAllDay: Bool)
    case delete(CalendarEvent)
}

/// The quick-add popup while a "/" command is typed: which menu or list it shows, and what the keys do.
/// Your upcoming events are fetched once when "/" is typed (again after a minute) and filtered as you type.
/// Nothing is stored: `reset()` forgets them when the popup closes.
@MainActor
public final class SlashSession {
    public enum State: Equatable {
        case inactive
        case commands(options: [SlashOption], selected: Int, unknown: String?)
        /// The first fetch hasn't come back yet.
        case searching(SlashCommand)
        case results(SlashCommand, [CalendarEvent], selected: Int, message: String?)
        case move(CalendarEvent, MovePlan?, notes: [String], blocked: String?)
        case delete(CalendarEvent, notes: [String], blocked: String?)
    }

    public enum Action: Equatable {
        case setText(String)
        case perform(SlashRequest)
    }

    public private(set) var state: State = .inactive
    /// A one-off note under the list (e.g. after Enter with nothing to do).
    private var note: String?
    /// Called when a fetch finishes and the popup should redraw.
    public var onChange: (() -> Void)?

    private let now: () -> Date
    private let calendar: Calendar
    private let fetch: (DateInterval) async throws -> [CalendarEvent]
    private var fetched: [(range: DateInterval, at: Date, events: [CalendarEvent])] = []
    private var inFlight: [DateInterval: Task<Void, Never>] = [:]
    private var fetchError: String?
    /// Calendars that couldn't be searched, by name.
    private var unreadable: [String] = []
    private var text = ""
    private var picked: (event: CalendarEvent, command: SlashCommand, prefix: String)?

    public init(now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
                fetch: @escaping (DateInterval) async throws -> [CalendarEvent]) {
        self.now = now
        self.calendar = calendar
        self.fetch = fetch
    }

    // MARK: Typing and keys

    public func textChanged(_ newText: String) {
        let changed = newText != text
        text = newText
        if changed { note = nil }
        update(keepSelection: !changed, mayFetch: true)
    }

    public func up() { moveSelection(-1) }
    public func down() { moveSelection(1) }

    public func enter() -> Action? {
        switch state {
        case .commands(let options, let selected, _):
            guard !options.isEmpty else { return nil }
            return .setText("/\(options[selected].command.rawValue) ")
        case .results(let command, let events, let selected, _):
            guard !events.isEmpty, case .command(_, let word, _) = SlashCommand.read(text) else { return nil }
            let event = events[selected]
            let prefix = command == .move ? "/\(word) \(event.title) to " : "/\(word) \(event.title)"
            picked = (event, command, prefix)
            return .setText(prefix)
        case .move(let event, let plan, _, let blocked):
            if let blocked { note = blocked; return nil }
            guard let plan else {
                note = "Type the new day or time, e.g. “fri 3pm”."
                return nil
            }
            return .perform(.move(event, start: plan.start, end: plan.end, isAllDay: plan.isAllDay))
        case .delete(let event, _, let blocked):
            if let blocked { note = blocked; return nil }
            return .perform(.delete(event))
        case .inactive, .searching:
            return nil
        }
    }

    /// Tab fills in a command or picks an event, like Enter; it never confirms.
    public func tab() -> Action? {
        switch state {
        case .commands, .results: return enter()
        default: return nil
        }
    }

    /// The popup closed: forget the events and any pick.
    public func reset() {
        for task in inFlight.values { task.cancel() }
        inFlight = [:]
        fetched = []
        fetchError = nil
        unreadable = []
        picked = nil
        text = ""
        note = nil
        state = .inactive
    }

    /// Called every so often while the popup is open: fetches again after a minute.
    public func refreshIfStale() {
        guard state != .inactive else { return }
        let window = EventSearch.window(now: now(), calendar: calendar)
        if let base = fetched.first(where: { $0.range.start == window.start }), now().timeIntervalSince(base.at) <= 60 { return }
        load(window)
    }

    // MARK: What the popup shows

    /// The line under the list: no matches, a refusal, a search problem, or what to type next.
    public var message: String? {
        if let note { return note }
        switch state {
        case .commands(_, _, let unknown?): return "No command “/\(unknown)”. Try /move or /delete."
        case .results(_, _, _, let message):
            let gaps = unreadable.isEmpty ? nil
                : "Can't search \(unreadable.map { "“\($0)”" }.joined(separator: ", ")): Speedate's Google permission doesn't cover calendars shared to you."
            let lines = [message, gaps].compactMap { $0 }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        case .move(_, _, _, let blocked?), .delete(_, _, let blocked?): return blocked
        default: return nil
        }
    }

    /// "Fri Nov 20, 11:00–11:50 AM  →  Fri Oct 9, 3:00–3:50 PM"
    public var oldToNew: String? {
        guard case .move(let event, let plan?, _, _) = state else { return nil }
        var moved = event
        moved.start = plan.start
        moved.end = plan.end
        moved.isAllDay = plan.isAllDay
        return "\(event.whenText(now: now(), calendar: calendar))  →  \(moved.whenText(now: now(), calendar: calendar))" + (plan.isGuess ? " (guess)" : "")
    }

    /// "Delete “Dinner with Sam” · Wed Oct 7?   ⏎ to confirm"
    public var confirmText: String? {
        guard case .delete(let event, _, _) = state else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        let sameYear = calendar.component(.year, from: event.start) == calendar.component(.year, from: now())
        f.dateFormat = sameYear ? "EEE MMM d" : "EEE MMM d, yyyy"
        return "Delete “\(event.title)” · \(f.string(from: event.start))?   ⏎ to confirm"
    }

    public var cachedCount: Int { allEvents.count }

    /// Tests: waits until every fetch has come back.
    public func waitForFetches() async {
        while let task = inFlight.values.first { await task.value }
    }

    // MARK: Working it out

    private var allEvents: [CalendarEvent] {
        var seen = Set<String>()
        return fetched.flatMap(\.events).filter { seen.insert($0.key).inserted }
    }

    /// `mayFetch: false` after a fetch finishes, so a failed search isn't retried until you type again.
    private func update(keepSelection: Bool, mayFetch: Bool = true) {
        let old = state
        if let p = picked {
            let trimmed = p.prefix.trimmingCharacters(in: .whitespaces)
            if p.command == .move, text.hasPrefix(p.prefix) || text == trimmed {
                let typed = text.hasPrefix(p.prefix) ? String(text.dropFirst(p.prefix.count)) : ""
                let plan = MovePlanner.plan(p.event, typed: typed, now: now(), calendar: calendar)
                let notes = CommandChecks.notes(for: p.event, command: .move) + (plan?.notes ?? [])
                state = .move(p.event, plan, notes: notes, blocked: CommandChecks.blocked(p.event))
                return
            }
            if p.command == .delete, text.trimmingCharacters(in: .whitespaces) == trimmed {
                state = .delete(p.event, notes: CommandChecks.notes(for: p.event, command: .delete), blocked: CommandChecks.blocked(p.event))
                return
            }
            picked = nil
        }

        switch SlashCommand.read(text) {
        case .notCommand:
            state = .inactive
        case .choosing(let typed):
            if mayFetch { loadWindowIfNeeded() }
            let options = SlashCommand.options(matching: typed)
            state = .commands(options: options, selected: selection(old, keep: keepSelection, count: options.count),
                              unknown: options.isEmpty ? typed : nil)
        case .unknown(let word):
            state = .commands(options: [], selected: 0, unknown: word)
        case .command(let command, _, let queryText):
            let query = EventSearch.parse(queryText, now: now(), calendar: calendar)
            if mayFetch || fetchError == nil {
                loadWindowIfNeeded()
                if let day = query.day { loadDayIfNeeded(day) }
                if let next = query.nextWeek { loadDayIfNeeded(next) }
            }
            let waiting = fetched.isEmpty || ([query.day, query.nextWeek].compactMap { $0 }.contains { d in !fetched.contains { $0.range.contains(d) } })
            if waiting && fetchError == nil && !inFlight.isEmpty {
                state = .searching(command)
                return
            }
            let found = EventSearch.matches(allEvents, query, now: now(), calendar: calendar)
            var message: String?
            if let fetchError {
                message = "Couldn't search your calendar: \(fetchError)"
            } else if found.isEmpty {
                let q = queryText.trimmingCharacters(in: .whitespaces)
                message = q.isEmpty ? "No upcoming events." : "No upcoming events match “\(q)”."
            }
            state = .results(command, found, selected: selection(old, keep: keepSelection, count: found.count), message: message)
        }
    }

    private func selection(_ old: State, keep: Bool, count: Int) -> Int {
        guard keep, count > 0 else { return 0 }
        switch old {
        case .commands(_, let s, _), .results(_, _, let s, _): return min(s, count - 1)
        default: return 0
        }
    }

    private func moveSelection(_ step: Int) {
        switch state {
        case .commands(let options, let s, let unknown) where !options.isEmpty:
            state = .commands(options: options, selected: (s + step + options.count) % options.count, unknown: unknown)
        case .results(let command, let events, let s, let message) where !events.isEmpty:
            state = .results(command, events, selected: min(max(s + step, 0), events.count - 1), message: message)
        default:
            break
        }
    }

    private func loadWindowIfNeeded() {
        let window = EventSearch.window(now: now(), calendar: calendar)
        if fetched.contains(where: { $0.range.start == window.start }) || inFlight[window] != nil { return }
        load(window)
    }

    /// A day past what's been fetched ("/delete final feb 12"): that day too.
    private func loadDayIfNeeded(_ day: Date) {
        guard !fetched.contains(where: { $0.range.contains(day) }),
              !inFlight.keys.contains(where: { $0.contains(day) }) else { return }
        let next = calendar.date(byAdding: .day, value: 1, to: day)!
        load(DateInterval(start: day, end: next))
    }

    private func load(_ range: DateInterval) {
        guard inFlight[range] == nil else { return }
        let started = now()
        inFlight[range] = Task { [weak self] in
            guard let self else { return }
            do {
                var events: [CalendarEvent]
                do {
                    events = try await self.fetch(range)
                } catch let gaps as SearchGaps {
                    events = gaps.events
                    for name in gaps.unreadable where !self.unreadable.contains(name) { self.unreadable.append(name) }
                }
                guard !Task.isCancelled else { self.inFlight[range] = nil; return }
                self.fetched.removeAll { $0.range == range }
                self.fetched.append((range, started, events))
                self.fetchError = nil
            } catch {
                guard !Task.isCancelled else { self.inFlight[range] = nil; return }
                self.fetchError = error.localizedDescription
            }
            self.inFlight[range] = nil
            self.update(keepSelection: true, mayFetch: false)
            self.onChange?()
        }
    }
}
