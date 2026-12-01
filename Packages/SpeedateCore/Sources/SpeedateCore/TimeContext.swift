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
