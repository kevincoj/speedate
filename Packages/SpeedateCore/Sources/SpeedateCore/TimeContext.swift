import Foundation

/// Words that say what time of day a bare hour means ("dinner tmr 8" → 8 PM).
/// Only used for hours written without am/pm; an explicit am/pm always wins. Extend the lists here.
public enum TimeContext {
    /// Bare hours 5–12 are PM; 12 means midnight (the start of the next day).
    public static let evening = ["dinner", "supper", "party", "social", "drinks", "night", "show", "concert", "movie", "trivia", "tonight"]
    /// Bare hours 5–11 are AM.
    public static let morning = ["breakfast", "coffee", "standup"]
    /// 11 is AM, 12 is noon, 1–2 are PM.
    public static let lunch = ["lunch"]

    enum Kind { case evening, morning, lunch }

    private static let pattern: NSRegularExpression = {
        let all = (evening + morning + lunch).map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        return Patterns.regex(#"\b(\#(all))\b"#)
    }()

    /// The first context word in the text decides.
    static func kind(in text: String) -> Kind? {
        guard let m = pattern.firstMatch(in: text) else { return nil }
        let word = text.substring(m.range(at: 1)).lowercased()
        if evening.contains(word) { return .evening }
        if morning.contains(word) { return .morning }
        return .lunch
    }

    /// The hour a context word clearly gives a bare hour next to it ("dinner 8" → 20, "lunch 1" → 13, "breakfast 8" → 8),
    /// or nil when its rule doesn't cover that hour ("dinner 2"). "night" is left to the part-of-day rules.
    static func clearHour(_ h: Int, word: String) -> Int? {
        let w = word.lowercased()
        if evening.contains(w), w != "night", (5...12).contains(h) { return h + 12 }
        if morning.contains(w), (5...11).contains(h) { return h }
        if lunch.contains(w) { return h == 11 || h == 12 ? h : (h == 1 || h == 2 ? h + 12 : nil) }
        return nil
    }

    /// A bare hour right next to a context word, in either order: "dinner 8", "8 dinner", "dinner with sam 8".
    /// Not counts ("dinner for 8 people", "lunch 2 hours").
    static let nextToWord: NSRegularExpression = {
        let words = (evening + morning + lunch).filter { $0 != "night" }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let notCount = #"(?![:/.\d])(?!\s*(?:people|ppl|guests|persons|friends|of|min|mins|minutes|hours?|hrs?|days?|weeks?|%|st|nd|rd|th)\b)"#
        return Patterns.regex(#"\b(\#(words))(?:\s+with\s+[a-z'’]+(?:\s+[a-z'’]+)?)?\s+(\d{1,2})\b\#(notCount)|(?<![\d:/.\-])\b(\d{1,2})\s+(\#(words))\b"#)
    }()

    /// A bare hour 1–12 as a 24-hour value (24 = midnight at the end of that day).
    /// Without a context word: 1–7 PM, 8–11 AM, 12 noon.
    static func hour(forBare h: Int, in text: String) -> Int {
        switch kind(in: text) {
        case .evening where (5...12).contains(h): return h + 12
        case .morning where (5...11).contains(h): return h
        case .lunch where h == 11 || h == 12: return h
        case .lunch where h == 1 || h == 2: return h + 12
        default: return (1...7).contains(h) ? h + 12 : h
        }
    }
}
