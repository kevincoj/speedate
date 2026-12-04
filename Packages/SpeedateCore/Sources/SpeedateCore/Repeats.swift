import Foundation

/// A repeating event: on some days of the week (or every day), every `interval` weeks, until a last day.
public struct Repeat: Codable, Equatable, Sendable {
    /// Calendar weekday numbers (1 = Sunday), sorted. Empty = every day.
    public var weekdays: [Int]
    /// 1 = every week (or day), 2 = every other week.
    public var interval: Int
    /// The last day it can happen (start of that day); nil = no end.
    public var until: Date?
    /// `.guess` when the end is the 10-week default for classes.
    public var endConfidence: Confidence
    /// Captures only: .guess when nothing on screen gave the first day ("from Fri Dec 4 (guess)"); nil when typed.
    public var startConfidence: Confidence?

    /// Days it doesn't happen (start of each day, sorted): holidays and "no class" days read from a capture.
    /// Optional so events saved before skips existed still load.
    public var skips: [Date]?
    public var skipped: [Date] { skips ?? [] }

    public var isDaily: Bool { weekdays.isEmpty }

    public init(weekdays: [Int], interval: Int = 1, until: Date? = nil, endConfidence: Confidence = .confident) {
        self.weekdays = weekdays.sorted()
        self.interval = interval
        self.until = until
        self.endConfidence = endConfidence
    }

    /// How long a class repeats when nothing says (owner, 2026-12-03: about a quarter).
    public static let classWeeks = 10

    func happens(on day: Date, first: Date, calendar: Calendar) -> Bool {
        if !isDaily, !weekdays.contains(calendar.component(.weekday, from: day)) { return false }
        guard interval > 1 else { return true }
        // Every other week: count weeks from the week of the first one.
        let weekOf = { (d: Date) in calendar.dateInterval(of: .weekOfYear, for: d)?.start ?? d }
        let weeks = (calendar.dateComponents([.day], from: weekOf(first), to: weekOf(day)).day ?? 0) / 7
        return weeks % interval == 0
    }

    /// The last day it happens on or before `limit`.
    public func lastDay(onOrBefore limit: Date, first: Date, calendar: Calendar) -> Date {
        var d = calendar.startOfDay(for: limit)
        let start = calendar.startOfDay(for: first)
        while d > start, !happens(on: d, first: first, calendar: calendar) {
            d = calendar.date(byAdding: .day, value: -1, to: d)!
        }
        return d
    }

    /// The end of the last day: what calendars are given as the end of the series.
    public func lastMoment(calendar: Calendar) -> Date? {
        until.map { calendar.date(byAdding: DateComponents(day: 1, second: -1), to: calendar.startOfDay(for: $0))! }
    }

    /// The skipped days that are still class days (after the first day or the days were changed by typing on a row).
    public func activeSkips(first: Date, calendar: Calendar) -> [Date] {
        let firstDay = calendar.startOfDay(for: first)
        return skipped.filter { d in d >= firstDay && (until.map { d <= $0 } ?? true) && happens(on: d, first: first, calendar: calendar) }
    }

    /// Google's skipped days: "EXDATE;TZID=America/Los_Angeles:20270118T100000,…" (at the class's own time),
    /// or "EXDATE;VALUE=DATE:20270118" for all-day events. nil when nothing is skipped.
    public func exdate(allDay: Bool, first: Date, calendar: Calendar) -> String? {
        let days = activeSkips(first: first, calendar: calendar)
        guard !days.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        if allDay {
            f.dateFormat = "yyyyMMdd"
            return "EXDATE;VALUE=DATE:" + days.map(f.string).joined(separator: ",")
        }
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        let time = calendar.dateComponents([.hour, .minute, .second], from: first)
        let stamps = days.compactMap { calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: $0) }
        return "EXDATE;TZID=\(calendar.timeZone.identifier):" + stamps.map(f.string).joined(separator: ",")
    }

    /// Google Calendar's rule, e.g. "RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR;UNTIL=20270211T075959Z".
    /// All-day events end on a date; timed ones at the end of the last day, written in UTC.
    public func rrule(allDay: Bool, calendar: Calendar) -> String {
        let codes = ["", "SU", "MO", "TU", "WE", "TH", "FR", "SA"]
        var parts = [isDaily ? "FREQ=DAILY" : "FREQ=WEEKLY"]
        if interval > 1 { parts.append("INTERVAL=\(interval)") }
        if !isDaily { parts.append("BYDAY=" + weekdays.map { codes[$0] }.joined(separator: ",")) }
        if let until, let last = lastMoment(calendar: calendar) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            if allDay {
                f.timeZone = calendar.timeZone
                f.dateFormat = "yyyyMMdd"
                parts.append("UNTIL=" + f.string(from: until))
            } else {
                f.timeZone = TimeZone(identifier: "UTC")
                f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
                parts.append("UNTIL=" + f.string(from: last))
            }
        }
        return "RRULE:" + parts.joined(separator: ";")
    }

    /// "Mon, Wed, Fri", "every day", "weekdays", "every Friday", "every other week: Tue".
    public func daysText(calendar: Calendar = .current) -> String {
        let short = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let long = ["", "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let days: String
        if isDaily { days = "every day" }
        else if weekdays == [2, 3, 4, 5, 6] { days = "weekdays" }
        else if weekdays.count == 1 { days = "every " + long[weekdays[0]] }
        else { days = weekdays.map { short[$0] }.joined(separator: ", ") }
        return interval == 2 ? "every other week: " + days.replacingOccurrences(of: "every ", with: "") : days
    }

    /// "until Wed Feb 10" (year when it isn't this year), "no end date".
    /// The Repeats line in pieces, each marked when it's a guess (shown in italics):
    /// typed: "Mon, Wed, Fri" · "until Wed Feb 10"; captured: "Tue, Thu" · "from Thu Dec 3 (guess)" · "until Tue Feb 9 (guess)".
    public func pieces(first: Date?, now: Date = Date(), calendar: Calendar = .current) -> [(text: String, isGuess: Bool)] {
        var out: [(text: String, isGuess: Bool)] = [(daysText(calendar: calendar), false)]
        let captured = startConfidence != nil
        if captured, let first {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = calendar.timeZone
            f.dateFormat = calendar.component(.year, from: first) == calendar.component(.year, from: now) ? "EEE MMM d" : "EEE MMM d, yyyy"
            let guess = startConfidence == .guess
            out.append(("from " + f.string(from: first) + (guess ? " (guess)" : ""), guess))
        }
        let endGuess = until != nil && endConfidence == .guess
        out.append((endText(now: now, calendar: calendar) + (captured && endGuess ? " (guess)" : ""), endGuess))
        if let first {
            let days = activeSkips(first: first, calendar: calendar)
            if !days.isEmpty {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.timeZone = calendar.timeZone
                out.append(("skips " + days.map { d in
                    f.dateFormat = calendar.component(.year, from: d) == calendar.component(.year, from: now) ? "EEE MMM d" : "EEE MMM d, yyyy"
                    return f.string(from: d)
                }.joined(separator: ", "), false))
            }
        }
        return out
    }

    public func endText(now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let until else { return "no end date" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = calendar.component(.year, from: until) == calendar.component(.year, from: now) ? "EEE MMM d" : "EEE MMM d, yyyy"
        return "until " + f.string(from: until)
    }
}

/// What a repeat phrase says, before it's tied to a first date.
struct RepeatMatch {
    /// Removed from the text before dates and the title are read.
    var ranges: [NSRange] = []
    /// nil = the phrase names no days ("weekly", "every other week"): the event's own day is used.
    var weekdays: [Int]?
    var isDaily = false
    var interval = 1
    /// "until Dec 11": the date's text.
    var untilRange: NSRange?
    /// "for 10 weeks".
    var forWeeks: Int?
    /// "starting Jan 4": the date's text.
    var startRange: NSRange?
}

/// Finds repeat phrases in typed text (owner, 2026-12-03): a set of days (mwf, tth, MW, T/Th, days joined by
/// "/", "&" or "and", Mon–Fri, M–F), weekdays, daily, every …, weekly, every other week. "Tue or Thu" and a single
/// day don't repeat.
enum RepeatFinder {
    private static let wd = Patterns.weekdayNames
    /// A day name, plural allowed inside sets ("tuesdays and thursdays").
    private static let dayName = #"(?:\#(wd))s?"#
    private static let letter = #"(?:m|tu|th|t|w|r|f|sa|su)"#

    private static let everyOtherWeek = Patterns.regex(#"\b(?:every\s+other\s+week|every\s+(?:2|two)\s+weeks|bi-?weekly)\b"#)
    private static let everyOtherDay = Patterns.regex(#"\bevery\s+other\s+(\#(dayName))\b"#)
    private static let weekdaysWord = Patterns.regex(#"\b(?:(?:on\s+)?weekdays|every\s+weekday)\b"#)
    private static let daily = Patterns.regex(#"\b(?:daily|every\s*day)\b"#)
    private static let weekly = Patterns.regex(#"\b(?:weekly|every\s+week)\b"#)
    /// "Mon–Fri", "M-F", "monday through friday", "mon to fri" (not after "from": "from mon to wed" is one span).
    private static let dayRange = Patterns.regex(#"(?<!\bfrom\s)\b(\#(dayName)|\#(letter))\s*(?:-|–|—|\bthrough\b|\bthru\b|\bto\b)\s*(\#(dayName)|\#(letter))\b"#)
    /// "every friday", "every tue and thu".
    private static let every = Patterns.regex(#"\bevery\s+(\#(dayName)(?:\s*(?:/|&|,|\band\b)\s*\#(dayName))*)\b"#)
    /// "tue/thu", "mon & wed", "monday and thursday", "mon, wed and fri".
    private static let joinedNames = Patterns.regex(#"\b(\#(dayName)(?:\s*(?:/|&|,|\band\b)\s*\#(dayName))+)\b"#)
    /// "T/Th", "M/W/F".
    private static let joinedLetters = Patterns.regex(#"\b(\#(letter)(?:/\#(letter))+)\b"#)
    /// "mwf", "tth", "MW", "tr".
    /// Not a course code made of day letters ("MTH 61 •", "MW 101,"): a number that isn't a time, then a break.
    private static let letterRun = Patterns.regex(#"\b((?:m|tu|th|t|w|r|f){2,5})\b(?!\s+(?:[a-z]\d{1,3}[a-z]{0,2}|\d{1,3}(?![ap]\.?m\b)[a-z]{1,2}|1[3-9]|[2-9]\d|\d{3})\s*(?:[•·|,;]|$))"#)

    /// "until", "through", "ends", ", ending on", "and ends".
    private static let until = Patterns.regex(#"(?:,\s*|\band\s+)?\b(?:until|till|thru|through|(?:ends|ending)(?:\s+on)?)\s+"#)
    private static let untilOnPages = Patterns.regex(#"\b(?:until|till|thru|through)\s+"#)
    /// Between a first and a last day: "jan 2 to march 25", "jan 2 - mar 25".
    private static let dateSpan = Patterns.regex(#"^\s*(?:to|-|–|—)\s*$"#)
    private static let start = Patterns.regex(#"\b(?:starting|starts|beginning|begins|from)\s+(?:on\s+)?"#)
    private static let forWeeks = Patterns.regex(#"\bfor\s+(\d{1,2}|a|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\s+weeks?\b"#)

    /// `requireDays: false` (typing on a repeating row): also returns just an end or start ("until mar 12").
    /// `typed: false` (captured pages): no "jan 2 to mar 25" spans and no "ends …": on a page those are usually other
    /// things (a midterm window, winter break, "Registration ends Jan 15"), not the class's first and last day.
    static func find(in text: String, requireDays: Bool = true, typed: Bool = true) -> RepeatMatch? {
        var m = RepeatMatch()
        var found = false
        func free(_ r: NSRange) -> Bool { !m.ranges.contains { NSIntersectionRange($0, r).length > 0 } }
        func take(_ r: NSRange) { m.ranges.append(r); found = true }

        for x in everyOtherWeek.allMatches(in: text) where free(x.range) {
            m.interval = 2
            take(x.range)
        }
        for x in everyOtherDay.allMatches(in: text) where free(x.range) {
            guard let d = Patterns.weekdayNumber(text.substring(x.range(at: 1))) else { continue }
            m.interval = 2
            m.weekdays = [d]
            take(x.range)
        }
        if m.weekdays == nil, let x = weekdaysWord.firstMatch(in: text), free(x.range) {
            m.weekdays = [2, 3, 4, 5, 6]
            take(x.range)
        }
        if m.weekdays == nil, let x = daily.firstMatch(in: text), free(x.range) {
            m.isDaily = true
            m.weekdays = []
            take(x.range)
        }
        if m.weekdays == nil {
            for x in dayRange.allMatches(in: text) where free(x.range) {
                // A schedule starts the week (Sun or Mon: Mon–Fri, Mon–Sat, Sun–Thu) or stays within Mon–Fri (Tue–Thu);
                // other ranges ("thu–sat", "fri–sun", "sat–mon") are one trip.
                guard let a = day(text.substring(x.range(at: 1))), let b = day(text.substring(x.range(at: 2))), a < b,
                      a <= 2 || b <= 6 else { continue }
                m.weekdays = Array(a...b)
                take(x.range)
                break
            }
        }
        if m.weekdays == nil, let x = every.firstMatch(in: text), free(x.range), let days = names(text.substring(x.range(at: 1))) {
            m.weekdays = days
            take(x.range)
        }
        if m.weekdays == nil {
            for x in joinedNames.allMatches(in: text) where free(x.range) {
                let list = text.substring(x.range(at: 1))
                // Commas alone don't make a set ("mon, wed"); "/", "&" or "and" does.
                guard list.range(of: #"(?i)/|&|\band\b"#, options: .regularExpression) != nil, let days = names(list) else { continue }
                m.weekdays = days
                take(x.range)
                break
            }
        }
        if m.weekdays == nil {
            for x in joinedLetters.allMatches(in: text) where free(x.range) {
                let parts = text.substring(x.range(at: 1)).split(separator: "/").map { String($0) }
                let days = parts.compactMap(day)
                guard days.count == parts.count, days.count >= 2, Set(days).count == days.count else { continue }
                m.weekdays = days
                take(x.range)
                break
            }
        }
        if m.weekdays == nil {
            for x in letterRun.allMatches(in: text) where free(x.range) {
                guard let days = DateFinder.classDays(text.substring(x.range(at: 1)).lowercased()) else { continue }
                m.weekdays = days
                take(x.range)
                break
            }
        }
        if let x = weekly.firstMatch(in: text), free(x.range) { take(x.range) }
        guard found || !requireDays else { return nil }
        let hasDays = found

        // The end and the start, only once something repeats.
        let days = DateFinder.findDays(in: text)
        func dateRight(after r: NSRange) -> NSRange? {
            days.first { $0.range.location == NSMaxRange(r) && free($0.range) }?.range
        }
        // "(from) jan 2 to march 25": a first and a last day.
        for (a, b) in zip(days, days.dropFirst()) where typed && free(a.range) && free(b.range) {
            let between = NSRange(location: NSMaxRange(a.range), length: b.range.location - NSMaxRange(a.range))
            guard between.length >= 0, dateSpan.matches(in: text.substring(between)) else { continue }
            m.startRange = a.range
            m.untilRange = b.range
            take(NSUnionRange(a.range, b.range))
            // A "from" / "starting" right before it goes too.
            if let x = start.allMatches(in: text).first(where: { NSMaxRange($0.range) == a.range.location }) { take(x.range) }
            break
        }
        for x in (typed ? until : untilOnPages).allMatches(in: text) where free(x.range) && m.untilRange == nil {
            guard let d = dateRight(after: x.range) else { continue }
            m.untilRange = d
            take(NSUnionRange(x.range, d))
            break
        }
        if m.untilRange == nil, let x = forWeeks.firstMatch(in: text), free(x.range) {
            let raw = text.substring(x.range(at: 1)).lowercased()
            let words = ["a": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                         "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]
            if let n = Int(raw) ?? words[raw], n > 0 {
                m.forWeeks = n
                take(x.range)
            }
        }
        for x in start.allMatches(in: text) where free(x.range) {
            guard let d = dateRight(after: x.range) else { continue }
            m.startRange = d
            take(NSUnionRange(x.range, d))
            break
        }
        if !hasDays, m.untilRange == nil, m.forWeeks == nil, m.startRange == nil { return nil }
        return m
    }

    /// A day name or a schedule letter ("th", "f").
    private static func day(_ word: String) -> Int? {
        let w = word.lowercased()
        let letters: [String: Int] = ["m": 2, "tu": 3, "t": 3, "w": 4, "th": 5, "r": 5, "f": 6, "sa": 7, "su": 1]
        return letters[w] ?? (w.count >= 3 ? Patterns.weekdayNumber(w) : nil)
    }

    /// "tue and thu", "mon, wed & fri" → weekday numbers; nil if a part isn't a day or a day repeats.
    private static func names(_ list: String) -> [Int]? {
        let parts = list.components(separatedBy: CharacterSet(charactersIn: "/&,"))
            .flatMap { $0.components(separatedBy: " and ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.lowercased() != "and" }
        let days = parts.compactMap { Patterns.weekdayNumber($0) }
        guard days.count == parts.count, !days.isEmpty, Set(days).count == days.count else { return nil }
        return days
    }

    // MARK: Class-like titles

    /// Titles that are classes end after 10 weeks unless the text says otherwise (owner, 2026-12-03).
    private static let classWords = Patterns.regex(#"\b(?:lecture|lectures|lec|discussion|discussions|disc|dis|lab|labs|section|sections|sec|class|classes)\b"#)
    /// A course code: a subject and a number ("math 47", "cs 35l", "MATH 27B", "CS101").
    private static let subjects = "math|cs|com\\s?sci|physics|phys|chem|chemistry|bio|biology|econ|economics|stats?|psych|psychology|hist|history|english|engl|philosophy|phil|ling|linguistics|soc|sociology|pol\\s?sci|polisci|anthro|astro|ee|ece|cse|mae|cee|ls|life\\s?sci|ochem|comm|spanish|french|music|art"
    private static let courseCode = Patterns.regex(#"\b(?:\#(subjects))\s?\d{1,3}[a-z]{0,2}\b"#)
    private static let capsCode = Patterns.regex(#"\b(?!(?:PS|HW|CH|PG|RM|APT|WK|NO)\b)[A-Z]{2,6}\s?\d{1,3}[A-Z]{0,2}\b"#, caseInsensitive: false)

    static func isClassLike(_ title: String) -> Bool {
        classWords.matches(in: title) || courseCode.matches(in: title) || capsCode.matches(in: title)
    }
}

extension QuickAddParser {
    /// Ties a repeat phrase to dates: the first one on or after now (or "starting …"), at the hit's time;
    /// the end from "until …" / "for N weeks", else 10 weeks (guess) for classes, else none.
    /// Captures (`captured: true`) also take the course's written first and last day ("Classes begin Jan 5 ·
    /// Last day of instruction Mar 13"), end every schedule after 10 weeks as a guess when nothing gives an end,
    /// and mark the first day as a guess when nothing on screen gave it.
    func repeating(_ m: RepeatMatch, in input: String, hit: DateHit?, title: String,
                   now: Date, calendar: Calendar, captured: Bool = false,
                   termStart: Date? = nil, termEnd: Date? = nil) -> (hit: DateHit, repeats: Repeat) {
        func day(in r: NSRange) -> Date? {
            finder.find(in: input.substring(r), now: now, calendar: calendar).first.map { calendar.startOfDay(for: $0.start) }
        }
        let today = calendar.startOfDay(for: now)
        let startDay = m.startRange.flatMap(day) ?? termStart.map { calendar.startOfDay(for: $0) }
        // Days named by the phrase, else the event's own day ("weekly fri 3pm", "every other week tue").
        let ownDay = hit.map { calendar.component(.weekday, from: $0.start) } ?? calendar.component(.weekday, from: now)
        let weekdays = m.isDaily ? [] : (m.weekdays ?? [ownDay])
        var anchor = startDay ?? today
        // A capture of a term already under way starts from today (not its first week); a finished one stays as written.
        if captured, anchor < today, (termEnd ?? .distantFuture) >= today { anchor = today }
        if m.weekdays == nil, startDay == nil, let hit, hit.hasDay { anchor = calendar.startOfDay(for: hit.start) }

        let time = hit.flatMap { $0.hasTime ? calendar.dateComponents([.hour, .minute], from: $0.start) : nil }
        var probe = Repeat(weekdays: weekdays, interval: m.interval)
        var first = anchor
        for i in 0..<(7 * max(1, m.interval) + 7) {
            let d = calendar.date(byAdding: .day, value: i, to: anchor)!
            guard probe.isDaily || weekdays.contains(calendar.component(.weekday, from: d)) else { continue }
            if let time, calendar.isDate(d, inSameDayAs: now),
               let at = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: d), at <= now {
                continue  // today's has already started
            }
            first = d
            break
        }

        var out = hit ?? DateHit(ranges: [], start: first, duration: 0, hasTime: false, hasDay: true, confidence: .confident)
        if let time {
            out.start = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: first)!
        } else {
            out.start = first
        }
        out.hasDay = true

        if let r = m.untilRange, var until = day(in: r) {
            // An end before the first day ("from tomorrow to fri" on a Tuesday class) isn't taken: no end date.
            if until >= calendar.startOfDay(for: first) { probe.until = until }
        } else if m.forWeeks == nil, let termEnd {
            probe.until = probe.lastDay(onOrBefore: termEnd, first: first, calendar: calendar)
        } else if let n = m.forWeeks ?? (captured || RepeatFinder.isClassLike(title) ? Repeat.classWeeks : nil) {
            let limit = calendar.date(byAdding: .day, value: 7 * n - 1, to: first)!
            probe.until = probe.lastDay(onOrBefore: limit, first: first, calendar: calendar)
            probe.endConfidence = m.forWeeks == nil ? .guess : .confident
        }
        if captured { probe.startConfidence = m.startRange == nil && termStart == nil ? .guess : .confident }
        return (out, probe)
    }
}

extension RepeatFinder {
    /// Every repeat phrase in a text (a capture can hold several schedule lines), in reading order.
    static func findAll(in text: String) -> [RepeatMatch] {
        var out: [RepeatMatch] = []
        var taken: [NSRange] = []
        while out.count < 12, let m = find(in: text.blanking(taken), typed: false) {
            let used = m.ranges + [m.startRange, m.untilRange].compactMap { $0 }
            guard !used.isEmpty else { break }
            out.append(m)
            taken += used
        }
        return out.sorted { ($0.ranges.first?.location ?? 0) < ($1.ranges.first?.location ?? 0) }
    }
}
