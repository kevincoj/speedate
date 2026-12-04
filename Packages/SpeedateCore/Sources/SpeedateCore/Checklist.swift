import Foundation

/// The checklist shown when a capture finds 2 or more events: what's ticked, where the cursor is, row editing,
/// and what each key does. No UI here, so every key can be checked by the tests.
///
/// Keys (outside editing): ↑/↓ or Tab/⇧Tab move · Space ticks · Enter adds the ticked ones · ⌘Enter adds all (not the
/// already-added ones unless ticked by hand) · ⌘A ticks all (not already-added ones), or unticks all if they're all
/// ticked · ⌘E opens the row in the full popup · ⌘K (or Tab past the last row) picks the calendar · Esc cancels (with changes: the first Esc only warns) ·
/// typing starts editing the row: what's typed is read like quick-add and changes only what it names.
/// While editing: Space types a space · Enter finishes and stays (never adds) · Esc undoes that edit ·
/// ↑/↓ or ⌘E finish, then move or open · Tab / ⇧Tab save and open the next / previous row's box.
public struct Checklist: Equatable {
    public struct Row: Equatable, Sendable {
        public var draft: EventDraft
        public var isPast: Bool
        /// Speedate already added this event (same title, start and calendar) or it's waiting to be sent.
        public var alreadyAdded: Bool
        public var ticked: Bool
        /// A calendar chosen for this row alone (in the full popup, ⌘E); nil = the footer's calendar.
        public var calendar: Destination?

        public init(draft: EventDraft, isPast: Bool, alreadyAdded: Bool, ticked: Bool, calendar: Destination? = nil) {
            self.draft = draft
            self.isPast = isPast
            self.alreadyAdded = alreadyAdded
            self.ticked = ticked
            self.calendar = calendar
        }
    }

    public enum Key: Equatable, Sendable {
        case up, down, space, enter, commandEnter, tab, backTab, escape, commandE, commandA, commandK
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
        /// Esc with changes made: show "Esc again to discard changes" instead of closing.
        case confirmDiscard
        /// Open the calendar picker for the whole list (⌘K, or Tab past the last row).
        case pickCalendar
    }

    public private(set) var rows: [Row]
    public private(set) var cursor: Int
    /// The row being edited, if any, and what's been typed for it.
    public private(set) var editing: Int?
    public private(set) var editText = ""
    /// The first Esc with changes was pressed; the next one closes. Any other key (or `disarmEscape`) resets it.
    public private(set) var escapeArmed = false
    private var rowBeforeEditing: Row?
    private let originals: [EventDraft]
    private let parser: QuickAddParser
    private let now: Date
    private let calendar: Calendar
    private let isAdded: (EventDraft, Destination?) -> Bool
    /// The footer's calendar: every row goes there except rows given their own (`Row.calendar`).
    public private(set) var batchCalendar: Destination?
    /// The rows behind the last `.add` (in its order), so each can go to its own calendar.
    public private(set) var lastAddedRows: [Int] = []

    /// Upcoming events are ticked; past and already-added ones aren't. The cursor starts on `start` (the best event).
    /// Typed dates ("fri", "tomorrow") count from `now`.
    public init(events: [CapturedEvent], start: Int? = nil, now: Date = Date(), calendar: Calendar = .current,
                parser: QuickAddParser = QuickAddParser(), alreadyAdded: @escaping (EventDraft) -> Bool = { _ in false }) {
        self.init(events: events, start: start, now: now, calendar: calendar, parser: parser, destination: nil,
                  alreadyAddedIn: { d, _ in alreadyAdded(d) })
    }

    /// With the footer's calendar (`destination`); `alreadyAddedIn` says whether an event is already in a calendar.
    public init(events: [CapturedEvent], start: Int? = nil, now: Date = Date(), calendar: Calendar = .current,
                parser: QuickAddParser = QuickAddParser(), destination: Destination?,
                alreadyAddedIn: @escaping (EventDraft, Destination?) -> Bool) {
        batchCalendar = destination
        rows = events.map { e in
            let added = alreadyAddedIn(e.draft, destination)
            return Row(draft: e.draft, isPast: e.isPast, alreadyAdded: added, ticked: !e.isPast && !added && !e.startsUnticked)
        }
        originals = events.map(\.draft)
        cursor = min(max(start ?? 0, 0), max(rows.count - 1, 0))
        self.parser = parser
        self.now = now
        self.calendar = calendar
        isAdded = alreadyAddedIn
    }

    /// Where a row goes: its own calendar, else the footer's.
    public func destination(ofRow i: Int) -> Destination? {
        rows.indices.contains(i) ? (rows[i].calendar ?? batchCalendar) : batchCalendar
    }

    /// A row's own calendar, when it differs from the footer's (the row shows its name).
    public func ownCalendar(ofRow i: Int) -> Destination? {
        guard rows.indices.contains(i), let own = rows[i].calendar, own != batchCalendar else { return nil }
        return own
    }

    /// The footer's calendar changed: every row follows, except the ones given their own.
    public mutating func setCalendar(_ d: Destination) {
        escapeArmed = false
        batchCalendar = d
        recheckAdded()
    }

    /// One row's own calendar (from the full popup). It keeps it when the footer changes later.
    public mutating func setCalendar(_ d: Destination, forRow i: Int) {
        guard rows.indices.contains(i) else { return }
        escapeArmed = false
        if d != destination(ofRow: i) || rows[i].calendar != nil { rows[i].calendar = d }
        recheckAdded()
    }

    private mutating func recheckAdded() {
        for i in rows.indices {
            let added = isAdded(rows[i].draft, destination(ofRow: i))
            if added && !rows[i].alreadyAdded { rows[i].ticked = false }
            rows[i].alreadyAdded = added
        }
    }

    public var tickedCount: Int { rows.filter(\.ticked).count }

    /// Any event's title, date, time or place differs from what was captured (ticks don't count).
    public var hasEdits: Bool {
        zip(rows, originals).contains { row, original in
            let d = row.draft
            return d.title != original.title || d.start != original.start || d.end != original.end
                || d.isAllDay != original.isAllDay || d.location != original.location
        } || rows.contains { $0.calendar != nil }  // a row given its own calendar
    }

    /// Clicking elsewhere closes the list only when nothing would be lost.
    public var closesOnClickAway: Bool { !hasEdits }

    /// Whether a key's text is typing (starts editing a row). Arrows, Home/End, Page Up/Down, F-keys and fn-Delete
    /// arrive as private-use characters (U+F700–U+F8FF) and are not typing; nor are spaces or control characters.
    public static func isTyping(_ text: String) -> Bool {
        guard let scalar = text.unicodeScalars.first else { return false }
        if (0xF700...0xF8FF).contains(scalar.value) { return false }
        if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) { return false }
        return true
    }

    public static func isPast(_ d: EventDraft, now: Date, calendar: Calendar = .current) -> Bool {
        guard let end = d.end ?? d.start else { return false }
        return d.isAllDay ? end < calendar.startOfDay(for: now) : end < now
    }

    /// What ⌘Enter adds: everything, including past rows, except already-added rows you haven't ticked.
    public var addAllRows: [Row] { rows.filter { $0.ticked || !$0.alreadyAdded } }

    public mutating func handle(_ key: Key) -> Outcome {
        if key != .escape { escapeArmed = false }
        if let row = editing {
            switch key {
            case .space:
                setEditingText(editText + " ")
            case .character(let c):
                setEditingText(editText + c)
            case .enter, .commandEnter:
                finishEditing()  // finishing an edit never adds anything
            case .tab, .backTab:
                // Saves this edit and opens the next (⇧Tab: previous) row's box, empty; at the end it just closes.
                finishEditing()
                let next = row + (key == .tab ? 1 : -1)
                if rows.indices.contains(next) {
                    cursor = next
                    editing = next
                    rowBeforeEditing = rows[next]
                    editText = ""
                }
            case .escape:
                if let before = rowBeforeEditing { rows[row] = before }
                endEditing()
            case .up, .down:
                finishEditing()
                move(key == .up ? -1 : 1)
            case .commandE:
                finishEditing()
                return .edit(cursor)
            case .commandA:
                break  // selects the typed text (the app's text box does that)
            case .commandK:
                finishEditing()
                return .pickCalendar
            }
            return .none
        }

        guard !rows.isEmpty else { return key == .escape ? .cancel : .none }
        switch key {
        case .up: move(-1)
        case .down: move(1)
        case .space: rows[cursor].ticked.toggle()
        case .enter:
            lastAddedRows = rows.indices.filter { rows[$0].ticked }
            return lastAddedRows.isEmpty ? .none : .add(lastAddedRows.map { rows[$0].draft })
        case .commandEnter:
            lastAddedRows = rows.indices.filter { rows[$0].ticked || !rows[$0].alreadyAdded }
            return lastAddedRows.isEmpty ? .none : .add(lastAddedRows.map { rows[$0].draft })
        case .commandA:
            let tickable = rows.indices.filter { !rows[$0].alreadyAdded }
            if tickable.allSatisfy({ rows[$0].ticked }) {
                for i in rows.indices { rows[i].ticked = false }
            } else {
                for i in tickable { rows[i].ticked = true }
            }
        case .tab:
            if cursor == rows.count - 1 { return .pickCalendar }  // Tab past the last row: the footer's calendar
            move(1)
        case .backTab: move(-1)
        case .commandK: return .pickCalendar
        case .escape:
            if hasEdits && !escapeArmed {
                escapeArmed = true
                return .confirmDiscard
            }
            escapeArmed = false
            return .cancel
        case .commandE: return .edit(cursor)
        case .character(let c):
            // Typing starts editing this row: the text is read like quick-add (Esc brings the row back).
            editing = cursor
            rowBeforeEditing = rows[cursor]
            setEditingText(c)
        }
        return .none
    }

    /// The warning after the first Esc has gone (after a couple of seconds).
    public mutating func disarmEscape() { escapeArmed = false }

    /// What's typed in the row's box; the row changes as you type. A last word that's only the start of a date or time
    /// word ("f" → "fri", "to" → "today") waits, so the title doesn't flicker through it: it's read once it's a whole word,
    /// after a pause (`settleEditing`, which the app calls ~150 ms after the last key) or when editing finishes.
    public mutating func setEditingText(_ text: String) { apply(text, settled: false) }

    /// Reads what's typed as it stands, including a waiting partial word.
    public mutating func settleEditing() {
        guard editing != nil, isHoldingWord else { return }
        apply(editText, settled: true)
    }

    /// A partial date word is waiting (not yet shown on the row).
    public private(set) var isHoldingWord = false

    private mutating func apply(_ text: String, settled: Bool) {
        guard let row = editing, let before = rowBeforeEditing else { return }
        editText = text
        let waiting = settled ? nil : Self.partialDateWord(at: text)
        isHoldingWord = waiting != nil
        let phrase = waiting.map { String(text.dropLast($0.count)) } ?? text
        var r = before
        r.draft = parser.edit(before.draft, with: phrase, now: now, calendar: calendar)
        r.isPast = Self.isPast(r.draft, now: now, calendar: calendar)
        r.alreadyAdded = isAdded(r.draft, before.calendar ?? batchCalendar)
        if r.alreadyAdded && !before.alreadyAdded {
            r.ticked = false
        } else if before.isPast && !r.isPast && !r.alreadyAdded {
            r.ticked = true  // moved to an upcoming date
        } else if r.isPast && !before.isPast {
            r.ticked = false  // moved into the past
        }
        rows[row] = r
    }

    /// Words the row box reads as a date, a time or "due" (lowercase).
    static let dateWords: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "mon", "tue", "tues", "wed", "weds", "thu", "thur", "thurs", "fri", "sat", "sun",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "today", "tdy", "tonight", "tonite", "tn", "tomorrow", "tmr", "tmrw", "tmw", "tmrow", "next", "nxt", "this", "week", "weekend",
        "noon", "midnight", "morning", "afternoon", "evening", "night", "due",
    ]

    /// The last word, when it's letters only and just the start of a date word (not yet a whole one): "f", "th", "tomo".
    static func partialDateWord(at text: String) -> Substring? {
        guard let last = text.last, !last.isWhitespace else { return nil }
        let word = text.reversed().prefix { !$0.isWhitespace }
        guard word.allSatisfy(\.isLetter) else { return nil }
        let typed = String(word.reversed())
        let lower = typed.lowercased()
        guard !dateWords.contains(lower), dateWords.contains(where: { $0.hasPrefix(lower) }) else { return nil }
        return text.suffix(typed.count)
    }

    /// Starts editing a row with its title already in the box (a click in the title), so typing adds to it.
    public mutating func beginEditing(at row: Int) {
        guard rows.indices.contains(row) else { return }
        if editing != nil { finishEditing() }
        escapeArmed = false
        cursor = row
        editing = row
        rowBeforeEditing = rows[row]
        editText = rows[row].draft.title
    }

    /// Ends editing, reading any waiting partial word first.
    public mutating func finishEditing() {
        settleEditing()
        endEditing()
    }

    private mutating func endEditing() {
        isHoldingWord = false
        editing = nil
        editText = ""
        rowBeforeEditing = nil
    }

    public mutating func setTicked(_ row: Int, _ ticked: Bool) {
        guard rows.indices.contains(row) else { return }
        escapeArmed = false
        rows[row].ticked = ticked
    }

    public mutating func moveCursor(to row: Int) {
        guard rows.indices.contains(row) else { return }
        if editing != nil { finishEditing() }
        escapeArmed = false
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

    /// Re-checks "already added" (when the calendar changes).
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

    public static func == (a: Checklist, b: Checklist) -> Bool {
        a.rows == b.rows && a.cursor == b.cursor && a.editing == b.editing && a.editText == b.editText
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
