import Foundation

/// One date found in text.
public struct DateHit: Equatable, Sendable {
    /// Where the date and time phrases sit in the text (removed from the title).
    public var ranges: [NSRange]
    public var start: Date
    /// Length of an explicit range like "3-4pm"; 0 when none was given.
    public var duration: TimeInterval
    public var hasTime: Bool
    /// A clock time in the text, rather than a meal-time default or a vague word like "tonight".
    var hasClockTime: Bool = false
    public var hasDay: Bool
    public var confidence: Confidence
    /// A clock hour with no explicit AM/PM, rather than a general date or duration guess.
    public var amPMGuessed: Bool = false
    /// Came from a word that depends on "now" (tomorrow, friday, next week, the 15th, or a time with no day),
    /// rather than a full date. Screenshots with no written-at time mark these as guesses.
    public var isRelative: Bool = false
    /// What the day rests on, so a capture can tell a written date from one it had to work out.
    public var basis: DayBasis = .written
    /// A time written in another US time zone ("11:59 PM ET"), as written; `start` is already in local time.
    public var writtenTime: String? = nil
    /// "due before class", "at the start of lecture": the day's class start (captures, when the schedule is on the
    /// page); otherwise the day, all day, as a guess.
    public var beforeClass: Bool = false
}

/// What a found day rests on. Captures decide from this whether the date is sure, a guess or unknown
/// (owner 2026-12-05: captures never guess the date itself on lists and syllabi).
public enum DayBasis: Equatable, Sendable {
    /// A full date with its year, or a count from now ("in 3 days").
    case written
    /// A month and day with the year written ("Mar 19 2027"): it also tells a page's yearless dates their year.
    case withYear(year: Int, month: Int)
    /// Month and day without a year. `weekdayFits`: the page also named the weekday and it matches, which fixes the year.
    case noYear(month: Int, day: Int, weekdayFits: Bool)
    /// A weekday, "today", "tomorrow", "next week", "the 15th": which one depends on when it was written.
    case relative
    /// "Friday of week 3", "Week 5 Wed": needs the day week 1 starts. The date found is only a placeholder.
    case weekNumber(Int, weekday: Int)
    /// A time with no day at all.
    case timeOnly
}

/// Finds dates and times with Speedate's own rules, resolved against a "now" that callers pass in.
///
/// Relative phrases ("tomorrow", "thurs", "in 2 days") are resolved here rather than by Apple's
/// date detector, because the detector always uses the real clock and can't be tested against a fixed
/// "now". The detector is kept only as a fallback for unusual absolute date formats, which don't depend on "now".
public final class DateFinder: @unchecked Sendable {  // only constants after init: safe to share between threads
    private let detector: NSDataDetector
    /// Text read from the screen (captures): a lone "a"/"p" ("1A", "9p") needs time context to be am/pm, since
    /// pages are full of codes. Typed text (quick-add, row edits) reads "dinner 7p" as 7 PM.
    public let screenText: Bool

    public init(screenText: Bool) {
        detector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        self.screenText = screenText
    }

    /// For typed text.
    public convenience init() { self.init(screenText: false) }

    // MARK: Pieces found in the text

    enum DayKind: Equatable {
        case absolute(year: Int?, month: Int, day: Int, namedWeekday: Int?)
        case relative(days: Int)
        /// A counted day ("in 3 days", "a week from now"), with no meal-time default.
        case offset(days: Int)
        /// "tomorrow"/"tmr": after midnight (before 4 AM) people usually mean later today.
        case tomorrow
        case weekday(Int, next: Bool)
        /// Class-schedule letters ("mwf", "tth"): the next of these days.
        case anyOf([Int])
        /// "due 1st", "on the 15th": the next time that day of the month comes around.
        case dayOfMonth(Int)
        case nextWeek
        /// "Friday of week 3", "Week 5 Wed" (weekday 1 = Sunday).
        case weekNumber(Int, weekday: Int)
    }

    struct DayMatch {
        var range: NSRange
        var kind: DayKind
        /// "tonight" is a day with a built-in (vague) time.
        var impliedTime: TimeMatch?
        /// Stays in the title so it's noticed ("Class mwf").
        var keepInTitle = false
    }

    struct TimeMatch {
        var range: NSRange
        var hour: Int
        var minute: Int
        var end: (hour: Int, minute: Int)?
        var confidence: Confidence
        var vague: Bool
        /// Vague words that are part of the title ("lunch") stay in it; "morning" etc. are removed.
        var removeFromTitle: Bool
    }

    // MARK: Patterns

    private static let wd = Patterns.weekdayNames
    private static let mon = Patterns.monthNames
    private static let numberWords = "a|an|one|two|three|four|five|six|seven|eight|nine|ten"
    /// am/pm in any case, with or without periods. A lone "a"/"p" counts only when attached to the number ("11p")
    /// or as the last word ("at 9 p"), so "at 1 a friend's place" isn't 1 AM.
    private static let meridiem = #"(\s*(?:a\.?\s?m\.?|p\.?\s?m\.?)(?![a-z])|[ap]\.?(?![a-z'’\d])|\s+[ap]\.?(?=\s*$))"#

    private static let dayAfterTomorrow = Patterns.regex(#"\b(?:the\s+)?day\s+after\s+tomorrow\b"#)
    private static let iso = Patterns.regex(#"\b(\d{4})-(\d{1,2})-(\d{1,2})\b"#)
    private static let numeric = Patterns.regex(#"(?:\b(\#(wd))\.?,?\s+)?(?<![\d/.:])\b(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?(?![\d/])"#)
    /// "Nov 12", "Nov-12", "Thu, Nov 12, 2026".
    private static let monthFirst = Patterns.regex(#"(?:\b(\#(wd))\.?,?\s+)?\b(\#(mon))\.?(?:\s+|-)(\d{1,2})(?:st|nd|rd|th)?\b(?:(?:,?\s+|-)((?:19|20)\d{2})\b)?"#)
    /// "12 Nov", "29-Oct", "29-Oct-2026", "Thu 29-Oct" (class schedules).
    private static let dayFirst = Patterns.regex(#"(?:\b(\#(wd))\.?,?\s+)?(?<![\d/:.-])\b(\d{1,2})(?:st|nd|rd|th)?(?:\s+(?:of\s+)?|-)(\#(mon))\b\.?(?:(?:,?\s+|-)((?:19|20)\d{2})\b)?"#)
    private static let nextWeek = Patterns.regex(#"\bnext\s+week\b"#)
    private static let inN = Patterns.regex(#"\bin\s+(\d{1,2}|\#(numberWords))\s+(days?|weeks?)\b"#)
    private static let fromNow = Patterns.regex(#"\b(\d{1,2}|\#(numberWords))\s+(days?|weeks?)\s+from\s+now\b"#)
    private static let relativeWord = Patterns.regex(#"\b(today|tonight|tomorrow|tmrw|tmrow|tmr|tmw|yesterday)\b"#)
    private static let weekday = Patterns.regex(#"\b(?:(this|next|coming)\s+)?(\#(wd))\b\.?"#)
    /// "Friday of week 3", "Wed in week 5", "Friday, week 3".
    private static let weekOfWeekday = Patterns.regex(#"\b(\#(wd))\b\.?(?:\s+(?:of|in)|,)\s+(?:week|wk)\.?\s*(\d{1,2})\b"#)
    /// "Week 5 Wed", "Week 5, Wednesday", "Wk 5 on Fri".
    private static let weekThenWeekday = Patterns.regex(#"\b(?:week|wk)\.?\s*(\d{1,2})\s*[,:\-–]?\s+(?:on\s+)?(\#(wd))\b\.?"#)

    /// Ordinals that are never dates ("2nd floor", "1st draft"). Extend here.
    static let ordinalNouns = ["floor", "draft", "place", "year", "period", "round", "try", "half", "quarter", "time", "edition"]
    /// "due 1st", "by the 3rd", "on the 15th": an ordinal is a day of the month only right after these words.
    private static let ordinalDay = Patterns.regex(
        #"(?:\b(?:due|on|by|before|until)\s+(?:the\s+)?|\bthe\s+)(\d{1,2})(?:st|nd|rd|th)\b(?!\s+(?:\#(ordinalNouns.joined(separator: "|")))s?\b)"#
    )

    /// Words before a section number ("DIS 3A", "LEC 1"): what follows is a code, never a time.
    static let sectionWords: Set<String> = ["dis", "lec", "sem", "lab", "sec"]

    /// "mwf", "tth", "tr", "mw": two or more class-schedule day letters.
    private static let dayLetters = Patterns.regex(#"\b((?:m|tu|th|t|w|r|f){2,5})\b"#)
    /// What may follow a bare hour or range after a day: the end, punctuation, or a place/companion.
    private static let bareEnd = #"(?=\s*$|\s*[,;.!?)]|\s+(?:at|in|@|with|w/|for|and)\b)"#
    /// A bare number right after a day ("tmr 7").
    private static let bareNumberAfterDay = Patterns.regex(#"^\s+(\d{1,2})\b\#(bareEnd)"#)
    /// A bare range right after a day ("wed 10-11").
    private static let bareRangeAfterDay = Patterns.regex(#"^\s+(\d{1,2})\s*(?:-|–|—|to)\s*(\d{1,2})\b\#(bareEnd)"#)
    /// A bare number or range right before a day ("standup 7 tmr", "dinner 7-9 sat"). Only used with a context word.
    private static let bareBeforeDay = Patterns.regex(#"(?<![\w/:.-])(?<!\b(?:of|with|for)\s)(\d{1,2})(?:\s*(?:-|–|—|to)\s*(\d{1,2}))?\s+$"#)

    private static let timeRange = Patterns.regex(
        #"(?<![\d/:.-])\b(\d{1,2})(?::(\d{2}))?\#(meridiem)?\s*(?:-|–|—|\bto\b|\buntil\b|\btill\b)\s*(\d{1,2})(?::(\d{2}))?\#(meridiem)?(?![a-z\d])"#
    )
    private static let timeWithMeridiem = Patterns.regex(#"(?<![\d/:.])\b(\d{1,2})(?::(\d{2}))?\#(meridiem)"#)
    private static let timeWithColon = Patterns.regex(#"(?<![\d/:.])\b(\d{1,2}):(\d{2})\b"#)
    private static let noonMidnight = Patterns.regex(#"\b(?:at\s+)?(noon|midnight)\b"#)
    private static let atBareHour = Patterns.regex(#"\bat\s+(\d{1,2})\b(?![:/\d]|\s*(?:a\.?m|p\.?m|st\b|nd\b|rd\b|th\b|%))"#)
    private static let vagueWords: [(String, Int, Bool)] = [
        ("morning", 9, true), ("afternoon", 14, true), ("evening", 18, true),
        ("breakfast", 9, false), ("brunch", 11, false), ("lunch", 12, false), ("dinner", 19, false), ("supper", 19, false),
    ]
    /// "good morning", "the evening" (not "in the morning"): the part-of-day word belongs to the title.
    static let goodOrThe = #"(?i)(?:\bgood|(?<!in\s)\bthe)\s+(?:morning|afternoon|evening)\s+$"#
    static let vague = Patterns.regex(#"\b(morning|afternoon|evening|breakfast|brunch|lunch|dinner|supper)\b"#)
    /// A part of the day with an hour: "morning 9", "afternoon 3-5", "wed night 10" (word first), or "9 in the morning",
    /// "10 at night" (hour first). The word decides am/pm (owner, 2026-12-02).
    private static let partOfDayFirst = Patterns.regex(
        #"\b(?:in\s+the\s+|this\s+)?(morning|afternoon|evening|night)\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?(?:\s*(?:-|–|—|to)\s*(\d{1,2})(?::(\d{2}))?)?\b(?![:/%]|\s*(?:a\.?m|p\.?m|[ap]\b|st\b|nd\b|rd\b|th\b|mins?\b|minutes?\b|hours?\b|hrs?\b|people\b|guests\b|of\b)|\s*(?:-|–|—|to\b)\s*\d)"#)
    private static let partOfDayAfter = Patterns.regex(
        #"(?<![\d/:.])\b(\d{1,2})(?::(\d{2}))?(?:\s*(?:-|–|—|to)\s*(\d{1,2})(?::(\d{2}))?)?\s+(?:in\s+the\s+(morning|afternoon|evening)|at\s+(night))\b"#)
    /// An hour 1–12 (or a 24-hour one) in that part of the day; 24 = midnight at the end of the day. nil when it doesn't
    /// fit the word ("night 2", "evening 2 of 3", "morning 12"), so it's left alone: morning 5–11 AM, afternoon noon–6 PM,
    /// evening 5–11 PM, night 6 PM–midnight.
    static func hour(_ h: Int, partOfDay word: String) -> Int? {
        guard h <= 23 else { return nil }
        let h24: Int
        switch word {
        case "morning": h24 = h
        case "afternoon": h24 = h == 12 || h > 12 ? h : h + 12
        default: h24 = h == 12 ? 24 : (h > 12 ? h : h + 12)  // evening, night
        }
        let fits: ClosedRange<Int>
        switch word {
        case "morning": fits = 5...11
        case "afternoon": fits = 12...18
        case "evening": fits = 17...23
        default: fits = 18...24  // night
        }
        return fits.contains(h24) ? h24 : nil
    }

    // MARK: Finding

    public func find(in text: String, now: Date = Date(), calendar: Calendar = .current) -> [DateHit] {
        let days = Self.findDays(in: text, weekNumbers: screenText)
        let (times, vagueTimes) = Self.findTimes(in: text, days: days, screenText: screenText)

        var hits = pair(days: days, times: times, vague: vagueTimes, now: now, calendar: calendar)
        if hits.isEmpty {
            hits = detectorFallback(in: text, calendar: calendar, now: now)
        }
        return hits.map { Self.dueWords(in: text, hit: Self.timeZone(in: text, hit: $0, now: now, calendar: calendar)) }
    }

    /// Accuracy step 2 (owner's plan 2026-12-05): "11:59 PM ET" (also CT, MT, PT, EST, EDT…) is converted to local time,
    /// and the original kept in `writtenTime`. Capitals only, unless right after am/pm ("11:59pm et").
    static func timeZone(in text: String, hit: DateHit, now: Date, calendar: Calendar) -> DateHit {
        guard hit.hasTime else { return hit }
        let ns = text as NSString
        for r in hit.ranges {
            let tail = ns.substring(from: NSMaxRange(r))
            guard let m = zoneAfterTime.firstMatch(in: tail) else { continue }
            let code = tail.substring(m.range(at: 1))
            let timeText = ns.substring(with: r)
            // Lowercase ("11:59pm et") only right after am/pm and at the end of the phrase ("3pm et al", "3pm pt 2" aren't
            // zones); "MT" only at the end too ("4pm MT review" is a midterm). Review 2026-12-06.
            let rest = (tail as NSString).substring(from: NSMaxRange(m.range)).trimmingCharacters(in: .whitespaces)
            let atEnd = rest.isEmpty || rest.first.map { ".,;)!?·|".contains($0) } == true
            let isUpper = code == code.uppercased()
            guard isUpper ? (code != "MT" || atEnd) : (timeText.lowercased().hasSuffix("m") && atEnd),
                  let zone = usZones[code.uppercased()] else { continue }
            var hit = hit
            var there = calendar
            there.timeZone = zone
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: hit.start)
            if !hit.hasDay {
                // No day written: the next time it's that time there (review 2026-12-06).
                if let next = there.nextDate(after: now.addingTimeInterval(-60), matching: DateComponents(hour: c.hour, minute: c.minute), matchingPolicy: .nextTime) {
                    hit.start = next
                }
            } else if let moved = there.date(from: c) {
                hit.start = moved
            }
            let time = timeOnly.firstMatch(in: timeText).map { timeText.substring($0.range) } ?? timeText
            let tidy = time.uppercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: "")
                .replacingOccurrences(of: "-", with: "–").replacingOccurrences(of: "—", with: "–")
                .replacingOccurrences(of: "AM", with: " AM").replacingOccurrences(of: "PM", with: " PM")
            hit.writtenTime = "\(tidy) \(code.uppercased())"
            hit.ranges.append(NSRange(location: NSMaxRange(r) + m.range.location, length: m.range.length))
            return hit
        }
        return hit
    }
    private static let zoneAfterTime = Patterns.regex(#"^\s*\(?\s*(et|est|edt|ct|cst|cdt|mt|mst|mdt|pt|pst|pdt)\s*\)?(?![A-Za-z])"#)
    private static let timeOnly = Patterns.regex(#"\d{1,2}(?::\d{2})?\s*(?:[ap]\.?m\.?)?(?:\s*[-–—]\s*\d{1,2}(?::\d{2})?\s*(?:[ap]\.?m\.?)?)?\s*$"#)
    /// ET/CT/MT/PT follow daylight saving; EST/EDT and the like are what they say.
    private static let usZones: [String: TimeZone] = [
        "ET": TimeZone(identifier: "America/New_York")!, "CT": TimeZone(identifier: "America/Chicago")!,
        "MT": TimeZone(identifier: "America/Denver")!, "PT": TimeZone(identifier: "America/Los_Angeles")!,
        "EST": TimeZone(secondsFromGMT: -5 * 3600)!, "EDT": TimeZone(secondsFromGMT: -4 * 3600)!,
        "CST": TimeZone(secondsFromGMT: -6 * 3600)!, "CDT": TimeZone(secondsFromGMT: -5 * 3600)!,
        "MST": TimeZone(secondsFromGMT: -7 * 3600)!, "MDT": TimeZone(secondsFromGMT: -6 * 3600)!,
        "PST": TimeZone(secondsFromGMT: -8 * 3600)!, "PDT": TimeZone(secondsFromGMT: -7 * 3600)!,
    ]

    /// A waiting relative row keeps its written wall clock in the named region when the owner supplies another day.
    /// For these answers, "EST" in a winter capture becomes Eastern daylight time when the supplied day is in summer.
    static func resolveWrittenTime(_ written: String, on day: Date, calendar: Calendar) -> Date? {
        guard let time = findTimes(in: written, days: [], screenText: true).explicit.first else { return nil }
        let tail = (written as NSString).substring(from: NSMaxRange(time.range))
        guard let match = zoneAfterTime.firstMatch(in: tail) else { return nil }
        let code = tail.substring(match.range(at: 1)).uppercased()
        guard let zone = usZones[String(code.prefix(1)) + "T"] else { return nil }
        var there = calendar
        there.timeZone = zone
        var components = calendar.dateComponents([.year, .month, .day], from: day)
        components.hour = time.hour
        components.minute = time.minute
        components.second = 0
        return there.date(from: components)
    }

    /// "end of day" / "EOD" next to a day: all day (it was already, now it leaves the title). "before class",
    /// "at the start of lecture": marks the hit `beforeClass` (a guess until a capture finds the class start).
    static func dueWords(in text: String, hit: DateHit) -> DateHit {
        var hit = hit
        let ns = text as NSString
        for (pattern, isClass) in [(endOfDay, false), (beforeClassWords, true)] {
            for m in pattern.allMatches(in: text) {
                // Right next to the date (only spaces, a comma or "on" between).
                let near = hit.ranges.contains { r in
                    let gap = m.range.location >= NSMaxRange(r)
                        ? NSRange(location: NSMaxRange(r), length: m.range.location - NSMaxRange(r))
                        : NSMaxRange(m.range) <= r.location ? NSRange(location: NSMaxRange(m.range), length: r.location - NSMaxRange(m.range)) : nil
                    return gap.map { ns.substring(with: $0).trimmingCharacters(in: CharacterSet(charactersIn: " ,")).lowercased() }.map { $0.isEmpty || $0 == "on" } ?? false
                }
                guard near else { continue }
                if isClass {
                    guard !hit.hasTime else { continue }
                    hit.beforeClass = true
                    hit.confidence = .guess
                } else if hit.hasTime { continue }
                hit.ranges.append(m.range)
            }
        }
        return hit
    }
    private static let endOfDay = Patterns.regex(#"\b(?:(?:at|by|before)\s+)?(?:the\s+)?(?:end\s+of\s+(?:the\s+)?day|eod)\b"#)
    private static let beforeClassWords = Patterns.regex(
        #"\b(?:(?:before|by)\s+(?:the\s+)?(?:start\s+of\s+)?(?:class|lecture|section|discussion|lab)|(?:at\s+|by\s+)?(?:the\s+)?(?:start|beginning)\s+of\s+(?:class|lecture|section|discussion))\b"#)

    /// `weekNumbers`: read "Friday of week 3" / "Week 5 Wed" (captures only; quick-add keeps its old guessing).
    static func findDays(in text: String, weekNumbers: Bool = false) -> [DayMatch] {
        var found: [DayMatch] = []
        func free(_ r: NSRange) -> Bool { !found.contains { NSIntersectionRange($0.range, r).length > 0 } }
        func int(_ m: NSTextCheckingResult, _ i: Int) -> Int? {
            m.range(at: i).location == NSNotFound ? nil : Int(text.substring(m.range(at: i)))
        }
        func weekdayGroup(_ m: NSTextCheckingResult, _ i: Int) -> Int? {
            m.range(at: i).location == NSNotFound ? nil : Patterns.weekdayNumber(text.substring(m.range(at: i)))
        }

        for m in dayAfterTomorrow.allMatches(in: text) where free(m.range) {
            found.append(DayMatch(range: m.range, kind: .relative(days: 2)))
        }
        for m in iso.allMatches(in: text) where free(m.range) {
            if let y = int(m, 1), let mo = int(m, 2), let d = int(m, 3) {
                found.append(DayMatch(range: m.range, kind: .absolute(year: y, month: mo, day: d, namedWeekday: nil)))
            }
        }
        for m in numeric.allMatches(in: text) where free(m.range) {
            guard let mo = int(m, 2), let d = int(m, 3), (1...12).contains(mo), (1...31).contains(d) else { continue }
            var y = int(m, 4)
            if let yy = y, yy < 100 { y = 2000 + yy }
            found.append(DayMatch(range: m.range, kind: .absolute(year: y, month: mo, day: d, namedWeekday: weekdayGroup(m, 1))))
        }
        // Month-first before day-first, so "midterm 2 dec 8" reads as Dec 8 (the "2" stays in the title).
        for m in monthFirst.allMatches(in: text) where free(m.range) {
            guard let mo = Patterns.monthNumber(text.substring(m.range(at: 2))), let d = int(m, 3), (1...31).contains(d) else { continue }
            found.append(DayMatch(range: m.range, kind: .absolute(year: int(m, 4), month: mo, day: d, namedWeekday: weekdayGroup(m, 1))))
        }
        for m in dayFirst.allMatches(in: text) where free(m.range) {
            guard let mo = Patterns.monthNumber(text.substring(m.range(at: 3))), let d = int(m, 2), (1...31).contains(d) else { continue }
            found.append(DayMatch(range: m.range, kind: .absolute(year: int(m, 4), month: mo, day: d, namedWeekday: weekdayGroup(m, 1))))
        }
        for m in ordinalDay.allMatches(in: text) where free(m.range) {
            guard let d = int(m, 1), (1...31).contains(d) else { continue }
            found.append(DayMatch(range: m.range, kind: .dayOfMonth(d)))
        }
        for m in nextWeek.allMatches(in: text) where free(m.range) {
            found.append(DayMatch(range: m.range, kind: .nextWeek))
        }
        for m in (inN.allMatches(in: text) + fromNow.allMatches(in: text)) where free(m.range) {
            let raw = text.substring(m.range(at: 1)).lowercased()
            let n = Int(raw) ?? ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
                                 "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10][raw] ?? 1
            let unit = text.substring(m.range(at: 2)).lowercased()
            found.append(DayMatch(range: m.range, kind: .offset(days: unit.hasPrefix("week") ? n * 7 : n)))
        }
        for m in relativeWord.allMatches(in: text) where free(m.range) {
            // "Cities of Tomorrow", "Leaders of Today": a name, not a day ("Agenda for Today" still is one).
            let word = text.substring(m.range(at: 1))
            if word.first?.isUppercase == true, m.range.location >= 3,
               (text as NSString).substring(to: m.range.location).range(of: #"\bof\s+(?:the\s+)?$"#, options: [.regularExpression, .caseInsensitive]) != nil { continue }
            switch text.substring(m.range(at: 1)).lowercased() {
            case "today": found.append(DayMatch(range: m.range, kind: .relative(days: 0)))
            case "tomorrow", "tmrw", "tmrow", "tmr", "tmw": found.append(DayMatch(range: m.range, kind: .tomorrow))
            case "yesterday": found.append(DayMatch(range: m.range, kind: .relative(days: -1)))
            default:  // tonight
                let t = TimeMatch(range: m.range, hour: 19, minute: 0, end: nil, confidence: .guess, vague: true, removeFromTitle: true)
                found.append(DayMatch(range: m.range, kind: .relative(days: 0), impliedTime: t))
            }
        }
        for m in dayLetters.allMatches(in: text) where free(m.range) {
            let code = text.substring(m.range(at: 1)).lowercased()
            // "MTH 47 •": a course code made of day letters, not days.
            let after = (text as NSString).substring(from: NSMaxRange(m.range))
            if Self.courseNumberAfter.firstMatch(in: after) != nil { continue }
            if let days = Self.classDays(code) {
                found.append(DayMatch(range: m.range, kind: .anyOf(days), keepInTitle: true))
            }
        }
        for m in weekOfWeekday.allMatches(in: text) where weekNumbers && free(m.range) {
            guard let w = weekdayGroup(m, 1), let n = int(m, 2), (1...20).contains(n) else { continue }
            found.append(DayMatch(range: m.range, kind: .weekNumber(n, weekday: w)))
        }
        for m in weekThenWeekday.allMatches(in: text) where weekNumbers && free(m.range) {
            guard let n = int(m, 1), (1...20).contains(n), let w = weekdayGroup(m, 2) else { continue }
            found.append(DayMatch(range: m.range, kind: .weekNumber(n, weekday: w)))
        }
        for m in weekday.allMatches(in: text) where free(m.range) {
            guard let n = weekdayGroup(m, 2) else { continue }
            let isNext = m.range(at: 1).location != NSNotFound && text.substring(m.range(at: 1)).lowercased() == "next"
            found.append(DayMatch(range: m.range, kind: .weekday(n, next: isNext)))
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    private static let courseNumberAfter = Patterns.regex(#"^\s+(?:[a-z]\d{1,3}[a-z]{0,2}|\d{1,3}(?![ap]\.?m\b)[a-z]{1,2}|1[3-9]|[2-9]\d|\d{3})\s*(?:[•·|,;]|$)"#)

    /// Class-schedule codes people write. Other words made of day letters ("mr", "ft", "tw", "mt", "wtf") aren't days
    /// (review 2026-12-03).
    /// Also counted: 3+ letters with R, Tu or Th in them ("MWR", "TWR", "MTuWThF"), letters only schedules use.
    static let scheduleCodes: Set<String> = ["mw", "mf", "wf", "mwf", "tth", "tuth", "tr", "wr", "tf", "mtwr", "mtwrf", "mtwthf", "mtwth"]

    /// "mwf" → [Mon, Wed, Fri]; nil if the letters aren't a schedule code.
    static func classDays(_ code: String) -> [Int]? {
        let code = code.lowercased()
        guard scheduleCodes.contains(code)
            || (code.count >= 3 && (code.contains("r") || code.contains("tu") || code.contains("th"))) else { return nil }
        var rest = Substring(code)
        var days: [Int] = []
        let units: [(String, Int)] = [("th", 5), ("tu", 3), ("m", 2), ("t", 3), ("w", 4), ("r", 5), ("f", 6)]
        while !rest.isEmpty {
            guard let (u, d) = units.first(where: { rest.hasPrefix($0.0) }), !days.contains(d) else { return nil }
            days.append(d)
            rest = rest.dropFirst(u.count)
        }
        return days.count >= 2 ? days : nil
    }

    static func findTimes(in text: String, days: [DayMatch], screenText: Bool = false) -> (explicit: [TimeMatch], vague: [TimeMatch]) {
        let taken = days.map(\.range)
        var found: [TimeMatch] = []
        var used = taken
        func free(_ r: NSRange) -> Bool { !used.contains { NSIntersectionRange($0, r).length > 0 } }
        func int(_ m: NSTextCheckingResult, _ i: Int) -> Int? {
            m.range(at: i).location == NSNotFound ? nil : Int(text.substring(m.range(at: i)))
        }
        func mer(_ m: NSTextCheckingResult, _ i: Int) -> Bool? {  // true = pm
            m.range(at: i).location == NSNotFound ? nil : text.substring(m.range(at: i)).lowercased().contains("p")
        }
        func add(_ t: TimeMatch) { found.append(t); used.append(t.range) }
        let ns = text as NSString
        /// A lone "a"/"p" ("11p", "9a") is am/pm only with time context; "DIS 3A", "LEC 1A", "MATH 27B" are codes.
        func isLetterMeridiem(_ m: NSTextCheckingResult, _ i: Int) -> Bool {
            m.range(at: i).location != NSNotFound && !text.substring(m.range(at: i)).lowercased().contains("m")
        }
        /// "DIS 3A", "LEC 1A": a section word in capitals right before the number makes it a code ("lab 2p" is a time).
        /// ("M73A" is never read: the number is glued to a letter.)
        func sectionCode(before location: Int) -> Bool {
            let before = ns.substring(to: location)
            guard let m = before.range(of: #"([A-Z]+)\s+$"#, options: .regularExpression),
                  before.range(of: #"[a-z][A-Z]+\s+$"#, options: .regularExpression) == nil else { return false }
            return Self.sectionWords.contains(before[m].trimmingCharacters(in: .whitespaces).lowercased())
        }
        func hasTimeContext(_ r: NSRange) -> Bool {
            let before = ns.substring(to: r.location)
            if before.range(of: #"(?i)(?:\b(?:at|by|from)|@)\s*$"#, options: .regularExpression) != nil { return true }
            // Right next to a date or day word: "gym 9a tmr", "fri 7p".
            return days.contains { day in
                let gap = NSMaxRange(day.range) <= r.location
                    ? NSRange(location: NSMaxRange(day.range), length: r.location - NSMaxRange(day.range))
                    : day.range.location >= NSMaxRange(r) ? NSRange(location: NSMaxRange(r), length: day.range.location - NSMaxRange(r)) : nil
                guard let gap else { return false }
                return ns.substring(with: gap).range(of: #"(?i)^(?:[\s,]|\bon\b)*$"#, options: .regularExpression) != nil
            }
        }

        // A part of the day with an hour ("morning 9", "9 in the morning"): the word says am or pm.
        func partOfDay(_ word: String, _ h1: Int?, _ mi1: Int?, _ h2: Int?, _ mi2: Int?, _ r: NSRange) {
            guard let h1, let start = hour(h1, partOfDay: word), (mi1 ?? 0) < 60, (mi2 ?? 0) < 60 else { return }
            var end: (Int, Int)?
            if let h2 {
                guard let e = hour(h2, partOfDay: word) else { return }
                end = (e % 24, mi2 ?? 0)
            }
            add(TimeMatch(range: r, hour: start, minute: mi1 ?? 0, end: end, confidence: .confident, vague: false, removeFromTitle: true))
        }
        for m in partOfDayFirst.allMatches(in: text) where free(m.range) {
            let word = text.substring(m.range(at: 1)).lowercased()
            var r = m.range
            let before = ns.substring(to: m.range.location)
            if before.range(of: #"(?i)(?:\bgood|(?<!in\s)\bthe)\s+$"#, options: .regularExpression) != nil {
                // "good morning 9 call", "the evening 7:30 show": the word stays in the title (owner, 2026-12-02).
                r = NSRange(location: m.range(at: 2).location, length: NSMaxRange(m.range) - m.range(at: 2).location)
            } else if word == "night" {
                // "game night 8": the title keeps "night"; "wed night 10": it goes, as part of the day.
                let afterDay = days.contains { day in
                    NSMaxRange(day.range) <= m.range.location
                        && ns.substring(with: NSRange(location: NSMaxRange(day.range), length: m.range.location - NSMaxRange(day.range)))
                            .range(of: #"^[\s,]*$"#, options: .regularExpression) != nil
                }
                if !afterDay && !before.isEmpty {
                    r = NSRange(location: m.range(at: 2).location, length: NSMaxRange(m.range) - m.range(at: 2).location)
                }
            }
            partOfDay(word, int(m, 2), int(m, 3), int(m, 4), int(m, 5), r)
        }
        for m in partOfDayAfter.allMatches(in: text) where free(m.range) {
            let wordRange = m.range(at: 5).location != NSNotFound ? m.range(at: 5) : m.range(at: 6)
            partOfDay(text.substring(wordRange).lowercased(), int(m, 1), int(m, 2), int(m, 3), int(m, 4), m.range)
        }

        for m in timeRange.allMatches(in: text) where free(m.range) {
            guard let h1 = int(m, 1), let h2 = int(m, 4) else { continue }
            let m1 = int(m, 2) ?? 0, m2 = int(m, 5) ?? 0
            let p1 = mer(m, 3), p2 = mer(m, 6)
            if isLetterMeridiem(m, 3) || isLetterMeridiem(m, 6), sectionCode(before: m.range.location) { continue }
            // "9–18" keeps its written hours, but mixing 12-hour-looking and 24-hour hours needs review.
            let mixedBare = p1 == nil && p2 == nil && (1...12).contains(h1) && (13...23).contains(h2)
                && m.range(at: 2).location == NSNotFound && m.range(at: 5).location == NSNotFound
            if mixedBare {
                add(TimeMatch(range: m.range, hour: h1, minute: 0, end: (h2, 0), confidence: .guess, vague: false, removeFromTitle: true))
                continue
            }
            // Needs am/pm or a colon somewhere, so "pages 40-50" or "3-2" aren't read as times.
            guard p1 != nil || p2 != nil || m.range(at: 2).location != NSNotFound || m.range(at: 5).location != NSNotFound,
                  h1 <= 23, h2 <= 23, m1 < 60, m2 < 60 else { continue }
            let (end, endSure) = p2.map { (to24(h2, pm: $0), true) } ?? ambiguous(h2)
            let start: Int
            var sure = endSure
            if let p1 {
                start = to24(h1, pm: p1)
            } else if let p2 {
                // "3-4pm" → both pm; "11-1pm" → 11am, since 11pm would be after the end.
                let same = to24(h1, pm: p2)
                start = (same * 60 + m1 <= end * 60 + m2) ? same : to24(h1, pm: !p2)
            } else {
                let (h, s) = ambiguous(h1)
                start = h
                sure = sure && s
            }
            add(TimeMatch(range: m.range, hour: start, minute: m1, end: (end, m2), confidence: sure ? .confident : .guess, vague: false, removeFromTitle: true))
        }
        for m in timeWithMeridiem.allMatches(in: text) where free(m.range) {
            guard let h = int(m, 1), (1...12).contains(h), let pm = mer(m, 3) else { continue }
            if isLetterMeridiem(m, 3) {
                if sectionCode(before: m.range.location) { continue }
                // On screen, "1A" needs context ("11:30p" is clearly a time); typed, "dinner 7p" is 7 PM.
                if screenText && m.range(at: 2).location == NSNotFound && !hasTimeContext(m.range) { continue }
            }
            add(TimeMatch(range: m.range, hour: to24(h, pm: pm), minute: int(m, 2) ?? 0, end: nil, confidence: .confident, vague: false, removeFromTitle: true))
        }
        for m in timeWithColon.allMatches(in: text) where free(m.range) {
            guard let h = int(m, 1), let mi = int(m, 2), h <= 23, mi < 60 else { continue }
            var (hour, sure) = ambiguous(h)
            // "dinner fri 8:30" → 8:30 PM: a meal or context word decides with minutes too (owner, 2026-12-02).
            if !sure, (1...11).contains(h), TimeContext.kind(in: text) != nil { hour = TimeContext.hour(forBare: h, in: text) }  // 12:30 stays 12:30 PM
            add(TimeMatch(range: m.range, hour: hour, minute: mi, end: nil, confidence: sure ? .confident : .guess, vague: false, removeFromTitle: true))
        }
        for m in noonMidnight.allMatches(in: text) where free(m.range) {
            let noon = text.substring(m.range(at: 1)).lowercased() == "noon"
            add(TimeMatch(range: m.range, hour: noon ? 12 : 23, minute: noon ? 0 : 59, end: nil, confidence: .confident, vague: false, removeFromTitle: true))
        }
        for m in atBareHour.allMatches(in: text) where free(m.range) {
            guard let h = int(m, 1), (1...12).contains(h) else { continue }
            add(TimeMatch(range: m.range, hour: TimeContext.hour(forBare: h, in: text), minute: 0, end: nil, confidence: .guess, vague: false, removeFromTitle: true))
        }
        // Bare hours and ranges next to a day, read with the context words in TimeContext
        // (default 1–7 PM, 8–11 AM, 12 noon), always as a guess:
        //   right after a day:  "dinner tmr 7", "quiz tmr 2", "wed 10-11"
        //   right before a day: "standup 7 tmr", "dinner 7-9 sat", only with a context word, so "hw 3 tmr" stays a title.
        let hasContext = TimeContext.kind(in: text) != nil
        func bareRange(_ h1: Int, _ h2: Int, _ r: NSRange) -> TimeMatch? {
            guard (1...12).contains(h1), (1...12).contains(h2), h1 != h2 else { return nil }
            let start = TimeContext.hour(forBare: h1, in: text)
            var end = TimeContext.hour(forBare: h2, in: text)
            if end <= start && end + 12 <= 24 && start < 12 { end += 12 }  // "11-1" → 11 AM–1 PM
            return TimeMatch(range: r, hour: start, minute: 0, end: (end % 24, 0), confidence: .guess, vague: false, removeFromTitle: true)
        }
        for day in days {
            let after = NSMaxRange(day.range)
            if after < ns.length {
                let tail = ns.substring(from: after)
                if let m = bareRangeAfterDay.firstMatch(in: tail),
                   let h1 = Int(tail.substring(m.range(at: 1))), let h2 = Int(tail.substring(m.range(at: 2))) {
                    let r = NSRange(location: after + m.range(at: 1).location, length: NSMaxRange(m.range(at: 2)) - m.range(at: 1).location)
                    if free(r), let t = bareRange(h1, h2, r) { add(t); continue }
                }
                if let m = bareNumberAfterDay.firstMatch(in: tail) {
                    let r = NSRange(location: after + m.range(at: 1).location, length: m.range(at: 1).length)
                    if free(r), let h = Int(ns.substring(with: r)), (1...12).contains(h) {
                        add(TimeMatch(range: r, hour: TimeContext.hour(forBare: h, in: text), minute: 0, end: nil, confidence: .guess, vague: false, removeFromTitle: true))
                        continue
                    }
                }
            }
            // Before the day: needs a context word, and not before a calendar date ("midterm 2 dec 8").
            if case .absolute = day.kind { continue }
            // Not when a clear time was already typed ("movie 2 sat 7pm": 2 stays in the title).
            guard hasContext, day.range.location > 0, !found.contains(where: { $0.confidence == .confident }),
                  let m = bareBeforeDay.firstMatch(in: ns.substring(to: day.range.location)) else { continue }
            let r = m.range
            let numbers = NSRange(location: r.location, length: (m.range(at: 2).location == NSNotFound ? NSMaxRange(m.range(at: 1)) : NSMaxRange(m.range(at: 2))) - r.location)
            guard free(numbers), let h1 = Int(text.substring(m.range(at: 1))) else { continue }
            if m.range(at: 2).location != NSNotFound, let h2 = Int(text.substring(m.range(at: 2))) {
                if let t = bareRange(h1, h2, numbers) { add(t) }
            } else if (1...12).contains(h1) {
                add(TimeMatch(range: numbers, hour: TimeContext.hour(forBare: h1, in: text), minute: 0, end: nil, confidence: .guess, vague: false, removeFromTitle: true))
            }
        }

        // A bare hour next to a meal or context word, in any order, when the word's rule covers it: "fri dinner 8" →
        // 8 PM, "lunch 1" → 1 PM, "breakfast 8" → 8 AM (owner, 2026-12-02). The word stays in the title; a guess.
        for m in TimeContext.nextToWord.allMatches(in: text) {
            let first = m.range(at: 2).location != NSNotFound
            let num = first ? m.range(at: 2) : m.range(at: 3)
            let word = text.substring(first ? m.range(at: 1) : m.range(at: 4))
            // The word's rule if it covers the hour, else (word first) the normal default (1–7 PM, 8–11 AM, 12 noon).
            guard free(num), !found.contains(where: { $0.confidence == .confident }), let h = Int(text.substring(num)), (1...12).contains(h)
            else { continue }
            // The default only for "coffee 2" ending the phrase or before a day ("wed coffee 2"); "2 coffee", "movie 2 night"
            // keep their numbers unless the word's own rule covers it.
            var hour = TimeContext.clearHour(h, word: word)
            if hour == nil, first {
                let tail = ns.substring(from: NSMaxRange(num)).trimmingCharacters(in: .whitespaces)
                if tail.isEmpty || days.contains(where: { $0.range.location >= NSMaxRange(num)
                    && ns.substring(with: NSRange(location: NSMaxRange(num), length: $0.range.location - NSMaxRange(num))).trimmingCharacters(in: .whitespaces).isEmpty }) {
                    hour = TimeContext.hour(forBare: h, in: "")
                }
            }
            guard let hour else { continue }
            // "8 dinner" only at the start or right after a day ("fri 8 dinner"): in "room 7 dinner" or "top 5 movie
            // picks" the number belongs to the word before it.
            if !first {
                let gap = ns.substring(to: num.location)
                let afterDay = days.contains { NSMaxRange($0.range) <= num.location
                    && ns.substring(with: NSRange(location: NSMaxRange($0.range), length: num.location - NSMaxRange($0.range))).trimmingCharacters(in: .whitespaces).isEmpty }
                if !gap.trimmingCharacters(in: .whitespaces).isEmpty && !afterDay { continue }
                // At the start, only when the word ends the phrase or a day follows ("8 dinner fri", not "5 dinner ideas").
                let wordEnd = NSMaxRange(m.range)
                let tail = ns.substring(from: wordEnd).trimmingCharacters(in: .whitespaces)
                if gap.trimmingCharacters(in: .whitespaces).isEmpty && !afterDay && !tail.isEmpty
                    && !days.contains(where: { $0.range.location >= wordEnd
                        && ns.substring(with: NSRange(location: wordEnd, length: $0.range.location - wordEnd)).trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            }
            add(TimeMatch(range: num, hour: hour, minute: 0, end: nil, confidence: .guess, vague: false, removeFromTitle: true))
        }

        // "afternoon 3-5pm": a part-of-day word right before a time leaves the title with it (owner, 2026-12-02).
        for i in found.indices {
            let before = ns.substring(to: found[i].range.location)
            if let r = before.range(of: #"(?i)\b(?:in\s+the\s+|this\s+)?(?:morning|afternoon|evening)\s+$"#, options: .regularExpression),
               before.range(of: Self.goodOrThe, options: .regularExpression) == nil {
                let start = NSRange(r, in: before).location
                found[i].range = NSRange(location: start, length: NSMaxRange(found[i].range) - start)
                used.append(found[i].range)
            }
        }

        var vagueFound: [TimeMatch] = []
        for m in vague.allMatches(in: text) where free(m.range) {
            let word = text.substring(m.range(at: 1)).lowercased()
            guard let (_, hour, strip) = vagueWords.first(where: { $0.0 == word }) else { continue }
            // "good morning call", "the evening show": the word stays in the title (owner, 2026-12-02).
            let remove = strip && (ns.substring(to: NSMaxRange(m.range)) + " ").range(of: Self.goodOrThe, options: .regularExpression) == nil
            vagueFound.append(TimeMatch(range: m.range, hour: hour, minute: 0, end: nil, confidence: .guess, vague: true, removeFromTitle: remove))
        }
        return (found.sorted { $0.range.location < $1.range.location }, vagueFound)
    }

    private static func to24(_ h: Int, pm: Bool) -> Int {
        if h > 12 { return h }
        return pm ? (h == 12 ? 12 : h + 12) : (h == 12 ? 0 : h)
    }

    /// An hour with no am/pm: 13–23 and 0 are 24-hour times; 1–7 and 12 read as afternoon/evening, 8–11 as morning (a guess).
    private static func ambiguous(_ h: Int) -> (Int, Bool) {
        switch h {
        case 0, 13...23: return (h, true)
        case 12: return (12, false)
        case 1...7: return (h + 12, false)
        default: return (h, false)
        }
    }

    // MARK: Putting days and times together

    private func pair(days: [DayMatch], times: [TimeMatch], vague: [TimeMatch], now: Date, calendar: Calendar) -> [DateHit] {
        var unused = times
        var hits: [DateHit] = []

        for (i, day) in days.enumerated() {
            let nextDayStart = i + 1 < days.count ? days[i + 1].range.location : Int.max
            let prevDayEnd = i > 0 ? NSMaxRange(days[i - 1].range) : 0
            // The time that follows this day (before the next day), else one just before it.
            var time: TimeMatch?
            if let j = unused.firstIndex(where: { $0.range.location >= NSMaxRange(day.range) && $0.range.location < nextDayStart })
                ?? unused.lastIndex(where: { NSMaxRange($0.range) <= day.range.location && $0.range.location >= prevDayEnd }) {
                time = unused.remove(at: j)
            }
            if time == nil {
                switch day.kind {
                case .offset:
                    // A stated part of the day still counts ("in 3 days in the morning"); a meal is only the title.
                    time = i == 0 ? vague.first(where: \.removeFromTitle) : nil
                default:
                    time = day.impliedTime ?? (i == 0 ? vague.first : nil)
                }
            }

            guard let (date, dayConfidence) = resolve(day.kind, time: time, now: now, calendar: calendar) else { continue }
            var hit = makeHit(day: date, dayRange: day.keepInTitle ? nil : day.range, dayConfidence: dayConfidence, time: time, calendar: calendar)
            // Letters kept in the title: the hit sits at its time, or at the letters when there's no time (never empty:
            // every hit has a place in the text; an empty one crashed sorting, review 2026-12-03).
            if day.keepInTitle, hit.ranges.isEmpty || hit.ranges == [day.range] { hit.ranges = time.map { [$0.range] } ?? [day.range] }
            if case .absolute = day.kind {} else { hit.isRelative = true }
            hit.basis = Self.basis(of: day.kind, resolved: hit.start, calendar: calendar)
            if case .weekNumber = day.kind { hit.confidence = .unknown }

            // "tonight" said after 7 PM: the next full hour.
            if let implied = day.impliedTime, time?.range == implied.range, hit.start < now,
               let hourStart = calendar.dateInterval(of: .hour, for: now)?.start,
               let next = calendar.date(byAdding: .hour, value: 1, to: hourStart) {
                hit.start = next
            }
            // A day you named that has already passed ("tdy 10am" at 9 PM) is kept, but flagged.
            if hit.hasTime ? hit.start < now : hit.start < calendar.startOfDay(for: now) {
                hit.confidence = .guess
            }
            hits.append(hit)
        }

        // The same day named twice ("tuesday night trivia tues 9pm"): the mention with the time sets the date,
        // the other stays in the title.
        hits = hits.filter { h in
            h.hasTime || !hits.contains { $0.hasTime && calendar.isDate($0.start, inSameDayAs: h.start) }
        }

        // Times with no day: the next time that clock time comes around, as a guess.
        for t in unused {
            let today = calendar.startOfDay(for: now)
            // Sure when the time is ("11p"); a guess when the hour was ambiguous.
            var hit = makeHit(day: today, dayRange: nil, dayConfidence: .confident, time: t, calendar: calendar)
            if hit.start < now, let next = calendar.date(byAdding: .day, value: 1, to: hit.start) {
                hit.start = next
            }
            hit.hasDay = false
            hit.isRelative = true
            hit.basis = .timeOnly
            hits.append(hit)
        }
        return hits.sorted { ($0.ranges.first?.location ?? .max) < ($1.ranges.first?.location ?? .max) }
    }

    private func makeHit(day: Date, dayRange: NSRange?, dayConfidence: Confidence, time: TimeMatch?, calendar: Calendar) -> DateHit {
        var ranges = dayRange.map { [$0] } ?? []
        guard let time else {
            return DateHit(ranges: ranges, start: day, duration: 0, hasTime: false, hasDay: true, confidence: dayConfidence)
        }
        if time.removeFromTitle, time.range != dayRange { ranges.append(time.range) }
        // Hour 24 = midnight at the end of that day ("party sat 12").
        let base = time.hour >= 24 ? (calendar.date(byAdding: .day, value: 1, to: day) ?? day) : day
        let start = calendar.date(bySettingHour: time.hour % 24, minute: time.minute, second: 0, of: base) ?? base
        var duration: TimeInterval = 0
        var endIsTypo = false
        if let end = time.end, var endDate = calendar.date(bySettingHour: end.hour, minute: end.minute, second: 0, of: base) {
            if endDate <= start {
                if time.hour >= 12 && end.hour < 12 {
                    endDate = calendar.date(byAdding: .day, value: 1, to: endDate) ?? endDate  // overnight: "9pm-1am"
                } else {
                    // "3pm-2pm": the end can't be right; use the usual hour and flag it.
                    endDate = start.addingTimeInterval(3600)
                    endIsTypo = true
                }
            }
            duration = endDate.timeIntervalSince(start)
        }
        let confidence: Confidence = (dayConfidence == .guess || time.confidence == .guess || endIsTypo) ? .guess : .confident
        return DateHit(ranges: ranges.isEmpty ? [time.range] : ranges, start: start, duration: duration,
                       hasTime: true, hasClockTime: !time.vague, hasDay: true, confidence: confidence,
                       amPMGuessed: time.confidence == .guess && !time.vague)
    }

    static func basis(of kind: DayKind, resolved: Date, calendar: Calendar) -> DayBasis {
        switch kind {
        case .absolute(let year, let month, let day, let named):
            if let year { return .withYear(year: year, month: month) }
            return .noYear(month: month, day: day, weekdayFits: named.map { $0 == calendar.component(.weekday, from: resolved) } ?? false)
        case .weekNumber(let n, let w): return .weekNumber(n, weekday: w)
        default: return .relative
        }
    }

    /// Turns a day phrase into a calendar day relative to `now`.
    func resolve(_ kind: DayKind, time: TimeMatch?, now: Date, calendar: Calendar) -> (Date, Confidence)? {
        let today = calendar.startOfDay(for: now)
        let todayWeekday = calendar.component(.weekday, from: now)
        func add(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }
        // Weeks run Monday–Sunday: index 0 = Monday … 6 = Sunday.
        func mondayIndex(_ weekday: Int) -> Int { (weekday + 5) % 7 }

        switch kind {
        case .relative(let days):
            return (add(days), .confident)

        case .offset(let days):
            return (add(days), .guess)

        case .tomorrow:
            // Between 12:00 and 4:00 AM you haven't slept yet: "tomorrow" is later today, as a guess.
            if calendar.component(.hour, from: now) < 4 { return (add(0), .guess) }
            return (add(1), .confident)

        case .nextWeek:
            return (add(7 - mondayIndex(todayWeekday)), .guess)

        case .weekNumber(let n, let w):
            // A placeholder (week 1 = this week) so rows stay apart and in order: the capture asks when week 1 starts.
            return (add(-mondayIndex(todayWeekday) + (n - 1) * 7 + mondayIndex(w)), .unknown)

        case .weekday(let w, let isNext):
            if isNext {
                // "next friday" = the Friday of next week.
                return (add(7 - mondayIndex(todayWeekday) + mondayIndex(w)), .guess)
            }
            var delta = (w - todayWeekday + 7) % 7
            if delta == 0, let time, let at = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: today), at < now {
                delta = 7  // "mon 4pm" said on Monday evening → next Monday
            }
            return (add(delta), .confident)

        case .anyOf(let weekdays):
            // The next of these days (today counts if the time hasn't passed). One date for now; repeating is for later.
            let options = weekdays.map { w -> Int in
                var delta = (w - todayWeekday + 7) % 7
                if delta == 0, let time, let at = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: today), at < now {
                    delta = 7
                }
                return delta
            }
            return (add(options.min() ?? 0), .guess)

        case .dayOfMonth(let d):
            // The next time that day of the month comes around (today counts); skips months without it (31st).
            for offset in 0...12 {
                guard let month = calendar.date(byAdding: .month, value: offset, to: today) else { continue }
                var c = calendar.dateComponents([.year, .month], from: month)
                c.day = d
                if let date = calendar.date(from: c), calendar.component(.day, from: date) == d, date >= today {
                    return (date, .confident)
                }
            }
            return nil

        case .absolute(let year, let month, let day, let named):
            var c = DateComponents(year: year ?? calendar.component(.year, from: now), month: month, day: day)
            var movedAhead = false
            guard var date = calendar.date(from: c), calendar.component(.day, from: date) == day else { return nil }
            if year == nil, date < today,
               let window = calendar.date(byAdding: .month, value: -3, to: today), date < window {
                // No year given and long past: the next time that date comes around.
                // (Passed within the last 3 months: kept this year and flagged as past.)
                c.year! += 1
                date = calendar.date(from: c) ?? date
                movedAhead = true
            }
            // No year, and the weekday only fits an earlier year: a schedule that has already happened ("Wed 29-Oct"
            // on last year's syllabus → 2025; "Thu 12-Feb" → this past February, not next). An upcoming date is never
            // moved ("Saturday, Dec 6" stays Sun Dec 6, as a guess).
            if year == nil, let named, named != calendar.component(.weekday, from: date) {
                let thisYear = calendar.component(.year, from: now)
                let earlier = movedAhead ? [thisYear] : date < today ? [thisYear - 1] : []
                for y in earlier {
                    var t = c
                    t.year = y
                    if let d = calendar.date(from: t), calendar.component(.day, from: d) == day,
                       calendar.component(.weekday, from: d) == named { date = d; break }
                }
            }
            // "Saturday, Dec 6" when Dec 6 is a Sunday: keep the date, flag it for checking.
            let mismatch = named.map { $0 != calendar.component(.weekday, from: date) } ?? false
            return (date, mismatch ? .guess : .confident)
        }
    }

    /// Unusual absolute formats Apple's detector knows and the rules above don't ("December the 4th").
    /// Only used when the phrase names a month or a numeric date, so it never depends on the real clock.
    private func detectorFallback(in text: String, calendar: Calendar, now: Date) -> [DateHit] {
        let masked = text.blanking(Patterns.deadlineMask.allMatches(in: text).map(\.range))
        let system = Calendar.current
        return detector.matches(in: masked, options: [], range: NSRange(location: 0, length: (text as NSString).length)).compactMap { m in
            let phrase = text.substring(m.range)
            guard let date = m.date, Patterns.monthDay.matches(in: phrase) else { return nil }
            let c = system.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let hasYear = Patterns.year.matches(in: phrase)
            guard let month = c.month, let day = c.day,
                  let (start, conf) = resolve(.absolute(year: hasYear ? c.year : nil, month: month, day: day, namedWeekday: nil),
                                              time: nil, now: now, calendar: calendar) else { return nil }
            if Patterns.explicitTime.matches(in: phrase), let h = c.hour, let mi = c.minute,
               let timed = calendar.date(bySettingHour: h, minute: mi, second: 0, of: start) {
                return DateHit(ranges: [m.range], start: timed, duration: max(0, m.duration), hasTime: true, hasClockTime: true, hasDay: true, confidence: conf)
            }
            return DateHit(ranges: [m.range], start: start, duration: 0, hasTime: false, hasDay: true, confidence: conf)
        }
    }
}
