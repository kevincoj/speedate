import Foundation

/// Typing on a checklist row: the phrase is read like quick-add, but only what it names changes.
/// "fri" moves the day (keeps the time), "3pm" moves the time (keeps the day, and the event's length),
/// "in Royce 190" sets the place, and any other words replace the title. An empty phrase changes nothing.
public extension QuickAddParser {
    func edit(_ original: EventDraft, with phrase: String, now: Date = Date(), calendar: Calendar = .current) -> EventDraft {
        var out = editKeepingWaiting(original, with: phrase, now: now, calendar: calendar)
        // A waiting row (which week / which year) becomes known when a day is typed for it ("mar 10", "fri"); a time
        // alone or another week number doesn't say which.
        if original.pending != nil {
            let hits = finder.find(in: Shorthand.expand(phrase), now: now, calendar: calendar)
            let named = hits.contains { h in
                guard h.hasDay else { return false }
                if case .weekNumber = h.basis { return false }
                return true
            }
            if named || (original.repeats != nil && out.start != original.start) {
                out.pending = nil
                if out.dateConfidence == .unknown { out.dateConfidence = .confident }
            } else {
                out.start = original.start
                out.end = original.end
                out.isAllDay = original.isAllDay
                out.dateConfidence = original.dateConfidence
                // A typed time on a waiting row is kept for when its day is known.
                if let t = hits.first(where: \.hasTime) {
                    let c = calendar.dateComponents([.hour, .minute], from: t.start)
                    out.pending?.hour = c.hour
                    out.pending?.minute = c.minute
                    out.pending?.length = t.duration > 0 ? t.duration
                        : (original.pending?.hour == nil ? QuickAddParser.defaultEventLength : original.pending!.length)
                }
            }
        }
        return out
    }

    private func editKeepingWaiting(_ original: EventDraft, with phrase: String, now: Date, calendar: Calendar) -> EventDraft {
        let typed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return original }
        let input = Shorthand.expand(typed)
        var draft = original
        if let repeated = editRepeat(original, with: input, now: now, calendar: calendar) {
            // Anything typed besides the schedule ("starting jan 5 Royce 190") goes through the usual rules.
            let rest = repeated.rest.trimmingCharacters(in: .whitespaces)
            return rest.isEmpty || rest == input.trimmingCharacters(in: .whitespaces)
                ? repeated.draft : editKeepingWaiting(repeated.draft, with: repeated.rest, now: now, calendar: calendar)
        }

        var hit = finder.find(in: input, now: now, calendar: calendar).first
        // "fri 3pm" on a row that's already on a later Friday (Fri Oct 16): its own Friday, not the coming one.
        if var h = hit, h.hasDay, original.pending == nil, let old = original.start,
           Self.saysOnlyWeekday(h.ranges.map { input.substring($0) }.joined(separator: " ")),
           calendar.component(.weekday, from: old) == calendar.component(.weekday, from: h.start) {
            let shift = calendar.dateComponents([.day], from: calendar.startOfDay(for: h.start), to: calendar.startOfDay(for: old)).day ?? 0
            if shift > 0, let moved = calendar.date(byAdding: .day, value: shift, to: h.start) {
                h.start = moved
                hit = h
            }
        }
        let saysDeadline = Patterns.deadline.matches(in: input)
        if let hit { draft.apply(Self.moved(original, to: hit, saysDeadline: saysDeadline, calendar: calendar)) }

        var rest = input.blanking((hit?.ranges ?? []) + Patterns.deadline.allMatches(in: input).map(\.range))
        // Everything besides the date is a place name ("thu 3pm Royce Hall"): it's the place, the title stays.
        if let name = LocationFinder.placeName(Self.cleanTitle(rest)) {
            draft.location = name
            draft.locationConfidence = .confident
            return draft
        }
        if let place = LocationFinder.find(in: rest, afterDate: hit?.ranges.map(NSMaxRange).max()) {
            let without = rest.blanking([place.range])
            // A place that would be the whole phrase only counts when it says so ("in Royce Hall", "at Powell") or has a
            // room number ("Royce 190", "ms 4120"): "physics lab" or "Lab 6" on its own is a title.
            if !Self.cleanTitle(without).isEmpty || Self.saysPlace(rest, place.range) || Self.hasRoom(place.value) {
                draft.location = place.value
                draft.locationConfidence = .confident
                rest = without
            }
        }

        let title = Self.cleanTitle(rest)
        if !title.isEmpty {
            draft.title = title
            draft.titleConfidence = .confident
        }
        return draft
    }

    /// On a repeating row: "starting jan 5", "until mar 12", "for 8 weeks", "tue/thu 3pm" change only the schedule's
    /// first day, end, days or time; the rest stays (a written end stays written, a guessed one moves with the start).
    func editRepeat(_ original: EventDraft, with input: String, now: Date, calendar: Calendar) -> (draft: EventDraft, rest: String)? {
        guard let old = original.repeats, let start = original.start else { return nil }
        var m: RepeatMatch
        var dayHit: DateHit?
        if let found = RepeatFinder.find(in: input, requireDays: false) {
            m = found
        } else if let hit = finder.find(in: input, now: now, calendar: calendar).first(where: \.hasDay) {
            // A day typed on its own: a weekday ("fri 3pm") becomes the day it meets; a date ("jan 5") the new start.
            let dayText = hit.ranges.map { input.substring($0) }.joined(separator: " ")
            m = RepeatMatch()
            dayHit = hit
            if CaptureExtractor.weekdayWord.matches(in: dayText), !CaptureExtractor.notJustAWeekday.matches(in: dayText) {
                m.weekdays = [calendar.component(.weekday, from: hit.start)]
            } else {
                m.startRange = hit.ranges.dropFirst().reduce(hit.ranges[0]) { NSUnionRange($0, $1) }
            }
        } else {
            return nil
        }
        let daysTyped = m.weekdays != nil || m.isDaily
        if !daysTyped {
            m.weekdays = old.isDaily ? nil : old.weekdays
            m.isDaily = old.isDaily
            m.interval = old.interval
        }
        var rest = input.blanking(m.ranges + [m.startRange, m.untilRange].compactMap { $0 })
        let timeHit = dayHit.flatMap { $0.hasTime ? $0 : nil } ?? finder.find(in: rest, now: now, calendar: calendar).first { $0.hasTime }
        if let dayHit { rest = rest.blanking(dayHit.ranges) }
        if let timeHit { rest = rest.blanking(timeHit.ranges) }
        let length = original.end.map { $0.timeIntervalSince(start) } ?? Self.defaultEventLength
        var typedTime = timeHit
        if typedTime?.duration == 0, !original.isAllDay { typedTime?.duration = length }  // "3pm": the class keeps its length
        let hit = typedTime ?? DateHit(ranges: [], start: start, duration: original.isAllDay ? 0 : length,
                                     hasTime: !original.isAllDay, hasDay: true, confidence: Confidence.confident)
        var tied = repeating(m, in: input, hit: hit, title: original.title, now: now, calendar: calendar, captured: true,
                             termStart: m.startRange == nil ? calendar.startOfDay(for: start) : nil)
        if m.startRange == nil { tied.repeats.startConfidence = old.startConfidence }
        if m.untilRange == nil, m.forWeeks == nil, old.endConfidence == .confident {
            tied.repeats.until = old.until.map { tied.repeats.lastDay(onOrBefore: $0, first: tied.hit.start, calendar: calendar) }
            tied.repeats.endConfidence = .confident
        }
        var draft = original
        var when = Self.when(from: tied.hit, isDeadline: false, calendar: calendar)
        when.confidence = .confident
        draft.apply(when)
        draft.repeats = tied.repeats
        draft.repeats?.skips = old.skips  // holidays and "no class" days stay (shown when they're class days again)
        return (draft, rest)
    }

    /// The new date and time: what the phrase names, the rest from the event as it was.
    internal static func moved(_ old: EventDraft, to hit: DateHit, saysDeadline: Bool, calendar: Calendar) -> When {
        let wasTimed = old.start != nil && !old.isAllDay
        let oldLength: TimeInterval = {
            guard wasTimed, let s = old.start, let e = old.end, e > s else { return defaultEventLength }
            return e.timeIntervalSince(s)
        }()
        let day = calendar.startOfDay(for: hit.hasDay || old.start == nil ? hit.start : old.start!)
        func at(_ time: Date) -> Date {
            let t = calendar.dateComponents([.hour, .minute], from: time)
            return calendar.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: day) ?? day
        }

        if hit.hasTime {
            let time = at(hit.start)
            if saysDeadline || (old.isDeadline && hit.duration == 0) {
                return When(start: time.addingTimeInterval(-deadlineLength), end: time, isAllDay: false, isDeadline: true, confidence: .confident)
            }
            let length = hit.duration > 0 ? hit.duration : oldLength
            return When(start: time, end: time.addingTimeInterval(length), isAllDay: false, isDeadline: false, confidence: .confident)
        }
        if saysDeadline && !old.isDeadline {
            return When(start: day, end: day, isAllDay: true, isDeadline: true, confidence: .confident)  // "due fri", as in quick-add
        }
        if wasTimed, let start = old.start {
            let time = at(start)  // a new day, same time and length
            return When(start: time, end: time.addingTimeInterval(oldLength), isAllDay: false, isDeadline: old.isDeadline, confidence: .confident)
        }
        return When(start: day, end: day, isAllDay: true, isDeadline: saysDeadline || old.isDeadline, confidence: .confident)
    }

    /// A weekday on its own ("fri", "Friday 3pm"), not "next fri" or "this fri".
    private static let bareWeekday = Patterns.regex(#"^(?!.*\b(?:next|this|nxt)\b).*\b(?:mon|tue|tues|wed|weds|thu|thur|thurs|fri|sat|sun)(?:day|nesday|sday|rsday|urday)?\b"#)

    /// The date part is just a weekday: "fri 3pm" yes; "fri oct 9 3pm", "fri 10/9", "friday the 9th" no (taken as written).
    private static func saysOnlyWeekday(_ text: String) -> Bool {
        guard bareWeekday.firstMatch(in: text) != nil else { return false }
        let withoutTimes = timeWords.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        return monthOrNumber.firstMatch(in: withoutTimes) == nil
    }
    private static let timeWords = Patterns.regex(#"(?i)\b\d{1,2}(?::\d{2})?\s*(?:am|pm|a\.m\.|p\.m\.|a|p)\b|\b\d{1,2}:\d{2}\b|\bnoon\b|\bmidnight\b"#)
    private static let monthOrNumber = Patterns.regex(#"(?i)\d|\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\b"#)

    private static func hasRoom(_ place: String) -> Bool {
        guard let last = place.split(whereSeparator: \.isWhitespace).last, last.count >= 3 else { return false }
        return last.prefix(while: \.isNumber).count >= 3
    }

    private static func saysPlace(_ text: String, _ range: NSRange) -> Bool {
        let ns = text as NSString
        let found = ns.substring(with: range).lowercased().trimmingCharacters(in: .whitespaces)
        let before = ns.substring(to: range.location).lowercased().trimmingCharacters(in: .whitespaces)
        return ["in ", "at ", "@"].contains { found.hasPrefix($0) }
            || ["in", "at", "@"].contains { before.hasSuffix(" " + $0) || before == $0 }
    }
}
