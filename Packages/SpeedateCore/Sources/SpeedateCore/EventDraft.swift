import Foundation

/// How sure the parser is about a field. Drives how the popup shows it:
/// confident = normal text, guess = filled and pre-selected, unknown = empty.
public enum Confidence: String, Codable, Equatable, Sendable {
    case confident
    case guess
    case unknown
}

/// One event as parsed from text, before the user confirms it.
public struct EventDraft: Codable, Equatable, Sendable {
    public var title: String = ""
    public var titleConfidence: Confidence = .unknown

    public var start: Date?
    /// For timed events, the end time. For all-day events, equal to `start`.
    public var end: Date?
    public var isAllDay: Bool = false
    public var isDeadline: Bool = false
    public var dateConfidence: Confidence = .unknown
    /// The clock time needed an AM/PM choice, distinct from a guessed day or default length.
    /// Optional storage keeps drafts saved before this field was introduced readable.
    private var amPMGuess: Bool?
    public var amPMGuessed: Bool {
        get { amPMGuess ?? false }
        set { amPMGuess = newValue ? true : nil }
    }
    /// Both endpoints were written, so a guessed range can be shown without including a default length.
    private var timeRange: Bool?
    public var hasTimeRange: Bool {
        get { timeRange ?? false }
        set { timeRange = newValue ? true : nil }
    }
    /// A before-class deadline has no class time on the captured page, independent of knowing its date.
    private var missingClassTime: Bool?
    public var classTimeMissing: Bool {
        get { missingClassTime ?? false }
        set { missingClassTime = newValue ? true : nil }
    }

    public var location: String = ""
    public var locationConfidence: Confidence = .unknown

    /// Repeating ("Mon, Wed, Fri until Feb 10"); nil = happens once.
    public var repeats: Repeat?

    /// Always the full source text plus where it came from (never lose information).
    public var notes: String = ""

    /// A time written in another time zone, as written ("11:59 PM ET"); `start`/`end` are already local. Shown beside
    /// the date and kept in the notes.
    public var writtenTime: String?

    /// The title as saved to the calendar: a deadline's starts with "Due: " (accuracy step 2), never twice.
    public var calendarTitle: String {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard isDeadline else { return t.isEmpty ? "Untitled event" : t }
        if t.lowercased().hasPrefix("due:") || t.lowercased().hasPrefix("due ") { return t }
        return "Due: " + (t.isEmpty ? "Untitled" : t)
    }

    /// Keeps a converted time's original wording: "Due 11:59 PM ET (as written)" at the top of the notes.
    public mutating func noteWrittenTime(_ written: String?) {
        writtenTime = written
        guard let written else { return }
        let line = "\(isDeadline ? "Due" : "At") \(written) (as written)"
        if !notes.hasPrefix(line) { notes = notes.isEmpty ? line : line + "\n" + notes }
    }

    /// Captures only: the date itself isn't known (which week, which year). `start`/`end` hold a placeholder; the row
    /// can't be ticked or saved until a page question is answered or a date is typed on it.
    public var pending: PendingDate?

    public init() {}

    /// The date is required to save, and must be known.
    public var canSave: Bool { start != nil && pending == nil }
}

/// The date/time part of an event, shared by quick-add parsing and the editable "When" field.
public struct When: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var isDeadline: Bool
    public var confidence: Confidence
    public var amPMGuessed: Bool
    public var hasTimeRange: Bool

    public init(start: Date, end: Date, isAllDay: Bool, isDeadline: Bool, confidence: Confidence,
                amPMGuessed: Bool = false, hasTimeRange: Bool = false) {
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.isDeadline = isDeadline
        self.confidence = confidence
        self.amPMGuessed = amPMGuessed
        self.hasTimeRange = hasTimeRange
    }
}

public extension EventDraft {
    mutating func apply(_ when: When?) {
        start = when?.start
        end = when?.end
        isAllDay = when?.isAllDay ?? false
        isDeadline = when?.isDeadline ?? false
        dateConfidence = when?.confidence ?? .unknown
        amPMGuessed = when?.amPMGuessed ?? false
        hasTimeRange = when?.hasTimeRange ?? false
        // A different day still needs the missing class time; an explicit clock time replaces the fallback.
        if when?.isAllDay != true { classTimeMissing = false }
    }

    var when: When? {
        guard let start, let end else { return nil }
        return When(start: start, end: end, isAllDay: isAllDay, isDeadline: isDeadline, confidence: dateConfidence,
                    amPMGuessed: amPMGuessed, hasTimeRange: hasTimeRange)
    }
}
