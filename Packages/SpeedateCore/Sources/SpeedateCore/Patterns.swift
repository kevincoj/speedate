import Foundation

/// Small regex helpers and the keyword lists the rules use.
enum Patterns {
    static func regex(_ pattern: String, caseInsensitive: Bool = true) -> NSRegularExpression {
        // Patterns are compile-time constants; a bad one is a programming error.
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    static let weekdayNames = "monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tues|tue|weds|wed|thurs|thur|thu|fri|sat|sun"
    static let monthNames = "january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec"

    /// Words that make an entry a deadline instead of a meeting.
    static let deadline = regex(
        #"\b(due|deadline|submit(?:ted)?\s+by|turn(?:ed)?\s+in|closes|no\s+later\s+than)\b|\bby\s+(?=\d{1,2}(?::\d{2})?\s*(?:a\.?m\.?|p\.?m\.?)|\d{1,2}(?::\d{2})?[ap]\b|noon\b|midnight\b|11:59|(?:today|tonight|tomorrow|this|next|end\s+of)\b|(?:\#(weekdayNames)|\#(monthNames))\b|\d{1,2}/\d{1,2})"#
    )

    /// Deadline words hidden from the date detector: it reads "due Fri" as a span starting now.
    static let deadlineMask = regex(
        #"\b(due|deadline|submit(?:ted)?\s+by|turn(?:ed)?\s+in|closes|no\s+later\s+than|by)\b"#
    )

    /// A time of day the text actually states (the detector defaults to noon otherwise).
    static let explicitTime = regex(
        #"\d{1,2}(?::\d{2})?\s*(?:a\.?m\.?|p\.?m\.?)(?![a-z])|\b\d{1,2}:\d{2}\b|\b(?:noon|midnight)\b|\bat\s+\d{1,2}\b"#
    )

    /// Signs the phrase states a day (weekday, month, numeric date or relative day).
    static let day = regex(
        #"\b(?:\#(weekdayNames)|\#(monthNames))\b\.?|\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b|\b\d{4}-\d{1,2}-\d{1,2}\b|\b(?:today|tomorrow|tmrw|tmr|tonight|yesterday|weekend|days?|weeks?)\b"#
    )

    /// A specific calendar date (month name or numeric), as opposed to "friday" or "tomorrow".
    static let monthDay = regex(
        #"\b(?:\#(monthNames))\b\.?|\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b|\b\d{4}-\d{1,2}-\d{1,2}\b"#
    )

    static let year = regex(#"\b(?:19|20)\d{2}\b|\b\d{1,2}/\d{1,2}/\d{2,4}\b"#)

    static let weekday = regex(#"\b(\#(weekdayNames))\b"#)

    /// Month number for a month word or abbreviation ("sept" → 9).
    static func monthNumber(_ word: String) -> Int? {
        let w = word.lowercased()
        let names = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return names.firstIndex { w.hasPrefix($0) }.map { $0 + 1 }
    }

    /// Weekday number (Calendar's 1 = Sunday) for a weekday word or abbreviation.
    static func weekdayNumber(_ word: String) -> Int? {
        let w = word.lowercased()
        let table: [(String, Int)] = [("sun", 1), ("mon", 2), ("tue", 3), ("wed", 4), ("thu", 5), ("fri", 6), ("sat", 7)]
        return table.first { w.hasPrefix($0.0) }?.1
    }
}

/// Expands shorthand before parsing ("tmr" → "tomorrow"). Notes keep the text as typed.
enum Shorthand {
    private static let table: [(NSRegularExpression, String)] = [
        (Patterns.regex(#"\b(?:tmrw|tmrow|tmr|tmw)\b"#), "tomorrow"),
        (Patterns.regex(#"\btdy\b"#), "today"),
        (Patterns.regex(#"\btonite\b"#), "tonight"),
        (Patterns.regex(#"\b(?:nxt|next)\s+(?:wk|week)\b"#), "next week"),
        (Patterns.regex(#"\bnxt\b"#), "next"),
        (Patterns.regex(#"\bthu(?:rs?)?\b\.?"#), "thursday"),
        (Patterns.regex(#"\btues?\b\.?"#), "tuesday"),
        (Patterns.regex(#"\bweds?\b\.?"#), "wednesday"),
    ]

    private static let tn = Patterns.regex(#"\btn\b"#)

    static func expand(_ text: String) -> String {
        let s = table.reduce(text) { s, rule in
            rule.0.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: rule.1)
        }
        // "tn" means tonight only when nothing else names a day: "nashville tn fri 7pm" keeps its "tn".
        guard !Patterns.day.matches(in: s) else { return s }
        return tn.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "tonight")
    }
}

extension NSRegularExpression {
    func firstMatch(in s: String) -> NSTextCheckingResult? {
        firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }

    func matches(in s: String) -> Bool {
        firstMatch(in: s) != nil
    }

    func allMatches(in s: String) -> [NSTextCheckingResult] {
        matches(in: s, range: NSRange(s.startIndex..., in: s))
    }
}

extension String {
    func substring(_ r: NSRange) -> String {
        (self as NSString).substring(with: r)
    }

    /// Replace the given ranges with spaces, keeping every other character at the same offset.
    func blanking(_ ranges: [NSRange]) -> String {
        let s = NSMutableString(string: self)
        for r in ranges where r.location != NSNotFound && NSMaxRange(r) <= s.length {
            s.replaceCharacters(in: r, with: String(repeating: " ", count: r.length))
        }
        return s as String
    }
}
