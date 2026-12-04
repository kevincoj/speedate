import Foundation

/// One of your calendars, as the picker lists it: where events go, and its colour ("#7986cb"; nil when unknown).
public struct CalendarChoice: Equatable, Sendable {
    public var destination: Destination
    public var colorHex: String?
    public var name: String { destination.calendarName }

    public init(destination: Destination, colorHex: String?) {
        self.destination = destination
        self.colorHex = colorHex
    }
}

/// The calendar picker (⌘K in the checklist footer and the popup): a searchable list of your calendars.
/// Typing filters by name (names starting with what's typed come first), ↑/↓ move, Enter picks, Esc closes.
/// No UI here, so the keys can be tested.
public struct CalendarPicker: Equatable {
    public enum Key: Equatable, Sendable { case up, down, enter, escape }
    public enum Outcome: Equatable, Sendable {
        case none
        case pick(CalendarChoice)
        case close
    }

    public private(set) var choices: [CalendarChoice]
    public private(set) var query = ""
    /// Index into `shown`.
    public private(set) var highlighted = 0
    private let current: Destination?
    /// The calendar meant by the highlight (kept when the list arrives or changes while open).
    private var wanted: Destination?

    /// Opens on the calendar in use (`current`), so Enter straight away keeps it.
    public init(choices: [CalendarChoice], current: Destination?) {
        self.choices = choices
        self.current = current
        wanted = current
        highlighted = choices.firstIndex { $0.destination == current } ?? 0
    }

    /// The calendars matching what's typed, in list order, names that start with it first.
    public var shown: [CalendarChoice] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return choices }
        let matching = choices.filter { $0.name.lowercased().contains(q) }
        return matching.filter { Self.startsWithWord($0.name, q) } + matching.filter { !Self.startsWithWord($0.name, q) }
    }

    /// "cla" starts "Classes" and "UCLA Classes" (a word in it), not "Declassified".
    private static func startsWithWord(_ name: String, _ q: String) -> Bool {
        name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(q) }
    }

    /// The list arrived (or changed) while open: keeps the same calendar highlighted when it's still there.
    public mutating func setChoices(_ new: [CalendarChoice]) {
        choices = new
        highlighted = shown.firstIndex { $0.destination == wanted } ?? 0
    }

    public mutating func type(_ text: String) {
        query = text
        highlighted = query.isEmpty ? (shown.firstIndex { $0.destination == current } ?? 0) : 0
        wanted = query.isEmpty ? current : shown.first?.destination
    }

    public mutating func handle(_ key: Key) -> Outcome {
        switch key {
        case .up: highlighted = max(highlighted - 1, 0)
        case .down: highlighted = min(highlighted + 1, max(shown.count - 1, 0))
        case .enter: return shown.indices.contains(highlighted) ? .pick(shown[highlighted]) : .none
        case .escape: return .close
        }
        if shown.indices.contains(highlighted) { wanted = shown[highlighted].destination }
        return .none
    }

    /// A click on a listed calendar.
    public func pick(at index: Int) -> Outcome {
        shown.indices.contains(index) ? .pick(shown[index]) : .none
    }
}
