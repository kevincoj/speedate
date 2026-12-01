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
        #"\b(due|deadline|submit(?:ted)?\s+by|turn(?:ed)?\s+in|closes|no\s+later\s+than)\b|\bby\s+(?=\d{1,2}(?::\d{2})?\s*(?:a\.?m\.?|p\.?m\.?)|noon\b|midnight\b|11:59)"#
    )

    /// Deadline words hidden from the date detector: it reads "due Fri" as a span starting now.
    static let deadlineMask = regex(
        #"\b(due|deadline|submit(?:ted)?\s+by|turn(?:ed)?\s+in|closes|no\s+later\s+than|by)\b"#
    )

    /// Words the detector folds into a date phrase that belong in the title.
    static let leadingMeal = regex(#"^(?:(?:breakfast|brunch|lunch|dinner|supper)\s+)+"#)

    /// Signs the phrase states a time of day (the detector defaults to noon otherwise).
    static let time = regex(
        #"\d{1,2}(?::\d{2})?\s*(?:a\.?m\.?|p\.?m\.?)(?![a-z])|\b\d{1,2}:\d{2}\b|\b(?:noon|midnight|tonight|morning|afternoon|evening|breakfast|brunch|lunch|dinner|supper)\b|\bat\s+\d{1,2}\b"#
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

    /// Weekday number (Calendar's 1 = Sunday) for a weekday word or abbreviation.
    static func weekdayNumber(_ word: String) -> Int? {
        let w = word.lowercased()
        let table: [(String, Int)] = [("sun", 1), ("mon", 2), ("tue", 3), ("wed", 4), ("thu", 5), ("fri", 6), ("sat", 7)]
        return table.first { w.hasPrefix($0.0) }?.1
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
