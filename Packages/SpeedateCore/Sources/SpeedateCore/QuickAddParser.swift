import Foundation

/// Turns typed text ("math 27b office hours thurs 3-4pm ms 4120") into an event draft.
/// Rules only, no AI: fast enough to run on every keystroke.
public final class QuickAddParser: @unchecked Sendable {  // only constants after init: safe to share between threads
    public static let deadlineLength: TimeInterval = 15 * 60
    public static let defaultEventLength: TimeInterval = 60 * 60

    let finder: DateFinder

    public init(finder: DateFinder = DateFinder()) {
        self.finder = finder
    }

    public func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> EventDraft {
        var draft = EventDraft()
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return draft }
        let input = Shorthand.expand(typed)

        // A repeat phrase ("mwf", "every friday", "until dec 11") is read first and hidden from the date reading.
        let repeatMatch = RepeatFinder.find(in: input)
        let dateText = repeatMatch.map { input.blanking($0.ranges) } ?? input
        let hits = finder.find(in: dateText, now: now, calendar: calendar)
        let isDeadline = Patterns.deadline.matches(in: input)
        draft.apply(hits.first.map { Self.when(from: $0, isDeadline: isDeadline, calendar: calendar) })

        // Whatever isn't the date, the repeat words, the deadline words or the place is the title.
        var rest = input.blanking((hits.first?.ranges ?? []) + (repeatMatch?.ranges ?? []) + Patterns.deadline.allMatches(in: input).map(\.range))
        let dateEnd = hits.first?.ranges.map(NSMaxRange).max()
        if let place = LocationFinder.find(in: rest, afterDate: dateEnd) {
            let without = rest.blanking([place.range])
            // Never let the place swallow the whole title ("physics lab tues 2pm" is a title, not a place).
            if !Self.cleanTitle(without).isEmpty {
                draft.location = place.value
                draft.locationConfidence = place.confidence
                rest = without
            }
        }

        draft.title = Self.cleanTitle(rest)
        if draft.title.isEmpty {
            draft.titleConfidence = .unknown
        } else {
            draft.titleConfidence = isDeadline ? .confident : .guess
        }

        if let repeatMatch {
            let tied = repeating(repeatMatch, in: input, hit: hits.first, title: draft.title, now: now, calendar: calendar)
            draft.apply(Self.when(from: tied.hit, isDeadline: isDeadline, calendar: calendar))
            draft.repeats = tied.repeats
        }

        draft.notes = Self.notes(for: typed, now: now)  // exactly as typed
        draft.noteWrittenTime(hits.first?.writtenTime)
        return draft
    }

    /// Re-reads the popup's "When" field after the user edits it.
    public func parseWhen(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> When? {
        let input = Shorthand.expand(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let hit = finder.find(in: input, now: now, calendar: calendar).first else { return nil }
        var when = Self.when(from: hit, isDeadline: Patterns.deadline.matches(in: input), calendar: calendar)
        when.confidence = .confident  // the user typed it
        return when
    }

    static func when(from hit: DateHit, isDeadline: Bool, calendar: Calendar) -> When {
        if !hit.hasTime {
            let day = calendar.startOfDay(for: hit.start)
            return When(start: day, end: day, isAllDay: true, isDeadline: isDeadline, confidence: hit.confidence)
        }
        if isDeadline {
            // A deadline is a short entry that ends at the deadline time.
            return When(start: hit.start.addingTimeInterval(-deadlineLength), end: hit.start,
                        isAllDay: false, isDeadline: true, confidence: hit.confidence, amPMGuessed: hit.amPMGuessed)
        }
        let length = hit.duration > 0 ? hit.duration : defaultEventLength
        return When(start: hit.start, end: hit.start.addingTimeInterval(length),
                    isAllDay: false, isDeadline: false, confidence: hit.confidence,
                    amPMGuessed: hit.amPMGuessed, hasTimeRange: hit.duration > 0)
    }

    private static let connectors: Set<String> = ["at", "on", "from", "by", "in", "for", "until", "till", "to", "this", "next", "@", "-", "–", "—", "|", "·", "&", "and"]

    static func cleanTitle(_ raw: String) -> String {
        var words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        func trimPunctuation(_ w: String) -> String {
            w.trimmingCharacters(in: CharacterSet(charactersIn: ",;:()[]"))
        }
        while let first = words.first, connectors.contains(trimPunctuation(first).lowercased()) || trimPunctuation(first).isEmpty {
            words.removeFirst()
        }
        while let last = words.last, connectors.contains(trimPunctuation(last).lowercased()) || trimPunctuation(last).isEmpty {
            words.removeLast()
        }
        var title = words.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–—|·"))
        if let first = title.first, first.isLowercase {
            title = first.uppercased() + title.dropFirst()
        }
        return title
    }

    static func notes(for text: String, now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE MMM d, yyyy 'at' h:mm a"
        return "\(text)\n\nQuick-added with Speedate on \(f.string(from: now))"
    }
}
