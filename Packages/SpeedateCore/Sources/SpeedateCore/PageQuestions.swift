import Foundation

/// A question a captured page asks once, at the top of the checklist (owner 2026-12-05: captures never guess the date
/// itself on lists and syllabi). Answering it fills in every row that waits for it.
public enum PageQuestion: String, Codable, Equatable, Sendable {
    /// "Week 1 starts: …" (rows use week numbers) or "Classes start: …" (weekly classes with no first day on the page).
    case termStart
    /// "Which year?": a list with no year, no term line and no timestamp.
    case year
    /// "Relative dates count from:": the day a list's relative phrases were written.
    case from
}

public enum PageAnswer: Equatable, Sendable {
    /// Any day in week 1 (weeks run Monday–Sunday). Weekly classes start on their first class day on or after it.
    case termStart(Date)
    /// The year of the list's first date; dates more than 3 months before that one's month run into the next year
    /// (a fall list from Oct to Jan).
    case year(Int)
    case from(Date)
}

/// What an unknown row is waiting for, and what it keeps from what was read (time of day, length).
public struct PendingDate: Codable, Equatable, Sendable {
    public enum Need: Codable, Equatable, Sendable {
        /// "Friday of week 3" (weekday 1 = Sunday).
        case week(Int, weekday: Int)
        /// A weekly class with no first day on the page: its first class day once classes start.
        case classesStart
        /// Month and day, no year.
        case year(month: Int, day: Int)
        /// Calendar days counted from the page's answer (tomorrow is always one day later).
        case relative(days: Int)
        /// The Monday of the week after the page's answer.
        case nextWeek
        /// A weekday on a list with nothing to count from: only a typed date resolves it.
        case date
    }
    public var need: Need
    /// Start time of a timed row (nil = all day).
    public var hour: Int?
    public var minute: Int?
    public var length: TimeInterval
    /// Start's calendar-day offset from the stated day (a midnight deadline starts the previous evening).
    public var dayOffset: Int?
    /// The date words as read ("Mon 4pm"), shown on a row waiting for a typed date.
    public var said: String?

    public var question: PageQuestion? {
        switch need {
        case .week, .classesStart: return .termStart
        case .year: return .year
        case .relative, .nextWeek: return .from
        case .date: return nil
        }
    }

    /// What the row shows instead of a date: "Fri of week 3 · which week?", "Jan 12 · which year?".
    public var label: String {
        let days = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let months = ["", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        switch need {
        case .week(let n, let w): return "\(days[w]) of week \(n) · which week?"
        case .classesStart: return "Weekly · when do classes start?"
        case .year(let m, let d): return "\(months[m]) \(d) · which year?"
        case .relative, .nextWeek: return "\(said ?? "Relative date") · counts from the date above"
        case .date: return said.map { "\($0) · which week?" } ?? "Which date?"
        }
    }

    /// Captures the time of day and length of a draft whose date is a placeholder.
    public init(_ need: Need, from draft: EventDraft, calendar: Calendar, statedDay: Date? = nil) {
        self.need = need
        if let s = draft.start, !draft.isAllDay {
            let c = calendar.dateComponents([.hour, .minute], from: s)
            hour = c.hour
            minute = c.minute
            if let statedDay {
                dayOffset = calendar.dateComponents([.day], from: calendar.startOfDay(for: statedDay),
                                                    to: calendar.startOfDay(for: s)).day
            }
        }
        length = draft.start.flatMap { s in draft.end.map { $0.timeIntervalSince(s) } } ?? 0
    }
}

public enum PageAnswers {
    /// Fills in every row that waits for this answer; other rows are left alone.
    public static func apply(_ answer: PageAnswer, to drafts: [EventDraft], calendar: Calendar) -> [EventDraft] {
        let anchorMonth = drafts.lazy.compactMap { d -> Int? in
            if case .year(let m, _)? = d.pending?.need { return m }
            return nil
        }.first
        return drafts.map { d in
            guard let p = d.pending else { return d }
            switch (answer, p.need) {
            case (.termStart(let any), .week(let n, let w)):
                let monday = Self.monday(of: any, calendar: calendar)
                let offset = (n - 1) * 7 + (w + 5) % 7
                return fill(d, p, day: calendar.date(byAdding: .day, value: offset, to: monday)!, calendar: calendar)
            case (.termStart(let any), .classesStart):
                let first = calendar.startOfDay(for: any)
                let weekdays = d.repeats?.weekdays.isEmpty == false ? d.repeats!.weekdays : Array(1...7)
                let day = (0..<7).map { calendar.date(byAdding: .day, value: $0, to: first)! }
                    .first { weekdays.contains(calendar.component(.weekday, from: $0)) } ?? first
                var out = fill(d, p, day: day, calendar: calendar)
                // The series keeps its length: the last day moves with the first.
                if var r = out.repeats, let oldStart = d.start, let until = r.until {
                    let shift = calendar.dateComponents([.day], from: calendar.startOfDay(for: oldStart), to: day).day ?? 0
                    r.until = calendar.date(byAdding: .day, value: shift, to: until)
                    r.startConfidence = .confident
                    out.repeats = r
                }
                return out
            case (.year(let y), .year(let m, let dd)):
                let year = y + ((anchorMonth.map { m < $0 - 3 } ?? false) ? 1 : 0)
                guard let day = calendar.date(from: DateComponents(year: year, month: m, day: dd)) else { return d }
                return fill(d, p, day: day, calendar: calendar)
            case (.from(let from), .relative(let days)):
                let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: from))!
                return fill(d, p, day: day, calendar: calendar)
            case (.from(let from), .nextWeek):
                let day = calendar.date(byAdding: .day, value: 7, to: monday(of: from, calendar: calendar))!
                return fill(d, p, day: day, calendar: calendar)
            default:
                return d
            }
        }
    }

    /// Weeks run Monday–Sunday.
    static func monday(of date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        let back = (calendar.component(.weekday, from: day) + 5) % 7
        return calendar.date(byAdding: .day, value: -back, to: day)!
    }

    static func fill(_ d: EventDraft, _ p: PendingDate, day: Date, calendar: Calendar) -> EventDraft {
        var out = d
        if p.question == .from, let written = d.writtenTime,
           let instant = DateFinder.resolveWrittenTime(written, on: day, calendar: calendar) {
            // The written time is the deadline's end, or the event's start. Convert it on the answered day, before
            // applying the entry's length; a local clock and day offset from the capture can differ across DST.
            let start = d.isDeadline ? instant.addingTimeInterval(-p.length) : instant
            out.start = start
            out.end = start.addingTimeInterval(p.length)
        } else if p.question == .from, d.isDeadline, !d.isAllDay, let end = d.end {
            // Resolve the due clock before subtracting the duration: the captured start may have crossed a DST gap.
            let clock = calendar.dateComponents([.hour, .minute], from: end)
            guard let hour = clock.hour, let minute = clock.minute,
                  let due = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { return d }
            out.end = due
            out.start = due.addingTimeInterval(-p.length)
        } else {
            let day = calendar.date(byAdding: .day, value: p.dayOffset ?? 0, to: day) ?? day
            if let h = p.hour, let mi = p.minute, let start = calendar.date(bySettingHour: h, minute: mi, second: 0, of: day) {
                out.start = start
                out.end = start.addingTimeInterval(p.length)
            } else {
                out.start = day
                out.end = day
            }
        }
        out.pending = nil
        out.dateConfidence = .confident
        return out
    }
}
