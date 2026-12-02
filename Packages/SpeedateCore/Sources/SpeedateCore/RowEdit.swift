import Foundation

/// Typing on a checklist row: the phrase is read like quick-add, but only what it names changes.
/// "fri" moves the day (keeps the time), "3pm" moves the time (keeps the day, and the event's length),
/// "in Royce 190" sets the place, and any other words replace the title. An empty phrase changes nothing.
public extension QuickAddParser {
    func edit(_ original: EventDraft, with phrase: String, now: Date = Date(), calendar: Calendar = .current) -> EventDraft {
        let typed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return original }
        let input = Shorthand.expand(typed)
        var draft = original

        let hit = finder.find(in: input, now: now, calendar: calendar).first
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
            // room number ("Royce 190", "ms 6229"): "physics lab" or "Lab 6" on its own is a title.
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
