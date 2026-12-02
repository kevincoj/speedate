import Foundation

/// The commands typed after "/" in quick-add.
public enum SlashCommand: String, CaseIterable, Sendable {
    case move, delete

    /// Every name a command answers to, in the order they're offered.
    static let names: [(String, SlashCommand)] = [
        ("move", .move), ("mv", .move), ("reschedule", .move),
        ("delete", .delete), ("del", .delete), ("rm", .delete), ("cancel", .delete),
    ]

    public var summary: String {
        switch self {
        case .move: return "Move an event to a new time"
        case .delete: return "Delete an event"
        }
    }

    /// What the top box holds.
    public enum Reading: Equatable, Sendable {
        case notCommand
        /// "/" or "/mo": still choosing a command.
        case choosing(String)
        /// "/move midterm": the command (as typed) and what to search for.
        case command(SlashCommand, word: String, query: String)
        /// "/foo bar"
        case unknown(String)
    }

    public static func read(_ text: String) -> Reading {
        guard text.hasPrefix("/") else { return .notCommand }
        let body = text.dropFirst()
        guard let space = body.firstIndex(where: \.isWhitespace) else { return .choosing(String(body)) }
        let word = String(body[..<space])
        guard let command = names.first(where: { $0.0 == word.lowercased() })?.1 else { return .unknown(word) }
        let query = body[space...].drop { $0.isWhitespace }
        return .command(command, word: word, query: String(query))
    }

    /// The menu's lines for what's typed after "/": "/re" offers "/move (reschedule)".
    public static func options(matching typed: String) -> [SlashOption] {
        let typed = typed.lowercased()
        return allCases.compactMap { command in
            let own = names.filter { $0.1 == command }.map(\.0)
            if command.rawValue.hasPrefix(typed) { return SlashOption(command: command, alias: nil) }
            if let alias = own.first(where: { $0.hasPrefix(typed) }) { return SlashOption(command: command, alias: alias) }
            return nil
        }
    }
}

public struct SlashOption: Equatable, Sendable {
    public let command: SlashCommand
    /// The other name that matched what you typed, shown in brackets.
    public let alias: String?
    public var label: String { "/\(command.rawValue)" + (alias.map { " (\($0))" } ?? "") }
}

/// Finding the events a "/move" or "/delete" means: every typed word starts a word of the title, and date words
/// ("tue", "dec 15", "next mon", read like quick-add) pick the day.
public enum EventSearch {
    public static let days = 60
    public static let limit = 5

    public struct Query: Equatable, Sendable {
        public var words: [String]
        /// The day named in the search (start of day), if any.
        public var day: Date?
        /// A weekday that means today ("tue" on a Tuesday): the same day next week, used when nothing is left today.
        public var nextWeek: Date?
    }

    private static let finder = DateFinder()
    private static let fillers: Set<String> = ["on", "at", "this", "next", "for", "the"]

    public static func parse(_ text: String, now: Date, calendar: Calendar = .current) -> Query {
        let input = Shorthand.expand(text.trimmingCharacters(in: .whitespacesAndNewlines))
        var rest = input
        var day: Date?
        var nextWeek: Date?
        // Only a hit that names a day counts: a bare number ("midterm 2") is part of the title.
        if let hit = finder.find(in: input, now: now, calendar: calendar).first(where: \.hasDay) {
            day = calendar.startOfDay(for: hit.start)
            rest = input.blanking(hit.ranges)
            let said = hit.ranges.map { (input as NSString).substring(with: $0).lowercased() }.joined(separator: " ")
            if day == calendar.startOfDay(for: now), !said.contains("tod"), !said.contains("tonight") {
                nextWeek = calendar.date(byAdding: .day, value: 7, to: day!)
            }
        }
        let words = rest.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !fillers.contains($0) }
        return Query(words: words, day: day, nextWeek: nextWeek)
    }

    public static func matches(_ events: [CalendarEvent], query text: String, now: Date, calendar: Calendar = .current,
                               limit: Int = limit) -> [CalendarEvent] {
        matches(events, parse(text, now: now, calendar: calendar), now: now, calendar: calendar, limit: limit)
    }

    static func matches(_ events: [CalendarEvent], _ query: Query, now: Date, calendar: Calendar, limit: Int = limit) -> [CalendarEvent] {
        let found = filter(events, query, now: now, calendar: calendar, limit: limit)
        if found.isEmpty, let next = query.nextWeek {
            var later = query
            later.day = next
            later.nextWeek = nil
            return filter(events, later, now: now, calendar: calendar, limit: limit)
        }
        return found
    }

    private static func filter(_ events: [CalendarEvent], _ query: Query, now: Date, calendar: Calendar, limit: Int) -> [CalendarEvent] {
        let horizon = calendar.date(byAdding: .day, value: days + 1, to: calendar.startOfDay(for: now))!
        let found = events.filter { e in
            guard e.end > now, !e.organizedByOther else { return false }
            if let day = query.day {
                let next = calendar.date(byAdding: .day, value: 1, to: day)!
                guard e.start < next && e.end > day else { return false }
            } else if e.start >= horizon {
                return false
            }
            let titleWords = e.title.lowercased().split { !$0.isLetter && !$0.isNumber }
            return query.words.allSatisfy { w in titleWords.contains { $0.hasPrefix(w) } }
        }
        return Array(found.sorted { ($0.start, $0.title) < ($1.start, $1.title) }.prefix(limit))
    }

    /// The days to fetch when the popup opens: today and the next 60 days.
    public static func window(now: Date, calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        return DateInterval(start: today, end: calendar.date(byAdding: .day, value: days + 1, to: today)!)
    }
}

/// Where a "/move" puts the event. The length stays the same unless you type a range ("3-5pm").
public struct MovePlan: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var notes: [String]
}

public enum MovePlanner {
    private static let finder = DateFinder()

    /// nil until a day or time is typed (an all-day event needs a day).
    public static func plan(_ event: CalendarEvent, typed: String, now: Date, calendar: Calendar = .current) -> MovePlan? {
        let input = Shorthand.expand(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !input.isEmpty, let hit = finder.find(in: input, now: now, calendar: calendar).first else { return nil }

        if event.isAllDay {
            guard hit.hasDay else { return nil }
            let start = calendar.startOfDay(for: hit.start)
            let days = max(1, calendar.dateComponents([.day], from: calendar.startOfDay(for: event.start), to: event.end).day ?? 1)
            let end = calendar.date(byAdding: .day, value: days, to: start)!
            var notes: [String] = []
            if hit.hasTime { notes.append("All-day event: only the day changes.") }
            if start < calendar.startOfDay(for: now) { notes.append("⚠ This time has passed") }
            return MovePlan(start: start, end: end, isAllDay: true, notes: notes)
        }

        let day = calendar.startOfDay(for: hit.hasDay ? hit.start : event.start)
        let clock = calendar.dateComponents([.hour, .minute], from: hit.hasTime ? hit.start : event.start)
        guard let start = calendar.date(bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0, second: 0, of: day) else { return nil }
        let length = hit.hasTime && hit.duration > 0 ? hit.duration : event.end.timeIntervalSince(event.start)
        return MovePlan(start: start, end: start.addingTimeInterval(length), isAllDay: false,
                        notes: start < now ? ["⚠ This time has passed"] : [])
    }
}

/// What the popup says before you confirm.
public enum CommandChecks {
    /// Apple gives apps no way to stop the calendar's own notices to guests, so those events are left to Calendar.
    public static func blocked(_ event: CalendarEvent) -> String? {
        event.destination.provider == .apple && event.guestCount > 0
            ? "Has guests: change it in Calendar so you control the notices." : nil
    }

    public static func notes(for event: CalendarEvent, command: SlashCommand) -> [String] {
        var notes: [String] = []
        if event.guestCount > 0 && blocked(event) == nil {
            notes.append("Has \(event.guestCount) guest\(event.guestCount == 1 ? "" : "s"): they won't be notified.")
        }
        if event.isRecurring {
            notes.append(command == .move ? "Repeating event: only this one changes." : "Repeating event: only this one is deleted.")
        }
        return notes
    }
}
