import Foundation

/// One date found in text.
public struct DateHit: Equatable, Sendable {
    /// Where the date phrase sits in the original text (several if fragments were merged).
    public var ranges: [NSRange]
    public var start: Date
    /// Length of an explicit range like "3-4pm"; 0 when none was given.
    public var duration: TimeInterval
    public var hasTime: Bool
    public var hasDay: Bool
    public var confidence: Confidence
}

/// Finds dates with Apple's built-in date detector, then corrects its known quirks.
public final class DateFinder {
    private let detector: NSDataDetector
    private static let weekdayBefore = Patterns.regex(#"\b(\#(Patterns.weekdayNames))\.?,?\s+$"#)

    public init() {
        detector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
    }

    public func find(in text: String, now: Date = Date(), calendar: Calendar = .current) -> [DateHit] {
        // Hide deadline words so "due Thu 11:59pm" is read as a point in time, not "from now until Thu".
        let masked = text.blanking(Patterns.deadlineMask.allMatches(in: text).map(\.range))
        let ns = text as NSString

        var hits: [DateHit] = []
        for m in detector.matches(in: masked, options: [], range: NSRange(location: 0, length: ns.length)) {
            guard var date = m.date else { continue }
            let full = ns.substring(with: m.range)
            var range = m.range

            // "dinner fri 7pm": keep "dinner" for the title, but still let it imply a time.
            if let meal = Patterns.leadingMeal.firstMatch(in: full) {
                range = NSRange(location: range.location + meal.range.length, length: range.length - meal.range.length)
            }
            let phrase = ns.substring(with: range)

            let hasTime = Patterns.time.matches(in: full)
            var hasDay = Patterns.day.matches(in: phrase)

            // "sun 2pm": the detector skips some weekday abbreviations right before a time.
            if hasTime && !hasDay,
               let wd = Self.weekdayBefore.firstMatch(in: ns.substring(to: range.location)),
               let named = Patterns.weekdayNumber(ns.substring(to: range.location).substring(wd.range(at: 1))) {
                let tc = calendar.dateComponents([.hour, .minute], from: date)
                var target = DateComponents()
                target.weekday = named
                target.hour = tc.hour
                target.minute = tc.minute
                if let next = calendar.nextDate(after: now.addingTimeInterval(-1), matching: target, matchingPolicy: .nextTime) {
                    date = next
                    range = NSRange(location: wd.range.location, length: NSMaxRange(range) - wd.range.location)
                    hasDay = true
                }
            }
            let hasMonthDay = Patterns.monthDay.matches(in: phrase)
            let hasYear = Patterns.year.matches(in: phrase)
            var confidence: Confidence = .confident

            if !hasTime {
                date = calendar.startOfDay(for: date)
            }
            if hasTime && !hasDay {
                // A bare time ("3pm") means the next time it comes around, which is an assumption.
                confidence = .guess
                if date < now, let next = calendar.date(byAdding: .day, value: 1, to: date) {
                    date = next
                }
            }
            if hasMonthDay && !hasYear && date < calendar.startOfDay(for: now),
               let next = calendar.date(byAdding: .year, value: 1, to: date) {
                // No year given: the next time that date comes around.
                date = next
            }
            if hasMonthDay, let wd = Patterns.weekday.firstMatch(in: phrase),
               let named = Patterns.weekdayNumber(phrase.substring(wd.range)),
               named != calendar.component(.weekday, from: date) {
                // "Saturday, Dec 6" but Dec 6 is a Sunday: keep the date, flag it for checking.
                confidence = .guess
            }

            hits.append(DateHit(ranges: [range], start: date, duration: max(0, m.duration),
                                hasTime: hasTime, hasDay: hasDay, confidence: confidence))
        }
        return Self.mergeFragments(hits, calendar: calendar)
    }

    /// Joins a date-only match with a time-only match ("Saturday, Dec 6" … "from 12–3pm").
    static func mergeFragments(_ hits: [DateHit], calendar: Calendar) -> [DateHit] {
        var result = hits
        var i = 0
        while i < result.count {
            let a = result[i]
            if a.hasDay && !a.hasTime,
               let j = result.indices.first(where: { $0 != i && result[$0].hasTime && !result[$0].hasDay }) {
                let t = result[j]
                let tc = calendar.dateComponents([.hour, .minute], from: t.start)
                if let merged = calendar.date(bySettingHour: tc.hour ?? 0, minute: tc.minute ?? 0, second: 0, of: a.start) {
                    result[i] = DateHit(ranges: a.ranges + t.ranges, start: merged, duration: t.duration,
                                        hasTime: true, hasDay: true, confidence: a.confidence)
                    result.remove(at: j)
                    if j < i { i -= 1 }
                }
            }
            i += 1
        }
        return result
    }
}
