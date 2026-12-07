import Foundation

/// The checklist shown when a capture finds 2 or more events: what's ticked, where the cursor is, row editing,
/// and what each key does. No UI here, so every key can be checked by the tests.
///
/// Keys (outside editing): ↑/↓ or Tab/⇧Tab move · Space ticks · Enter checks guesses about when in big lists, then
/// adds the ticked ones · ⌘Enter adds all (not the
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
        /// The date isn't known (which week, which year): can't be ticked or added until answered or typed.
        public var isWaiting: Bool { draft.pending != nil }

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
        /// ⌘I: show or hide every row's details.
        case commandI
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
        /// Space (or a click) on a waiting row: say "Answer the question above, or type a date on this row".
        case waiting
    }

    /// A page question at the top of the list (owner 2026-12-05/06), asked once. `text` is the answer box: it starts
    /// with the page's suggestion, but nothing is filled in until Enter.
    public struct Question: Equatable, Sendable {
        public var kind: PageQuestion
        public var text: String
        public var answered = false
        /// Why the last Enter didn't take ("Type a date, e.g. Mon Jan 4").
        public var problem: String?
        /// What it asks: "This page counts weeks. Week 1 starts:", "Classes start:", "Which year?".
        public var prompt: String
        /// Once answered: "Week 1: Mon Jan 4 – Sun Jan 10", "Classes start: Mon Jan 4", "Year: 2027".
        public var summary = ""
        /// The answer it was last given.
        public var answer: PageAnswer?
    }

    public private(set) var questions: [Question] = []
    /// The question box the keys go to; nil = the rows.
    public private(set) var focusedQuestion: Int?
    /// Rows as they were before any answer: re-answering starts from these (rows typed over since are left alone).
    private var waitingOriginals: [Int: EventDraft] = [:]
    public var waitingCount: Int { rows.filter(\.isWaiting).count }

    public private(set) var rows: [Row] {
        didSet { rememberGuessStops() }
    }
    public private(set) var cursor: Int
    /// The row being edited, if any, and what's been typed for it.
    public private(set) var editing: Int?
    public private(set) var editText = ""
    /// The first Esc with changes was pressed; the next one closes. Any other key (or `disarmEscape`) resets it.
    public private(set) var escapeArmed = false
    /// "Show details" (⌘I or the footer button): every row expanded inline with its details lines.
    public var showDetails = false

    private var checkedGuessRows: Set<Int> = []
    private var presentedGuessRow: Int?
    private var beforeClassRows: Set<Int> = []
    private var hadGuessStops = false

    /// Ticked rows with an unchecked guess about when; one Enter checks a whole row.
    public var rowsToCheck: Int { reviewApplies ? rows.indices.filter(needsGuessCheck).count : 0 }

    /// Merely moving the cursor onto a guess doesn't acknowledge it: Enter must present it first.
    public var guessReviewRow: Int? {
        guard reviewApplies, let i = presentedGuessRow, i == cursor, needsGuessCheck(i) else { return nil }
        return i
    }

    public var guessReviewFooter: String? {
        guard reviewApplies, tickedCount > 0 else { return nil }
        let count = rowsToCheck
        if count == 0 { return "✓ Guesses checked · ⏎ add \(tickedCount)" }
        if let i = guessReviewRow, let description = guessDescription(ofRow: i) {
            return "⚠ \(count) to check · this one: \(description)"
        }
        return "⚠ \(count) to check · ⏎ check them"
    }

    /// The app shows this beneath the review line while a row is being checked.
    public var guessReviewKeys: String? {
        guessReviewRow == nil ? nil : "⏎ looks right · type to fix · ⌘⏎ add now without checking · Esc cancel"
    }

    private var reviewApplies: Bool {
        rows.count >= 5 && hadGuessStops
    }

    private mutating func rememberGuessStops() {
        if rows.count >= 5 && rows.indices.contains(where: hasGuessStop) { hadGuessStops = true }
    }

    private func needsGuessCheck(_ i: Int) -> Bool {
        rows[i].ticked && !checkedGuessRows.contains(i) && hasGuessStop(i)
    }

    private func hasGuessStop(_ i: Int) -> Bool {
        let d = rows[i].draft
        guard !rows[i].isWaiting else { return false }
        return (d.amPMGuessed && !d.isAllDay && (d.isDeadline ? d.end : d.start) != nil)
            || (d.repeats?.endConfidence == .guess && d.repeats?.until != nil)
            || hasClassTimeGuess(d, row: i)
    }

    private func hasClassTimeGuess(_ d: EventDraft, row: Int) -> Bool {
        d.isDeadline && d.isAllDay && (d.classTimeMissing
            || (beforeClassRows.contains(row) && d.dateConfidence == .guess))
    }

    private func guessDescription(ofRow i: Int) -> String? {
        let d = rows[i].draft
        guard !rows[i].isWaiting else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        var parts: [String] = []
        if d.amPMGuessed, !d.isAllDay, let time = d.isDeadline ? d.end : d.start {
            f.dateFormat = "h:mm a"
            var text = f.string(from: time)
            if d.hasTimeRange, !d.isDeadline, let end = d.end { text += "–" + f.string(from: end) }
            parts.append("\(text) (AM/PM guessed)")
        }
        if let r = d.repeats, r.endConfidence == .guess, let until = r.until {
            f.dateFormat = "EEE MMM d"
            parts.append("repeats until \(f.string(from: until)) (end date guessed)")
        }
        if hasClassTimeGuess(d, row: i) {
            parts.append("all day (class time not on the page)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// What a row's one line can't fit: the full place, and which parts are guesses. (The app adds the calendar.)
    public func details(ofRow i: Int) -> [String] {
        guard rows.indices.contains(i) else { return [] }
        let d = rows[i].draft
        var out = [d.location.isEmpty ? "Where: no place found" : "Where: \(d.location)" + (d.locationConfidence == .guess ? " (guess)" : "")]
        var guesses: [String] = []
        if d.pending == nil, d.dateConfidence == .guess { guesses.append("date") }
        if d.titleConfidence == .guess { guesses.append("title") }
        if !d.location.isEmpty, d.locationConfidence == .guess { guesses.append("place") }
        if let r = d.repeats, r.startConfidence == .guess || r.endConfidence == .guess { guesses.append("repeat dates") }
        if !guesses.isEmpty { out.append("Guesses: " + guesses.joined(separator: ", ")) }
        return out
    }
    private var rowBeforeEditing: Row?
    private let originals: [EventDraft]
    private let parser: QuickAddParser
    private let now: Date
    private let calendar: Calendar
    private let isAdded: (EventDraft, Destination?) -> Bool
    private var startsUnticked: [Bool] = []
    /// The footer's calendar: every row goes there except rows given their own (`Row.calendar`).
    public private(set) var batchCalendar: Destination?
    /// The rows behind the last `.add` (in its order), so each can go to its own calendar.
    public private(set) var lastAddedRows: [Int] = []

    /// Upcoming events are ticked; past and already-added ones aren't. The cursor starts on `start` (the best event).
    /// Typed dates ("fri", "tomorrow") count from `now`.
    public init(events: [CapturedEvent], start: Int? = nil, now: Date = Date(), calendar: Calendar = .current,
                parser: QuickAddParser = QuickAddParser(), alreadyAdded: @escaping (EventDraft) -> Bool = { _ in false },
                questions: [PageQuestion] = [], suggestions: [PageQuestion: PageAnswer] = [:]) {
        self.init(events: events, start: start, now: now, calendar: calendar, parser: parser, destination: nil,
                  alreadyAddedIn: { d, _ in alreadyAdded(d) }, questions: questions, suggestions: suggestions)
    }

    /// With the footer's calendar (`destination`); `alreadyAddedIn` says whether an event is already in a calendar.
    public init(events: [CapturedEvent], start: Int? = nil, now: Date = Date(), calendar: Calendar = .current,
                parser: QuickAddParser = QuickAddParser(), destination: Destination?,
                alreadyAddedIn: @escaping (EventDraft, Destination?) -> Bool,
                questions: [PageQuestion] = [], suggestions: [PageQuestion: PageAnswer] = [:]) {
        batchCalendar = destination
        rows = events.map { e in
            let added = alreadyAddedIn(e.draft, destination)
            return Row(draft: e.draft, isPast: e.isPast, alreadyAdded: added,
                       ticked: !e.isPast && !added && !e.startsUnticked && e.draft.pending == nil)
        }
        startsUnticked = events.map(\.startsUnticked)
        beforeClassRows = Set(events.indices.filter { events[$0].beforeClass })
        for (i, e) in events.enumerated() where e.draft.pending != nil { waitingOriginals[i] = e.draft }
        let weeks = events.contains { if case .week? = $0.draft.pending?.need { return true } else { return false } }
        self.questions = questions.map { q in
            let prompt: String
            switch q {
            case .year: prompt = "Which year?"
            case .termStart: prompt = weeks ? "This page counts weeks. Week 1 starts:" : "Classes start:"
            case .from: prompt = "Relative dates count from:"
            }
            return Question(kind: q, text: suggestions[q].map { Self.text(of: $0, calendar: calendar) } ?? "",
                            prompt: prompt)
        }
        focusedQuestion = questions.isEmpty ? nil : 0
        originals = events.map(\.draft)
        cursor = min(max(start ?? 0, 0), max(rows.count - 1, 0))
        self.parser = parser
        self.now = now
        self.calendar = calendar
        isAdded = alreadyAddedIn
        rememberGuessStops()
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
        if let q = focusedQuestion, editing == nil {
            switch key {
            case .enter:
                if submitAnswer(q) {
                    if let next = questions.indices.first(where: { !questions[$0].answered && $0 > q }) {
                        focusedQuestion = next
                    } else {
                        focusRows()
                    }
                }
                return .none
            case .tab, .down:
                if questions.indices.contains(q + 1) { focusedQuestion = q + 1 } else { focusRows() }
                return .none
            case .backTab, .up:
                if q > 0 { focusedQuestion = q - 1 }
                return .none
            case .commandI:
                showDetails.toggle()
                return .none
            case .space, .character, .commandA:
                return .none  // typing goes to the answer box (the app's text field)
            case .commandEnter, .commandK, .escape, .commandE:
                break  // as on the rows
            }
        }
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
            case .commandI:
                showDetails.toggle()
            }
            return .none
        }

        guard !rows.isEmpty else { return key == .escape ? .cancel : .none }
        switch key {
        case .up:
            if cursor == 0, !questions.isEmpty { focusedQuestion = questions.count - 1 } else { move(-1) }
        case .down: move(1)
        case .space:
            if rows[cursor].isWaiting { return .waiting }
            setTicked(cursor, !rows[cursor].ticked)
        case .enter:
            if reviewApplies {
                let current = guessReviewRow
                if let current { checkedGuessRows.insert(current) }
                presentedGuessRow = nil
                if let next = (0..<rows.count).map({ (cursor + $0) % rows.count }).first(where: needsGuessCheck) {
                    cursor = next
                    presentedGuessRow = next
                    return .none
                }
                if current != nil { return .none }  // the next Enter adds, after showing the done line
            }
            lastAddedRows = rows.indices.filter { rows[$0].ticked && !rows[$0].isWaiting }
            return lastAddedRows.isEmpty ? .none : .add(lastAddedRows.map { rows[$0].draft })
        case .commandEnter:
            lastAddedRows = rows.indices.filter { (rows[$0].ticked || !rows[$0].alreadyAdded) && !rows[$0].isWaiting }
            return lastAddedRows.isEmpty ? .none : .add(lastAddedRows.map { rows[$0].draft })
        case .commandA:
            let tickable = rows.indices.filter { !rows[$0].alreadyAdded && !rows[$0].isWaiting }
            if tickable.allSatisfy({ rows[$0].ticked }) {
                for i in rows.indices { rows[i].ticked = false }
                presentedGuessRow = nil
            } else {
                for i in tickable { rows[i].ticked = true }
            }
        case .tab:
            if cursor == rows.count - 1 { return .pickCalendar }  // Tab past the last row: the footer's calendar
            move(1)
        case .backTab:
            if cursor == 0, !questions.isEmpty { focusedQuestion = questions.count - 1 } else { move(-1) }
        case .commandK: return .pickCalendar
        case .commandI: showDetails.toggle()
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
        if let time = parser.finder.find(in: Shorthand.expand(phrase), now: now, calendar: calendar).first(where: \.hasTime) {
            r.draft.amPMGuessed = time.amPMGuessed
            r.draft.hasTimeRange = time.duration > 0
        } else {
            // A day or repeat edit can replace When while keeping the original clock time.
            r.draft.amPMGuessed = before.draft.amPMGuessed
            r.draft.hasTimeRange = before.draft.hasTimeRange
        }
        if rows.count >= 5, beforeClassRows.contains(row), before.draft.isAllDay, before.draft.dateConfidence == .guess,
           r.draft.isDeadline, r.draft.isAllDay {
            // Moving the day doesn't supply the missing class time.
            r.draft.dateConfidence = .guess
        }
        r.isPast = Self.isPast(r.draft, now: now, calendar: calendar)
        r.alreadyAdded = isAdded(r.draft, before.calendar ?? batchCalendar)
        if r.alreadyAdded && !before.alreadyAdded {
            r.ticked = false
        } else if before.isWaiting && !r.isWaiting {
            r.ticked = !r.isPast && !r.alreadyAdded  // its date is known now
        } else if before.isPast && !r.isPast && !r.alreadyAdded {
            r.ticked = true  // moved to an upcoming date
        } else if r.isPast && !before.isPast {
            r.ticked = false  // moved into the past
        }
        rows[row] = r
        filledBy[row] = nil  // typed over: re-answering a question leaves it alone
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
        focusedQuestion = nil
        cursor = row
        editing = row
        rowBeforeEditing = rows[row]
        editText = rows[row].draft.title
    }

    /// Ends editing, reading any waiting partial word first.
    public mutating func finishEditing() {
        settleEditing()
        if let row = editing, let before = rowBeforeEditing {
            checkGuessChanged(on: row, from: before.draft, typedPhrase: editText)
        }
        endEditing()
    }

    /// Explicitly supplying a guessed part checks the row. Any guessed value that changes automatically reopens it,
    /// even when the same edit explicitly fixes another guess on that row.
    /// Full-popup replacements carry explicit fixes in the draft's guess markers; page answers can only reopen checks.
    private mutating func checkGuessChanged(on row: Int, from before: EventDraft, typedPhrase: String? = nil,
                                           allowsFix: Bool = true) {
        guard rows.count >= 5 else { return }
        let after = rows[row].draft
        guard before.pending == nil, after.pending == nil else {
            checkedGuessRows.remove(row)
            if presentedGuessRow == row { presentedGuessRow = nil }
            return
        }
        func clock(_ date: Date?) -> DateComponents? {
            date.map { calendar.dateComponents([.hour, .minute], from: $0) }
        }
        var explicitTime = allowsFix && !after.amPMGuessed && !after.isAllDay
        var explicitEnd = allowsFix && after.repeats?.endConfidence == .confident
        if let typedPhrase {
            let input = Shorthand.expand(typedPhrase)
            let time = parser.finder.find(in: input, now: now, calendar: calendar).first(where: \.hasTime)
            explicitTime = explicitTime && time != nil && time?.amPMGuessed == false
            let repeatMatch = RepeatFinder.find(in: input, requireDays: false)
            explicitEnd = explicitEnd && (repeatMatch?.untilRange != nil || repeatMatch?.forWeeks != nil)
        }
        let clockChanged = clock(before.isDeadline ? before.end : before.start)
            != clock(after.isDeadline ? after.end : after.start)
            || ((before.hasTimeRange || after.hasTimeRange) && clock(before.end) != clock(after.end))
            || before.isAllDay != after.isAllDay || before.hasTimeRange != after.hasTimeRange
        let timeChanged = before.amPMGuessed != after.amPMGuessed
            || ((before.amPMGuessed || after.amPMGuessed) && clockChanged)
        let repeatChanged = (before.repeats?.endConfidence == .guess || after.repeats?.endConfidence == .guess)
            && (before.repeats?.until != after.repeats?.until || before.repeats?.endConfidence != after.repeats?.endConfidence)
        let classChanged = hasClassTimeGuess(before, row: row) != hasClassTimeGuess(after, row: row)
        if (timeChanged && !explicitTime) || (repeatChanged && !explicitEnd) || (classChanged && !explicitTime) {
            checkedGuessRows.remove(row)
            if presentedGuessRow == row { presentedGuessRow = nil }
            return
        }
        if (explicitTime && (before.amPMGuessed || hasClassTimeGuess(before, row: row)))
            || (explicitEnd && before.repeats?.endConfidence == .guess) {
            checkedGuessRows.insert(row)
            if presentedGuessRow == row { presentedGuessRow = nil }
        }
    }

    private mutating func endEditing() {
        isHoldingWord = false
        editing = nil
        editText = ""
        rowBeforeEditing = nil
    }

    public mutating func setTicked(_ row: Int, _ ticked: Bool) {
        guard rows.indices.contains(row), !rows[row].isWaiting else { return }
        escapeArmed = false
        rows[row].ticked = ticked
        if !ticked, presentedGuessRow == row { presentedGuessRow = nil }
    }

    public mutating func moveCursor(to row: Int) {
        guard rows.indices.contains(row) else { return }
        if editing != nil { finishEditing() }
        escapeArmed = false
        focusedQuestion = nil
        presentedGuessRow = nil
        cursor = row
    }

    /// After the full popup (⌘E): the row takes the edited event; past and already-added are worked out again.
    public mutating func replace(_ row: Int, with draft: EventDraft, isPast: Bool, alreadyAdded: Bool) {
        guard rows.indices.contains(row) else { return }
        let wasAdded = rows[row].alreadyAdded
        let wasPast = rows[row].isPast
        let wasWaiting = rows[row].isWaiting
        let before = rows[row].draft
        filledBy[row] = nil
        rows[row].draft = draft
        checkGuessChanged(on: row, from: before)
        if wasWaiting && !rows[row].isWaiting { rows[row].ticked = !isPast && !alreadyAdded }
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

    // MARK: Page questions

    public mutating func focusRows() {
        focusedQuestion = nil
        if let first = rows.indices.first(where: { waitingOriginals[$0] != nil && !rows[$0].isWaiting }) ?? rows.indices.first(where: { rows[$0].isWaiting }) {
            cursor = first
        }
    }

    public mutating func focusQuestion(_ i: Int) {
        guard questions.indices.contains(i) else { return }
        if editing != nil { finishEditing() }
        focusedQuestion = i
    }

    /// What's in the answer box (the app's text field).
    public mutating func setAnswerText(_ i: Int, _ text: String) {
        guard questions.indices.contains(i) else { return }
        questions[i].text = text
        questions[i].problem = nil
    }

    /// Reads the answer box and fills in every row waiting for this question. False when it can't be read.
    @discardableResult
    public mutating func submitAnswer(_ i: Int) -> Bool {
        guard questions.indices.contains(i) else { return false }
        escapeArmed = false
        let q = questions[i]
        let answer: PageAnswer
        switch q.kind {
        case .year:
            guard let m = Self.yearPattern.firstMatch(in: q.text), var y = Int(q.text.substring(m.range)) else {
                questions[i].problem = "Type a year, e.g. \(calendar.component(.year, from: now))"
                return false
            }
            if y < 100 { y += 2000 }
            answer = .year(y)
        case .termStart, .from:
            let text = Shorthand.expand(q.text)
            guard let hit = DateFinder(screenText: false).find(in: text, now: now, calendar: calendar).first(where: \.hasDay) else {
                questions[i].problem = "Type a date, e.g. Mon Jan 4"
                return false
            }
            var day = calendar.startOfDay(for: hit.start)
            if q.kind == .from {
                let today = calendar.startOfDay(for: now)
                // A count-from answer names a reference day: yearless dates and weekdays count back.
                // Keep written years and the ordinary forward-looking week/class answer rules.
                if case .noYear(let month, let date, _) = hit.basis, day > today,
                   let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
                   let recent = calendar.nextDate(after: tomorrow, matching: DateComponents(month: month, day: date),
                                                  matchingPolicy: .strict, direction: .backward) {
                    day = calendar.startOfDay(for: recent)
                } else if case .weekday(let weekday, _)? = DateFinder.findDays(in: text).first?.kind {
                    let daysBack = (calendar.component(.weekday, from: today) - weekday + 7) % 7
                    day = calendar.date(byAdding: .day, value: -daysBack, to: today)!
                }
            }
            answer = q.kind == .from ? .from(day) : .termStart(day)
        }
        // Each row waiting for this question starts again from how it was captured (so re-answering moves it), unless it
        // was typed over since.
        let affected = waitingOriginals.keys.sorted().filter { idx in
            guard let original = waitingOriginals[idx], original.pending?.question == q.kind else { return false }
            return rows[idx].isWaiting || filledBy[idx] == q.kind
        }
        let filled = PageAnswers.apply(answer, to: affected.map { waitingOriginals[$0]! }, calendar: calendar)
        for (idx, draft) in zip(affected, filled) {
            let wasWaiting = rows[idx].isWaiting
            let before = rows[idx].draft
            rows[idx].draft = draft
            checkGuessChanged(on: idx, from: before, allowsFix: false)
            rows[idx].isPast = Self.isPast(draft, now: now, calendar: calendar)
            rows[idx].alreadyAdded = isAdded(draft, destination(ofRow: idx))
            if wasWaiting {
                rows[idx].ticked = !rows[idx].isPast && !rows[idx].alreadyAdded && !startsUnticked[idx]
            } else if rows[idx].isPast || rows[idx].alreadyAdded {
                rows[idx].ticked = false  // re-answered: a row you unticked stays unticked
            }
            filledBy[idx] = q.kind
        }
        questions[i].answered = true
        questions[i].answer = answer
        questions[i].problem = nil
        questions[i].text = Self.text(of: answer, calendar: calendar)
        questions[i].summary = summary(of: answer, prompt: q.prompt)
        return true
    }

    /// Which question filled each row in (a row typed over since isn't moved by re-answering).
    private var filledBy: [Int: PageQuestion] = [:]

    private func summary(of answer: PageAnswer, prompt: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "EEE MMM d"
        switch answer {
        case .year(let y): return "Year: \(y)"
        case .from(let d): return "Relative dates count from: " + f.string(from: d)
        case .termStart(let d):
            if prompt.hasPrefix("Classes") { return "Classes start: " + f.string(from: d) }
            let monday = PageAnswers.monday(of: d, calendar: calendar)
            return "Week 1: \(f.string(from: monday)) – \(f.string(from: calendar.date(byAdding: .day, value: 6, to: monday)!))"
        }
    }

    /// How an answer reads in the box: "2027", "Tue Jan 5 2027".
    static func text(of answer: PageAnswer, calendar: Calendar) -> String {
        switch answer {
        case .year(let y): return String(y)
        case .termStart(let d), .from(let d):
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = calendar.timeZone
            f.dateFormat = "EEE MMM d yyyy"
            return f.string(from: d)
        }
    }
    private static let yearPattern = Patterns.regex(#"\b(?:20)?\d{2}\b"#)

    private mutating func move(_ by: Int) {
        presentedGuessRow = nil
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
