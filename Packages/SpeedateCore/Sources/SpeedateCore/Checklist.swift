import Foundation

/// The checklist shown when a capture finds 2 or more events: what's ticked, where the cursor is, title editing,
/// and what each key does. No UI here, so every key can be checked by the tests.
///
/// Keys (outside editing): ↑/↓ move · Space ticks · Enter adds the ticked ones · ⌘Enter adds all (not the
/// already-added ones unless ticked by hand) · ⌘E opens the row in the full popup · Esc cancels ·
/// typing a letter starts editing that row's title (the letter replaces it).
/// While editing: Space types a space · Enter or Tab finishes (never adds) · Esc undoes the title change ·
/// ↑/↓ or ⌘E finish, then move or open.
public struct Checklist: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var draft: EventDraft
        public var isPast: Bool
        /// Speedate already added this event (same title, start and calendar) or it's waiting to be sent.
        public var alreadyAdded: Bool
        public var ticked: Bool

        public init(draft: EventDraft, isPast: Bool, alreadyAdded: Bool, ticked: Bool) {
            self.draft = draft
            self.isPast = isPast
            self.alreadyAdded = alreadyAdded
            self.ticked = ticked
        }
    }

    public enum Key: Equatable, Sendable {
        case up, down, space, enter, commandEnter, tab, escape, commandE
        /// A typed character (not a space).
        case character(String)
    }

    public enum Outcome: Equatable, Sendable {
        case none
        /// Add these (in list order). Enter: the ticked rows; ⌘Enter: all rows except already-added ones not ticked.
        case add([EventDraft])
        case cancel
        /// Open this row in the full popup.
        case edit(Int)
    }

    public private(set) var rows: [Row]
    public private(set) var cursor: Int
    /// The row whose title is being edited, if any.
    public private(set) var editing: Int?
    private var titleBeforeEditing: (title: String, confidence: Confidence)?

    /// Upcoming events are ticked; past and already-added ones aren't. The cursor starts on `start` (the best event).
    public init(events: [CapturedEvent], start: Int? = nil, alreadyAdded: (EventDraft) -> Bool = { _ in false }) {
        rows = events.map { e in
            let added = alreadyAdded(e.draft)
            return Row(draft: e.draft, isPast: e.isPast, alreadyAdded: added, ticked: !e.isPast && !added)
        }
        cursor = min(max(start ?? 0, 0), max(rows.count - 1, 0))
    }

    public var tickedCount: Int { rows.filter(\.ticked).count }

    /// Whether a key's text is typing (starts editing a title). Arrows, Home/End, Page Up/Down, F-keys and fn-Delete
    /// arrive as private-use characters (U+F700–U+F8FF) and are not typing; nor are spaces or control characters.
    public static func isTyping(_ text: String) -> Bool {
        guard let scalar = text.unicodeScalars.first else { return false }
        if (0xF700...0xF8FF).contains(scalar.value) { return false }
        if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) { return false }
        return true
    }
    /// What ⌘Enter adds: everything, including past rows, except already-added rows you haven't ticked.
    public var addAllRows: [Row] { rows.filter { $0.ticked || !$0.alreadyAdded } }

    public mutating func handle(_ key: Key) -> Outcome {
        if let row = editing {
            switch key {
            case .space:
                rows[row].draft.title += " "
                titleChanged(row)
            case .character(let c):
                rows[row].draft.title += c
                titleChanged(row)
            case .enter, .tab, .commandEnter:
                finishEditing()  // finishing a title never adds anything
            case .escape:
                if let before = titleBeforeEditing {
                    rows[row].draft.title = before.title
                    rows[row].draft.titleConfidence = before.confidence
                }
                editing = nil
                titleBeforeEditing = nil
            case .up, .down:
                finishEditing()
                move(key == .up ? -1 : 1)
            case .commandE:
                finishEditing()
                return .edit(cursor)
            }
            return .none
        }

        guard !rows.isEmpty else { return key == .escape ? .cancel : .none }
        switch key {
        case .up: move(-1)
        case .down: move(1)
        case .space: rows[cursor].ticked.toggle()
        case .enter:
            let drafts = rows.filter(\.ticked).map(\.draft)
            return drafts.isEmpty ? .none : .add(drafts)
        case .commandEnter:
            let drafts = addAllRows.map(\.draft)
            return drafts.isEmpty ? .none : .add(drafts)
        case .tab: break
        case .escape: return .cancel
        case .commandE: return .edit(cursor)
        case .character(let c):
            // Typing starts editing this row's title: the letter replaces it (Esc brings it back).
            editing = cursor
            titleBeforeEditing = (rows[cursor].draft.title, rows[cursor].draft.titleConfidence)
            rows[cursor].draft.title = c
            titleChanged(cursor)
        }
        return .none
    }

    /// The title field's text while editing (the app's text field does the typing; this keeps the list in step).
    public mutating func setEditingTitle(_ title: String) {
        guard let row = editing else { return }
        rows[row].draft.title = title
        titleChanged(row)
    }

    /// Starts editing the cursor row without replacing its title (a click in the title).
    public mutating func beginEditing(at row: Int) {
        guard rows.indices.contains(row) else { return }
        if editing != nil { finishEditing() }
        cursor = row
        editing = row
        titleBeforeEditing = (rows[row].draft.title, rows[row].draft.titleConfidence)
    }

    public mutating func finishEditing() {
        editing = nil
        titleBeforeEditing = nil
    }

    public mutating func setTicked(_ row: Int, _ ticked: Bool) {
        guard rows.indices.contains(row) else { return }
        rows[row].ticked = ticked
    }

    public mutating func moveCursor(to row: Int) {
        guard rows.indices.contains(row) else { return }
        if editing != nil { finishEditing() }
        cursor = row
    }

    /// After the full popup (⌘E): the row takes the edited event; past and already-added are worked out again.
    public mutating func replace(_ row: Int, with draft: EventDraft, isPast: Bool, alreadyAdded: Bool) {
        guard rows.indices.contains(row) else { return }
        let wasAdded = rows[row].alreadyAdded
        let wasPast = rows[row].isPast
        rows[row].draft = draft
        rows[row].isPast = isPast
        rows[row].alreadyAdded = alreadyAdded
        if alreadyAdded && !wasAdded { rows[row].ticked = false }
        if wasPast && !isPast && !alreadyAdded { rows[row].ticked = true }  // moved to an upcoming date
        if isPast && !wasPast { rows[row].ticked = false }
    }

    /// Re-checks "already added" (after a title edit, or when the calendar changes).
    public mutating func refreshAlreadyAdded(_ check: (EventDraft) -> Bool) {
        for i in rows.indices {
            let added = check(rows[i].draft)
            if added && !rows[i].alreadyAdded { rows[i].ticked = false }
            rows[i].alreadyAdded = added
        }
    }

    private mutating func move(_ by: Int) {
        cursor = min(max(cursor + by, 0), rows.count - 1)
    }

    private mutating func titleChanged(_ row: Int) {
        rows[row].draft.titleConfidence = rows[row].draft.title.trimmingCharacters(in: .whitespaces).isEmpty ? .unknown : .confident
    }

    public static func == (a: Checklist, b: Checklist) -> Bool {
        a.rows == b.rows && a.cursor == b.cursor && a.editing == b.editing
    }
}

/// "Added 3 events", or "Added 2 of 3 · 1 waiting" when some couldn't be sent yet.
public struct BatchSummary: Equatable, Sendable {
    public var total: Int
    public var added: Int
    /// Kept and sent later on their own (offline, Google busy, sign-in needed).
    public var waiting: Int
    /// Kept, but need you (rejected, calendar missing).
    public var failed: Int

    public init(results: [SendResult]) {
        total = results.count
        added = results.filter { if case .sent = $0 { return true } else { return false } }.count
        failed = results.filter { if case .failed = $0 { return true } else { return false } }.count
        waiting = total - added - failed
    }

    public var allAdded: Bool { added == total }

    public var title: String {
        if allAdded { return total == 1 ? "Added 1 event" : "Added \(total) events" }
        var parts = [added == 0 ? "Couldn't add \(total) event\(total == 1 ? "" : "s") yet" : "Added \(added) of \(total)"]
        if waiting > 0 { parts.append("\(waiting) waiting") }
        if failed > 0 { parts.append("\(failed) need\(failed == 1 ? "s" : "") you") }
        return parts.joined(separator: " · ")
    }
}
