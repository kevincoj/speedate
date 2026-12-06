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

    public var location: String = ""
    public var locationConfidence: Confidence = .unknown

    /// Repeating ("Mon, Wed, Fri until Feb 10"); nil = happens once.
    public var repeats: Repeat?

    /// Always the full source text plus where it came from (never lose information).
    public var notes: String = ""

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

    public init(start: Date, end: Date, isAllDay: Bool, isDeadline: Bool, confidence: Confidence) {
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.isDeadline = isDeadline
        self.confidence = confidence
    }
}

public extension EventDraft {
    mutating func apply(_ when: When?) {
        start = when?.start
        end = when?.end
        isAllDay = when?.isAllDay ?? false
        isDeadline = when?.isDeadline ?? false
        dateConfidence = when?.confidence ?? .unknown
    }

    var when: When? {
        guard let start, let end else { return nil }
        return When(start: start, end: end, isAllDay: isAllDay, isDeadline: isDeadline, confidence: dateConfidence)
    }
}
