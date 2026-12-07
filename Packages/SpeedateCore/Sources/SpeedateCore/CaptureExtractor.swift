import Foundation
import NaturalLanguage

/// One line of text read from a screenshot, and where it sits (points, origin at the top left).
public struct OCRLine: Codable, Equatable, Sendable {
    public var text: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(text: String, x: Double, y: Double, width: Double, height: Double) {
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    var maxY: Double { y + height }
}

/// "When the text was written": the time relative dates are read against.
public struct ReferenceTime: Equatable, Sendable {
    public var date: Date
    /// What it was read from, e.g. "Yesterday 9:41 PM" or "Posted Nov 28".
    public var source: String
    /// false for a date with no time ("Posted Nov 28"), so it isn't shown as "12:00 PM".
    public var hasTime: Bool = true
}

public struct CapturedEvent: Equatable, Sendable {
    public var draft: EventDraft
    /// Already over (shown unticked in the checklist).
    public var isPast: Bool
    /// nil = read relative to the time of the capture.
    public var reference: ReferenceTime?
    /// Shown unticked in the checklist even though it's upcoming: a schedule line with days but no time.
    public var startsUnticked = false
    /// Read from "Tomorrow's consult" (a day with 's): a mention, dropped beside a timed event of that name that day.
    var possessiveDay = false
    /// What the date rested on (decides sure / guess / unknown once the whole page is read).
    var basis: DayBasis = .written
    /// The date words as read ("Mon 4pm"): a waiting row still shows them.
    var said: String?
    /// "due before class": takes the class start once the whole page is read (else stays an all-day guess).
    var beforeClass = false
    var writtenTime: String?
    /// Blocked until a page question is answered or a date is typed: the date itself isn't known.
    public var isUnknown: Bool { draft.pending != nil }
}

public struct CaptureResult: Sendable {
    /// Every event found, in reading order (top to bottom).
    public var events: [CapturedEvent]
    /// The first upcoming event in reading order; a past one only if nothing is upcoming.
    public var bestIndex: Int?
    /// Any text at all was read.
    public var hasText: Bool
    /// When text was read but no date: a draft with a guessed title and all the text in notes.
    public var undated: EventDraft?
    /// Asked once at the top of the checklist (in this order); answering fills in every row waiting for it.
    public var questions: [PageQuestion] = []
    /// What each question's answer box starts with, when the page offers something reasonable. Still needs Enter.
    public var suggestions: [PageQuestion: PageAnswer] = [:]

    public var best: CapturedEvent? { bestIndex.map { events[$0] } }

    /// The list after answering a page question: the waiting rows get their dates (and are past or not).
    public func answering(_ answer: PageAnswer, now: Date, calendar: Calendar) -> CaptureResult {
        var out = self
        let filled = PageAnswers.apply(answer, to: events.map(\.draft), calendar: calendar)
        for i in out.events.indices where out.events[i].draft != filled[i] {
            out.events[i].draft = filled[i]
            out.events[i].isPast = CaptureExtractor.isPast(filled[i], now: now, calendar: calendar)
        }
        out.questions = Array(Set(out.events.compactMap { $0.draft.pending?.question })).sorted { $0.rawValue > $1.rawValue }
        out.suggestions = out.suggestions.filter { out.questions.contains($0.key) }
        out.bestIndex = out.events.firstIndex { !$0.isPast && !$0.isUnknown } ?? (out.events.isEmpty ? nil : 0)
        return out
    }
}

/// Turns the lines read from a screenshot into events, with the spec's rules (no AI):
/// rows → blocks, sent/posted times as the reference date, one event per date, then title, place and notes.
public final class CaptureExtractor: @unchecked Sendable {  // only constants after init: safe to share between threads
    private let finder: DateFinder
    private let parser: QuickAddParser

    public init(finder: DateFinder = DateFinder(screenText: true)) {
        self.finder = finder
        parser = QuickAddParser(finder: finder)
    }

    public func extract(_ lines: [OCRLine], now: Date = Date(), calendar: Calendar = .current) -> CaptureResult {
        var lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let captured = lines
        // A site's side menu ("Dashboard", "Courses", "Calendar", "Inbox" stacked in one column, left of everything
        // else): not the page's text (it stays in the notes).
        let menu = lines.filter { Self.menuWord.matches(in: $0.text.trimmingCharacters(in: .whitespaces)) }
        let menuColumn = menu.filter { l in
            let column = menu.filter { abs($0.x - l.x) < 12 }  // left edges wobble a few points
            return Set(column.map { $0.text.lowercased().trimmingCharacters(in: .whitespaces) }).count >= 3
                && !lines.contains { o in !column.contains(o) && o.x < l.x + l.width + 20 }
        }
        lines.removeAll { l in menuColumn.contains(l) }
        guard !lines.isEmpty else { return CaptureResult(events: [], bestIndex: nil, hasText: false, undated: nil) }

        let rows = Self.rows(from: lines)
        let typicalHeight = Self.median(rows.map(\.height))
        // Everything captured, top to bottom (blank line at each gap): it all goes into notes, so nothing is lost.
        var allText = ""
        let noteRows = menuColumn.isEmpty ? rows : Self.rows(from: captured)
        for (i, row) in noteRows.enumerated() {
            if i > 0 { allText += row.y - noteRows[i - 1].maxY > 0.75 * typicalHeight ? "\n\n" : "\n" }
            allText += row.text
        }

        // Walk top to bottom: standalone timestamps ("Yesterday 9:41 PM", "Sent: …") separate blocks and set
        // the reference for what follows; other rows are grouped into blocks by the gaps between them.
        var blocks: [Block] = []
        var term = Term()
        // "Classes begin … / Last day of instruction …" only frame a schedule: without one they're ordinary dates.
        let hasSchedule = rows.contains { row in
            let text = Shorthand.expand(Self.expandDayLetters(row.text))
            if RepeatFinder.find(in: text) != nil { return true }
            // Only a labelled class line ("Office hours: Tue 4–4:50pm, Thu 1–2pm"), not a sentence in an email.
            guard let m = Self.lineLabel.firstMatch(in: text), Self.scheduleWord.matches(in: text.substring(m.range(at: 1))),
                  Self.weekdayWord.matches(in: text) else { return false }
            return finder.find(in: text, now: now, calendar: calendar).contains { $0.hasTime }
        }
        // "Friday of week 3", "Week 5 Wed": the page counts weeks, so "Classes begin …" says when week 1 is.
        let hasWeekNumbers = rows.contains { row in
            finder.find(in: Shorthand.expand(row.text), now: now, calendar: calendar).contains {
                if case .weekNumber = $0.basis { return true } else { return false }
            }
        }
        var allTimestamps: [ReferenceTime] = []
        var lastTimestamp: ReferenceTime?
        var current: Block?
        // A weekly topic table (Date | Topic | Due) under a sentence giving the meeting and due times: its own events.
        let topic = topicTable(rows: rows, allText: allText, now: now, calendar: calendar)
        for row in rows {
            if topic.skip.contains(row.y) { continue }
            if let stamp = standaloneTimestamp(row.text, now: now, calendar: calendar) {
                if let c = current { blocks.append(c); current = nil }
                lastTimestamp = stamp
                allTimestamps.append(stamp)
                continue
            }
            var row = row
            let readable = Self.dropSeconds(row.text)  // "9:12:05 AM" → "9:12 AM"
            let inline = inlineTimestamps(in: readable, now: now, calendar: calendar, schedule: hasSchedule)
            row.clean = readable.blanking(inline.ranges)
            allTimestamps += inline.stamps
            // "Classes begin Jan 5 · Last day of instruction Mar 13": the schedule's first and last day, not events.
            // Without a class on the page, "Classes begin …" stays a date, but a term range ("Winter quarter • Jan 4–Mar 12")
            // still isn't two events.
            var written = termDates(in: row.clean, now: now, calendar: calendar, keywords: hasSchedule || hasWeekNumbers)
            if !written.ranges.isEmpty { term.line = true }
            if !hasSchedule && !hasWeekNumbers { written.start = nil; written.end = nil }
            written.ranges += legendAndWindows(in: row.clean, now: now, calendar: calendar)
            // "02/22/2027 (Monday of 8th week)": week 8 starts that Monday, so week 1 is 7 weeks earlier (owner 2026-12-06).
            // The phrase restates its date, so it's never an event of its own.
            // Read on the line before notes like "Check back on …" are blanked (same length, so the range fits row.clean).
            if let anchor = weekAnchor(in: readable, now: now, calendar: calendar) {
                written.ranges.append(anchor.range)
                if term.start == nil, hasSchedule || hasWeekNumbers { term.start = anchor.weekOne }
            }
            row.clean = Self.expandDayLetters(row.clean.blanking(written.ranges))
            // "Holiday: Jan 18", "No class Wed Feb 17": skipped days for the classes, not events.
            if let skips = skipDays(in: row.clean, schedule: hasSchedule, now: now, calendar: calendar) {
                term.skips += skips
                row.clean = row.clean.blanking([NSRange(location: 0, length: (row.clean as NSString).length)])
            }
            term.start = term.start ?? written.start
            term.end = term.end ?? written.end

            if var c = current, let prev = c.rows.last,
               row.y - prev.maxY <= 0.75 * typicalHeight,  // close enough to belong together
               !(row.isTable && prev.isTable) {          // table rows are each their own block
                c.rows.append(row)
                if let s = inline.stamps.last { c.reference = s }
                current = c
            } else {
                if let c = current { blocks.append(c) }
                current = Block(rows: [row], reference: inline.stamps.last ?? lastTimestamp)
            }
        }
        if let c = current { blocks.append(c) }

        // A one-line block with no date, in larger text than the block below it, is that block's heading.
        for i in blocks.indices.dropFirst() {
            let above = blocks[i - 1]
            guard above.rows.count == 1, let row = above.rows.first, !row.isTable,
                  finder.find(in: row.clean).isEmpty,
                  row.size >= 1.35 * Self.median(blocks[i].rows.map(\.size)) else { continue }
            blocks[i].heading = row
            // A slogan ("Make something that moves.") under a bigger name ("The Paper Orbit Society"): the name is the heading.
            if row.clean.trimmingCharacters(in: .whitespaces).last.map({ ".!".contains($0) }) == true, i >= 2,
               let name = blocks[i - 2].rows.last, name.size >= (blocks[i - 2].rows.map(\.size).max() ?? 0), !name.isTable, name.size > row.size,
               finder.find(in: name.clean).isEmpty, !name.clean.trimmingCharacters(in: .whitespaces).hasSuffix(".") {
                blocks[i].heading = name
            }
        }

        // A list is one event per line, each with its own title and date, so a date never takes the next line's time:
        // every line has its own day, and either every line has its own time or none does
        // ("Midterm 1: 9:00 am – 9:50 am Wednesday, October 21" / "Final exam: 3:00 pm – 6:00 pm Tuesday, December 8").
        // Anything else (a flyer's "Friday, December 4" above "7–10 PM", a paragraph that wraps) joins across lines.
        // A list can sit inside a bigger block (a heading above, a paragraph below): only its run of dated lines splits.
        blocks = blocks.flatMap { block -> [Block] in
            guard block.rows.count >= 2 else { return [block] }
            let found = block.rows.map { finder.find(in: Shorthand.expand($0.clean), now: now, calendar: calendar) }
            let hasDay = found.map { $0.contains(where: \.hasDay) }
            if let items = Self.repeatingItems(block.rows, hasDay: hasDay) {
                let isList = block.rows.indices.allSatisfy { !hasDay[$0] || !Self.isSentence(block.rows[$0].clean) }
                return items.map { Block(rows: Array(block.rows[$0]), reference: block.reference, heading: block.heading,
                                         isListItem: isList, listHeading: block.heading?.clean) }
            }
            let timed = found.map { $0.contains(where: \.hasTime) }
            let clockTimed = found.map { $0.contains(where: \.hasClockTime) }
            var out: [Block] = []
            var pending: [Row] = []  // lines that aren't part of a list stay together
            func flush() {
                if !pending.isEmpty { out.append(Block(rows: pending, reference: block.reference, heading: block.heading)) }
                pending = []
            }
            var i = 0
            while i < block.rows.count {
                var j = i
                while j < block.rows.count, hasDay[j] { j += 1 }
                let run = i..<j
                // A meal-time default ("dinner tomorrow") doesn't join otherwise untimed rows to their neighbours.
                let consistent = run.allSatisfy { timed[$0] } || !run.contains { timed[$0] } || !run.contains { clockTimed[$0] }
                if run.count >= 2 && consistent {
                    // The list's heading: a heading-like line just above it ("Exact times and rules of exams"), or a big one.
                    let above = pending.last.flatMap { Self.isHeadingLike($0.clean) ? $0.clean : nil } ?? block.heading?.clean
                    flush()
                    // Lines that are sentences ("can we do Friday at 6?") are a conversation, not a list: they keep everything.
                    let isList = !run.contains { Self.isSentence(block.rows[$0].clean) }
                    out += run.map { Block(rows: [block.rows[$0]], reference: block.reference, heading: block.heading,
                                           isListItem: isList, listHeading: above) }
                    i = j
                } else {
                    pending.append(contentsOf: block.rows[i..<max(j, i + 1)])
                    i = max(j, i + 1)
                }
            }
            flush()
            return out
        }

        // Items separated by gaps that all look alike ("title / Due Date: …" pairs, each its own block) are a list too.
        var k = 0
        while k < blocks.count {
            guard let shape = itemShape(blocks[k], now: now, calendar: calendar) else { k += 1; continue }
            var e = k + 1
            while e < blocks.count, itemShape(blocks[e], now: now, calendar: calendar) == shape { e += 1 }
            if e - k >= 2 {
                let above = k > 0 && blocks[k - 1].rows.count == 1 && Self.isHeadingLike(blocks[k - 1].rows[0].clean)
                    && !blocks[k - 1].isListItem ? blocks[k - 1].rows[0].clean : nil
                for b in k..<e {
                    blocks[b].isListItem = true
                    blocks[b].listHeading = blocks[k].heading?.clean ?? above
                }
            }
            k = max(e, k + 1)
        }

        // What a vague title ("The first", "It") falls back to: the nearest heading above, else the email's subject.
        func subject(in block: Block) -> String? {
            block.rows.lazy.compactMap { row -> String? in
                guard let m = Self.subjectLine.firstMatch(in: row.text) else { return nil }
                let value = Self.replyPrefix.stringByReplacingMatches(in: row.text.substring(m.range(at: 1)), range: NSRange(location: 0, length: (row.text.substring(m.range(at: 1)) as NSString).length), withTemplate: "")
                    .trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : value
            }.first
        }
        // In reading order: the last big heading and the last email subject seen so far.
        var lastHeading: String?
        var lastSubject: String?
        for i in blocks.indices {
            if let s = subject(in: blocks[i]) { lastSubject = s; lastHeading = nil }
            if let h = blocks[i].heading?.clean { lastHeading = h }
            blocks[i].subject = lastSubject
            blocks[i].context = lastHeading ?? lastSubject ?? blocks[i].listHeading
        }

        // A block with no timestamp above it uses the latest one in the capture, if any.
        let latest = allTimestamps.max { $0.date < $1.date }
        for i in blocks.indices where blocks[i].reference == nil { blocks[i].reference = latest }

        var events: [CapturedEvent] = []
        var listText: [String?] = []
        for block in blocks {
            for event in self.events(in: block, allRows: blocks.flatMap(\.rows), allText: allText, term: term, now: now, calendar: calendar)
            where !events.contains(where: { $0.draft.start == event.draft.start && $0.draft.title == event.draft.title }) {
                events.append(event)
                // The list's heading: a big heading, else the email's subject, else a heading-like line just above the list.
                let heading = block.heading?.clean ?? block.subject ?? block.listHeading
                listText.append(block.isListItem ? ([heading].compactMap { $0 } + [block.originalText]).joined(separator: "\n") : nil)
            }
        }
        for event in topic.events { events.append(event); listText.append(nil) }
        // "Tomorrow's consult" (a mail window's title) and "Our consult is tomorrow, 3–3:30 PM": one event, the timed one.
        func words(_ t: String) -> Set<String> {
            Set(t.lowercased().replacingOccurrences(of: "'s", with: "").split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 4 })
        }
        let keep = events.indices.filter { i in
            let e = events[i].draft
            guard events[i].possessiveDay, e.isAllDay, !e.isDeadline, e.repeats == nil, let day = e.start else { return true }
            return !events.contains { o in
                !o.draft.isAllDay && !o.draft.isDeadline && o.draft.start.map { calendar.isDate($0, inSameDayAs: day) } == true
                    && !words(o.draft.title).isDisjoint(with: words(e.title))
            }
        }
        if keep.count < events.count {
            events = keep.map { events[$0] }
            listText = keep.map { listText[$0] }
        }
        // Holidays and "no class" days come off each repeating class they fall on.
        if !term.skips.isEmpty {
            for i in events.indices {
                guard var r = events[i].draft.repeats else { continue }
                // Every skip that applies to this kind of class is kept, also days that aren't class days yet: typing new
                // days or a new start on the row brings them into play (the Repeats line shows only the active ones).
                let days = Set(term.skips.filter { Self.skipApplies($0.kind, to: events[i].draft.title) }.map(\.day)).sorted()
                if !days.isEmpty {
                    r.skips = days
                    events[i].draft.repeats = r
                }
            }
        }
        // A list item keeps only the list's heading (or the email subject) and its own lines, not the whole list.
        // Everything else (one event, an email, a chat, paragraphs) keeps all that was captured, so nothing is lost.
        if events.count > 1 {
            for i in events.indices {
                if let own = listText[i] { events[i].draft.notes = Self.notes(own, now: now, reference: events[i].reference) }
            }
        }

        // A converted time keeps its original wording (after list items took their own notes).
        for i in events.indices where events[i].writtenTime != nil { events[i].draft.noteWrittenTime(events[i].writtenTime) }
        atClassStart(&events, now: now, calendar: calendar)
        settleDates(&events, term: term, allText: allText, now: now, calendar: calendar)
        let questions = Array(Set(events.compactMap { $0.draft.pending?.question })).sorted { $0.rawValue > $1.rawValue }
        let suggestions = suggest(for: questions, events: events, term: term, allText: allText, now: now, calendar: calendar)

        let best = events.firstIndex { !$0.isPast && !$0.isUnknown } ?? (events.isEmpty ? nil : 0)
        var undated: EventDraft?
        if events.isEmpty {
            var d = EventDraft()
            let first = blocks.first
            if let first, let title = titleCandidates(block: first, sentence: first.text, blanked: first.text).first {
                d.title = title.text
                d.titleConfidence = .guess
            }
            d.notes = Self.notes(allText, now: now, reference: nil)
            undated = d
        }
        return CaptureResult(events: events, bestIndex: best, hasText: true, undated: undated, questions: questions,
                             suggestions: suggestions)
    }

    /// What the answer boxes start with (owner 2026-12-06): only a pre-fill, the rows wait until it's confirmed.
    /// Year: a year the page names, else the one that puts the first waiting date nearest today. Week 1 / classes start:
    /// the term line, else the earliest dated row that isn't an exam or a deadline (those come late in a term).
    func suggest(for questions: [PageQuestion], events: [CapturedEvent], term: Term, allText: String, now: Date,
                 calendar: Calendar) -> [PageQuestion: PageAnswer] {
        var out: [PageQuestion: PageAnswer] = [:]
        if questions.contains(.from) {
            out[.from] = .from(calendar.startOfDay(for: now))
        }
        if questions.contains(.year) {
            if let y = Self.termYears(in: allText).first {
                out[.year] = .year(y)
            } else if let first = events.lazy.compactMap({ e -> (Int, Int)? in
                if case .year(let m, let d)? = e.draft.pending?.need { return (m, d) } else { return nil }
            }).first {
                let thisYear = calendar.component(.year, from: now)
                let best = [thisYear - 1, thisYear, thisYear + 1].min { a, b in
                    func gap(_ y: Int) -> Double {
                        calendar.date(from: DateComponents(year: y, month: first.0, day: first.1)).map { abs($0.timeIntervalSince(now)) } ?? .infinity
                    }
                    return gap(a) < gap(b)
                }
                if let best { out[.year] = .year(best) }
            }
        }
        if questions.contains(.termStart) {
            if let start = term.start {
                out[.termStart] = .termStart(start)
            } else if let earliest = events.filter({ e in
                // Only a written date: a row with just a time ("12–1:50 PM") or "tomorrow" sits on today, not on the page.
                e.draft.pending == nil && e.draft.repeats == nil && !e.draft.isDeadline && !Self.lateInTerm.matches(in: e.draft.title)
                    && e.basis != .timeOnly && e.basis != .relative
            }).compactMap(\.draft.start).min() {
                out[.termStart] = .termStart(calendar.startOfDay(for: earliest))
            }
        }
        return out
    }
    /// A course's weekly row (review 2026-12-06): a course code ("CS 101", "PHYS 2B"), a numbered section ("Dis 2", "LEC 1",
    /// "Lab 2C") or "Lecture"; not a flyer's "yoga class", "book discussion" or "robotics lab".
    static func isCourseRow(_ title: String) -> Bool {
        courseCodeInTitle.matches(in: title) || numberedSection.matches(in: title) || lectureWord.matches(in: title)
    }
    private static let courseCodeInTitle = try! NSRegularExpression(pattern: #"\b[A-Z]{2,6}\s?\d{1,3}[A-Z]{0,2}\b"#)
    private static let numberedSection = Patterns.regex(#"\b(?:lec(?:ture)?|dis(?:cussion)?|lab|sem(?:inar)?|sec(?:tion)?|rec(?:itation)?|tut(?:orial)?|studio)\.?\s*\d{1,3}[a-z]?\b"#)
    private static let lectureWord = Patterns.regex(#"\blec(?:ture)?s?\b"#)
    private static let lateInTerm = Patterns.regex(#"\b(?:exam|midterm|final|quiz|test)s?\b"#)

    // MARK: Sure, guess or unknown (owner 2026-12-05)

    /// Captures never guess the date itself on a list or syllabus (4+ events): with no timestamp, no term line and no
    /// year on the page, which week or which year is unknown (the row waits for a page question or a typed date).
    /// Small captures guess the coming weekday and the next time a yearless date comes around; a timestamp makes both
    /// sure. Week numbers always need week 1's start (the term line's, else asked).
    /// "due before class" / "at the start of lecture" (accuracy step 2): the deadline is that day's class start, when a
    /// class on the page meets that weekday with a time (the same course first). Otherwise it stays all day, a guess.
    func atClassStart(_ events: inout [CapturedEvent], now: Date, calendar: Calendar) {
        let classes = events.filter { e in
            guard let r = e.draft.repeats, !e.draft.isAllDay, e.draft.start != nil, !e.draft.isDeadline else { return false }
            return !r.weekdays.isEmpty
        }
        guard !classes.isEmpty else { return }
        for i in events.indices where events[i].beforeClass {
            guard let day = events[i].draft.end ?? events[i].draft.start else { continue }
            let weekday = calendar.component(.weekday, from: day)
            // Only classes that meet that day: not before they start, not after they end, not on a skipped day
            // ("no class", holidays). Review 2026-12-06.
            let meeting = classes.filter { c in
                let r = c.draft.repeats!
                guard r.weekdays.contains(weekday), let first = c.draft.start else { return false }
                if calendar.startOfDay(for: day) < calendar.startOfDay(for: first) { return false }
                if let until = r.until, calendar.startOfDay(for: day) > calendar.startOfDay(for: until) { return false }
                return !r.skipped.contains { calendar.isDate($0, inSameDayAs: day) }
            }
            let course = Self.courseCode.firstMatch(in: events[i].draft.title).map { events[i].draft.title.substring($0.range) }
            guard let pick = meeting.first(where: { c in course.map { c.draft.title.hasPrefix($0) } ?? false })
                    ?? meeting.min(by: { calendar.component(.hour, from: $0.draft.start!) < calendar.component(.hour, from: $1.draft.start!) }),
                  let start = pick.draft.start else { continue }
            let t = calendar.dateComponents([.hour, .minute], from: start)
            guard let due = calendar.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: calendar.startOfDay(for: day)) else { continue }
            events[i].draft.isAllDay = false
            events[i].draft.end = due
            events[i].draft.start = due.addingTimeInterval(-QuickAddParser.deadlineLength)
            events[i].draft.dateConfidence = .confident
            events[i].draft.classTimeMissing = false
            events[i].draft.amPMGuessed = pick.draft.amPMGuessed
            events[i].isPast = due < now
        }
    }

    func settleDates(_ events: inout [CapturedEvent], term: Term, allText: String, now: Date, calendar: Calendar) {
        // A list or syllabus: 4+ events with a day (times alone, like a chat's message times, don't count).
        let isList = events.filter { $0.basis != .timeOnly }.count >= 4
        // The page's own sure dates tell the year first ("Thu 29-Oct" whose weekday fits 2026, "Mar 19 2027"); else a
        // year the page names, if it names only one ("Fall 2026").
        let sureDate = events.lazy.compactMap { e -> (year: Int, month: Int)? in
            switch e.basis {
            case .withYear(let y, let m): return (y, m)
            case .noYear(let m, _, true): return e.draft.start.map { (calendar.component(.year, from: $0), m) }
            default: return nil
            }
        }.first
        let years = Self.termYears(in: allText)
        let pageYear = sureDate?.year ?? (Set(years).count == 1 ? years.first : nil)
        let anchorMonth = sureDate?.month ?? events.lazy.compactMap { e -> Int? in
            if case .noYear(let m, _, _) = e.basis { return m } else { return nil }
        }.first
        // A capture with class sections (Lec, Dis, Lab…): all its weekly rows run on the term, office hours too.
        let classPage = events.contains { $0.draft.repeats != nil && Self.isCourseRow($0.draft.title) }
        for i in events.indices {
            var d = events[i].draft
            let stamped = events[i].reference != nil
            // Weekly classes: which week they start is the date itself, so a list asks, and so does a small capture
            // when the row is a class section (owner 2026-12-06); a flyer's "every Tuesday" still guesses.
            if let r = d.repeats, r.startConfidence == .guess, isList || classPage, !stamped, term.start == nil {
                d.pending = PendingDate(.classesStart, from: d, calendar: calendar)
                d.dateConfidence = .unknown
            } else {
                switch events[i].basis {
                case .weekNumber(let n, let w):
                    d.pending = PendingDate(.week(n, weekday: w), from: d, calendar: calendar)
                    d.dateConfidence = .unknown
                    if let start = term.start { d = PageAnswers.apply(.termStart(start), to: [d], calendar: calendar)[0] }
                case .noYear(let m, let day, let fits):
                    if fits || stamped || term.line { break }
                    if let y = pageYear {
                        d.pending = PendingDate(.year(month: m, day: day), from: d, calendar: calendar)
                        let year = y + ((anchorMonth.map { m < $0 - 3 } ?? false) ? 1 : 0)
                        d = PageAnswers.apply(.year(year), to: [d], calendar: calendar)[0]
                    } else if isList {
                        d.pending = PendingDate(.year(month: m, day: day), from: d, calendar: calendar)
                        d.dateConfidence = .unknown
                    } else if d.dateConfidence == .confident {
                        d.dateConfidence = .guess  // small capture: the next time it comes around, in italic
                    }
                case .relative:
                    if !stamped && isList && !term.line && d.repeats == nil {
                        let kind = DateFinder.findDays(in: events[i].said ?? "").first?.kind
                        let need: PendingDate.Need
                        switch kind {
                        case .relative(let days)?, .offset(let days)?: need = .relative(days: days)
                        case .tomorrow?: need = .relative(days: 1)
                        case .nextWeek?: need = .nextWeek
                        default: need = .date
                        }
                        // Keep the start's offset from the day words, including deadlines that start the day before.
                        // Resolve against the original clock here so an after-midnight "tomorrow" placeholder doesn't
                        // carry that clock's interpretation into the owner's calendar-day answer.
                        let statedDay = kind.flatMap { finder.resolve($0, time: nil, now: now, calendar: calendar)?.0 }
                        d.pending = PendingDate(need, from: d, calendar: calendar, statedDay: statedDay)
                        d.pending?.said = events[i].said
                        d.dateConfidence = .unknown
                    }
                case .written, .withYear, .timeOnly:
                    break
                }
            }
            if d != events[i].draft {
                events[i].draft = d
                events[i].isPast = d.pending == nil && Self.isPast(d, now: now, calendar: calendar)
            }
        }
    }

    /// Years the page names next to a term word ("Fall 2026", "Winter quarter 2027", "2026 Spring"), in reading order.
    /// A bare number isn't a year: rooms ("Boelter 2044"), phone numbers, footers ("© 2025") and editions aren't.
    static func termYears(in text: String) -> [Int] {
        termYear.allMatches(in: text).compactMap { m in
            [1, 2].lazy.compactMap { i in m.range(at: i).location == NSNotFound ? nil : Int(text.substring(m.range(at: i))) }.first
        }
    }
    private static let termYear = Patterns.regex(#"\b(?:fall|winter|spring|summer|autumn)(?:\s+(?:quarter|semester|term|session))?\s*[,'’]?\s*(20\d{2})\b|\b(20\d{2})\s+(?:fall|winter|spring|summer|autumn)\b"#)

    // MARK: Rows and blocks

    /// A list of items that each take the same few lines, one of them dated: "title / Due Date: …" or
    /// "title / Date: … / Location: …", repeated. The dated lines start alike ("Due Date:", "Due"), are evenly spaced,
    /// and the lines between them have no date. Returns each item's lines (lines around the list stay with the nearest item).
    static func repeatingItems(_ rows: [Row], hasDay: [Bool]) -> [Range<Int>]? {
        let dated = rows.indices.filter { hasDay[$0] }
        guard dated.count >= 2 else { return nil }
        let period = dated[1] - dated[0]
        guard (2...4).contains(period), zip(dated, dated.dropFirst()).allSatisfy({ $1 - $0 == period }) else { return nil }
        func firstWord(_ r: Row) -> String {
            r.clean.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map { $0.lowercased() } ?? ""
        }
        let words = Set(dated.map { firstWord(rows[$0]) })
        guard words.count == 1, words.first?.isEmpty == false else { return nil }
        let start = max(0, dated[0] - (period - 1))
        var items: [Range<Int>] = dated.indices.map { k in (start + k * period)..<min(rows.count, start + (k + 1) * period) }
        items[0] = 0..<items[0].upperBound
        items[items.count - 1] = items[items.count - 1].lowerBound..<rows.count
        return items
    }

    /// The shape of a list item made of a few lines with one dated line ("title / Due Date: …"): equal shapes in a row
    /// are a list. nil for anything else.
    struct ItemShape: Equatable { var lines: Int; var datedLine: Int; var firstWord: String }
    func itemShape(_ block: Block, now: Date, calendar: Calendar) -> ItemShape? {
        guard (2...4).contains(block.rows.count), !block.isListItem else { return nil }
        let dated = block.rows.indices.filter { finder.find(in: Shorthand.expand(block.rows[$0].clean), now: now, calendar: calendar).contains(where: \.hasDay) }
        guard dated.count == 1, let d = dated.first, !Self.isSentence(block.rows[d].clean) else { return nil }
        let word = block.rows[d].clean.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map { $0.lowercased() } ?? ""
        return word.isEmpty ? nil : ItemShape(lines: block.rows.count, datedLine: d, firstWord: word)
    }

    /// The first cell of a table row, when it names the row: letters, no date or time, not a label ("Due Date:").
    func rowNameCell(_ row: Row, now: Date, calendar: Calendar) -> String? {
        guard row.isTable, let first = row.cells.first?.text.trimmingCharacters(in: .whitespaces),
              first.contains(where: \.isLetter), !Self.isLabel(first),
              finder.find(in: Shorthand.expand(first), now: now, calendar: calendar).isEmpty else { return nil }
        // Only when the other cells are just the date, time and place: with another text cell ("Week 9 | Tue Nov 24 |
        // Midterm 2 | MS 4120") the first column is a label like "Week 9" and the usual rules pick the title.
        let others = row.cells.dropFirst().map { $0.text.trimmingCharacters(in: .whitespaces) }
        let hasOtherText = others.contains { cell in
            cell.contains(where: \.isLetter) && !Self.notAPlace.matches(in: cell) && !Self.allDayCell.matches(in: cell)
                && finder.find(in: Shorthand.expand(cell), now: now, calendar: calendar).isEmpty
                && LocationFinder.find(in: cell, afterDate: nil) == nil && LocationFinder.placeName(cell) == nil
        }
        return hasOtherText ? nil : cleanedTitle(first)
    }

    /// "Online", "TBA", "In class": where it happens isn't a place (and isn't part of the title).
    /// "Points 10", "Grade 4": a word and a number that aren't a room.
    static let dueWords = Patterns.regex(#"^\s*(?:due|submit|available|until|by)\b"#)
    static let notARoom = Patterns.regex(#"^(?:points?|pts|marks?|grade|score|questions?|attempts?|weight|version|v|week|unit|chapter|page|part)\b"#)
    static let notAPlace = Patterns.regex(#"^\s*(?:online|on\s*line|remote|virtual|tba|tbd|n/?a|canvas|gradescope|in\s+class)\s*\.?$"#)
    /// "All day • Pebble Garden": all-day, at the place after the dot.
    static let allDayCell = Patterns.regex(#"^\s*all[\s-]?day\b\s*(?:[•·|,–—-]\s*(.+))?$"#)

    /// A short line with no date that can head a list: "Exact times and rules of exams".
    static func isHeadingLike(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        return (2...100).contains(t.count) && t.contains(where: \.isLetter) && !t.hasSuffix(".") && !isLabel(t)
            && !greeting.matches(in: t) && !subjectLine.matches(in: t)
            && headingFinder.find(in: t).isEmpty
    }
    private static let headingFinder = DateFinder(screenText: true)

    /// "Hi all,", "Hello everyone", "Thanks,": never a heading.
    static let greeting = Patterns.regex(#"^\W*(?:hi|hey|hello|dear|greetings|thanks|thank\s+you|best|cheers|regards|sincerely)\b"#)
    static let replyPrefix = Patterns.regex(#"^\s*(?:(?:re|fwd?|aw|sv)\s*:\s*)+"#)
    /// A line that ends like a sentence ("… in Boelter 4532.", "can we do Friday at 6?"): prose, not a list item.
    static func isSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespaces).last else { return false }
        return ".?!".contains(last)
    }
    static let subjectLine = Patterns.regex(#"^\s*subject\s*:\s*(.+)$"#)
    /// Titles that say nothing on their own: "The first", "the second one", "It", "This".
    static let weakTitle = Patterns.regex(#"^(?:the\s+)?(?:first|second|third|fourth|fifth|last|next|other|former|latter|one|it|this|that|these|those|they|fyi)(?:\s+one)?$"#)
    /// "It is …", "This ends …": a sentence about something named elsewhere (not "It's Leo's recital").
    static let pronounStart = Patterns.regex(#"^\W*(?:it|this|that|these|those|they)\s+(?:is|are|was|were|will|ends|starts|begins|happens|meets|runs|goes|takes)\b"#)

    /// Field labels: their value is the date ("Due Date: Sat, Dec 12 9:00 AM"; "Due" makes it a deadline) or the place;
    /// the label itself is never a title.
    static let dateLabel = Patterns.regex(#"^\s*(?:(due)(?:\s+date)?|date|when|time|(deadline))\s*:\s*"#)
    static let placeLabel = Patterns.regex(#"^\s*(?:location|where|place)\s*:\s*"#)
    static func isLabel(_ text: String) -> Bool { dateLabel.matches(in: text) || placeLabel.matches(in: text) }

    struct Row {
        var cells: [OCRLine]
        var text: String
        var clean: String
        var y: Double
        var maxY: Double
        var height: Double
        var isTable: Bool { cells.count >= 2 }
        /// How big the text is: average character width. (Box heights vary too much with the letters in a line.)
        var size: Double {
            cells.map { $0.width / Double(max(1, $0.text.count)) }.max() ?? height
        }
    }

    struct Block {
        var rows: [Row]
        var reference: ReferenceTime?
        /// A big line just above the block, on its own, with no date (a flyer's title).
        var heading: Row?
        /// One item of a list ("title / Due Date: …" pairs, or lines that each have their own date): its notes hold
        /// only its own lines, and a heading above the list isn't its title.
        var isListItem = false
        /// The list's heading, if it has one ("Exact times and rules of exams"): it starts each item's notes.
        var listHeading: String?
        /// The nearest heading above, or the email's subject: the title when the block's own is vague ("The first").
        var context: String?
        /// The nearest email Subject above (without "Re:"/"Fwd:").
        var subject: String?
        /// Rows joined into one line of text, with timestamps removed (dates are found in this).
        var text: String { rows.map(\.clean).joined(separator: " \n ") }
        var originalText: String { rows.map(\.text).joined(separator: "\n") }
    }

    /// Lines at the same height (table cells, two columns) become one row, read left to right.
    static func rows(from lines: [OCRLine]) -> [Row] {
        var rows: [[OCRLine]] = []
        for line in lines.sorted(by: { $0.y < $1.y }) {
            let matching = rows.indices.filter { i in
                rows[i].contains { other in
                    let overlap = min(line.maxY, other.maxY) - max(line.y, other.y)
                    return overlap >= 0.5 * min(line.height, other.height)
                }
            }
            if let i = matching.first {
                rows[i].append(line)
                // A wrapped cell can start a group above the centred cells. A later cell may overlap both
                // groups: join all of them so the time and the section cannot remain in separate rows.
                for j in matching.dropFirst().reversed() {
                    rows[i].append(contentsOf: rows[j])
                    rows.remove(at: j)
                }
            } else {
                rows.append([line])
            }
        }
        // At web-table line spacing neither half of a wrapped cell may overlap half of the centred cells.
        // Two aligned, nearby lines straddling a table row still form one later-column cell in that row.
        var pair = 0
        while pair < rows.count {
            if rows[pair].count == 1 {
                let top = rows[pair][0]
                if let bottomIndex = rows.indices.first(where: { i in
                    guard i > pair, rows[i].count == 1 else { return false }
                    let bottom = rows[i][0]
                    let gap = bottom.y - top.maxY
                    return abs(bottom.x - top.x) < 8 && gap >= -4 && gap <= 0.5 * min(top.height, bottom.height)
                }) {
                    let bottom = rows[bottomIndex][0]
                    let centre = (top.y + bottom.maxY) / 2
                    if let table = rows.indices.first(where: { i in
                        rows[i].count >= 2 && top.x > (rows[i].map(\.x).min() ?? top.x)
                            && abs(Self.median(rows[i].map { $0.y + $0.height / 2 }) - centre) < 0.5 * min(top.height, bottom.height)
                            && [top, bottom].allSatisfy { part in
                                rows[i].contains { min($0.maxY, part.maxY) - max($0.y, part.y) > 2 }
                            }
                    }) {
                        rows[table] += [top, bottom]
                        rows.remove(at: bottomIndex)
                        rows.remove(at: pair)
                        continue
                    }
                }
            }
            pair += 1
        }
        // A table cell that wraps onto a line of its own ("Science Learning" over "Center 1020"): a one-line row
        // right next to a table row's cell at the same x joins that row (paragraph lines never join each other).
        var r = 0
        while r < rows.count {
            if rows[r].count == 1, let lone = rows.first.map({ _ in rows[r][0] }),
               let t = rows.indices.first(where: { t in
                   t != r && rows[t].count >= 2 && rows[t].contains { c in
                       // Next to a later column's cell (a Location cell wraps; a chat's name or an email's "From:" is the
                       // first cell, and the message under it is its own line), and reaching into the row.
                       c.x != rows[t].map(\.x).min() && abs(c.x - lone.x) < 8
                           && rows[t].contains { min($0.maxY, lone.maxY) - max($0.y, lone.y) > 2 }
                       // "CSE" / "M37C": a course cell's number on the line under its subject.
                       || abs(c.x - lone.x) < 8 && Self.courseSplit(c.text, lone.text) && lone.y >= c.maxY - 4 && lone.y - c.maxY < c.height
                   }
               }) {
                rows[t].append(lone)
                rows.remove(at: r)
                continue
            }
            r += 1
        }
        return rows.map { cells in
            var sorted: [OCRLine] = []
            // A cell that wraps onto a second line ("Engineering Hall" / "2100B") is one cell, read top to bottom.
            for cell in cells.sorted(by: { $0.x < $1.x }) {
                // Never the first column: a chat name or "From:" with its message tucked underneath stays two cells.
                if let i = sorted.firstIndex(where: { abs($0.x - cell.x) < 8 && (cell.y >= $0.maxY - 4 || cell.maxY <= $0.y + 4) }),
                   i > 0 || Self.courseSplit(sorted[i].text, cell.text) || Self.courseSplit(cell.text, sorted[i].text) {
                    let (top, bottom) = sorted[i].y <= cell.y ? (sorted[i], cell) : (cell, sorted[i])
                    sorted[i] = OCRLine(text: top.text.trimmingCharacters(in: .whitespaces) + " " + bottom.text.trimmingCharacters(in: .whitespaces),
                                        x: min(top.x, bottom.x), y: top.y, width: max(top.width, bottom.width), height: bottom.maxY - top.y)
                } else {
                    sorted.append(cell)
                }
            }
            let text = sorted.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: "   ")
            return Row(cells: sorted, text: text, clean: text, y: sorted.map(\.y).min()!, maxY: sorted.map(\.maxY).max()!,
                       height: sorted.map(\.height).max()!)
        }.sorted { $0.y < $1.y }
    }

    /// "Lecture • LEC 1", "LEC 1 · Lecture", "CSE M37C LEC 1 • Lecture": the section code goes when a word says what it is
    /// (owner 2026-12-04: "CSE 175 Lecture"; just "CSE 175 LEC 1" when there's no word).
    static func dropSectionCode(_ label: String) -> String {
        guard scheduleWordOnly.firstMatch(in: label) != nil else { return label }
        let kept = sectionCode.stringByReplacingMatches(in: label, range: NSRange(location: 0, length: (label as NSString).length), withTemplate: " ")
        let tidy = kept.replacingOccurrences(of: #"\s*[•·/|]\s*(?=[•·/|]|$)|^\s*[•·/|]\s*"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s*[•·/|]\s*"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return tidy.contains(where: \.isLetter) ? tidy : label
    }
    private static let sectionCode = Patterns.regex(#"\b(?:lec|dis|disc|lab|sec|sem|rec|tut|sect)\s*\d{1,3}[A-Z]?\b"#)
    private static let scheduleWordOnly = Patterns.regex(#"\b(?:lectures?|discussions?|labs?|laboratory|seminars?|sections?|recitations?|tutorials?|studio)\b"#)

    private static let menuWord = Patterns.regex(#"^(?:dashboard|courses|calendar|inbox|home|grades|files|account|groups|help|modules|assignments|announcements|settings|syllabus|discussions|pages|quizzes|commons)$"#)

    /// A course cell split over two lines: the subject ("CSE") over its number ("M37C", "22B", "47").
    static func courseSplit(_ top: String, _ bottom: String) -> Bool {
        courseSubject.matches(in: top.trimmingCharacters(in: .whitespaces)) && courseNumber.matches(in: bottom.trimmingCharacters(in: .whitespaces))
    }
    private static let courseSubject = Patterns.regex(#"^[A-Z]{2,6}(?:\s[A-Z]{2,6})?$"#, caseInsensitive: false)
    private static let courseNumber = Patterns.regex(#"^[A-Z]?\d{1,3}[A-Z]{0,2}$"#, caseInsensitive: false)

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 16 }
        let s = values.sorted()
        return s[s.count / 2]
    }

    // MARK: When the text was written

    private static let headerStamp = Patterns.regex(#"^\s*(?:sent|date|received)\s*:\s*(.+)$"#)
    private static let todayYesterday = Patterns.regex(#"\b(?:today|yesterday)\b"#)
    /// "Posted Nov 28", "updated on Dec 1": the date that follows is when it was written, not an event.
    private static let stampWords = Patterns.regex(#"\b(?:posted|published|updated|edited|sent)(?:\s+on)?\s*:?\s*"#)
    /// Distractors that are dropped without becoming a reference.
    /// Also a page's print date, a screenshot's own time and an assignment's opening ("Available from …"): not events.
    private static let ignoredStampWords = Patterns.regex(#"\b(?:last\s+modified|©|copyright|since|printed|screenshot\s+(?:captured|taken)|captured(?=\s*:)|(?:^|(?<=[.!?]\s))available\s+(?:from|after|starting))(?:\s+on)?\s*:?\s*"#)
    /// On a class schedule, "Check back on 02/22/2027 for final exam location" is a note, not an event.
    private static let checkBack = Patterns.regex(#"\bcheck\s+back(?:\s+on)?\s*:?\s*"#)
    /// "as of 11/30/2026 6:15 PM": when the page was made, only when that moment has passed ("as of Monday" ahead is a change).
    private static let asOfWords = Patterns.regex(#"\bas\s+of\s*:?\s*"#)
    /// "(Monday of 9th week)" right after a date: what that date is, not another one.
    private static let dateAside = Patterns.regex(#"^\s*\([^()]{1,40}\)"#)

    /// A row that is only a timestamp: a chat separator ("Yesterday 9:41 PM", "Mon 3:12 PM", "Sat Nov 28")
    /// or an email header ("Sent: Monday, November 23, 2026 3:02 PM").
    func standaloneTimestamp(_ text: String, now: Date, calendar: Calendar) -> ReferenceTime? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let m = Self.headerStamp.firstMatch(in: trimmed) {
            let rest = trimmed.substring(m.range(at: 1))
            guard let hit = finder.find(in: rest, now: now, calendar: calendar).first else { return nil }
            // "Date: Friday, December 11, 2026 10:00 AM" ahead of now is an event's field, not when an email was sent.
            if trimmed.lowercased().hasPrefix("date"), !hit.isRelative,
               hit.hasTime ? hit.start > now : hit.start > calendar.startOfDay(for: now) { return nil }
            // A header with its year ("Sent: Monday, February 1, 2027 at 9:12 AM") is taken as written.
            let hasYear = hit.ranges.contains { rest.substring($0).range(of: #"\b(?:19|20)\d\d\b"#, options: .regularExpression) != nil }
            return ReferenceTime(date: hasYear ? hit.start : pastTime(hit, now: now, calendar: calendar), source: trimmed, hasTime: hit.hasTime)
        }
        let hits = finder.find(in: trimmed, now: now, calendar: calendar)
        guard hits.count == 1, let hit = hits.first, hit.hasDay || Self.todayYesterday.matches(in: trimmed) else { return nil }
        // Nothing else on the row but the date and time.
        let leftover = trimmed.blanking(hit.ranges).replacingOccurrences(of: #"(?i)\b(?:at|on)\b|[\s,.:·•-]"#, with: "", options: .regularExpression)
        guard leftover.isEmpty else { return nil }

        let isStamp: Bool
        if Self.todayYesterday.matches(in: trimmed) {
            isStamp = true
        } else if !hit.isRelative {
            isStamp = hit.start < calendar.startOfDay(for: now)  // a date that has passed ("Sat Nov 28")
        } else if hit.hasTime {
            // "Mon 3:12 PM": chat times are exact minutes; an event says "Mon 3 PM" or "Mon 3:30".
            isStamp = calendar.component(.minute, from: hit.start) % 15 != 0
        } else {
            isStamp = false
        }
        guard isStamp else { return nil }
        return ReferenceTime(date: pastTime(hit, now: now, calendar: calendar), source: trimmed, hasTime: hit.hasTime)
    }

    /// "Posted Nov 28" inside a row: the dates to remove from the text, and the times they give.
    func inlineTimestamps(in text: String, now: Date, calendar: Calendar, schedule: Bool = false) -> (ranges: [NSRange], stamps: [ReferenceTime]) {
        var ranges: [NSRange] = []
        var stamps: [ReferenceTime] = []
        let hits = finder.find(in: text, now: now, calendar: calendar)
        let ignored = [(Self.ignoredStampWords, false)] + (schedule ? [(Self.checkBack, false)] : [])
        for (pattern, isReference) in [(Self.stampWords, true), (Self.asOfWords, true)] + ignored {
            for m in pattern.allMatches(in: text) {
                let end = NSMaxRange(m.range)
                guard let hit = hits.first(where: { h in
                    let start = h.ranges.map(\.location).min() ?? 0
                    return start >= end && start <= end + 2
                }) else { continue }
                if pattern === Self.asOfWords, hit.isRelative || hit.start > now { continue }
                ranges.append(m.range)
                ranges += hit.ranges
                let after = hit.ranges.map(NSMaxRange).max() ?? end
                if let aside = Self.dateAside.firstMatch(in: text, options: [], range: NSRange(location: after, length: (text as NSString).length - after)) {
                    ranges.append(aside.range)
                }
                if isReference {
                    let phrase = text.substring(NSRange(location: m.range.location,
                                                        length: (hit.ranges.map(NSMaxRange).max() ?? end) - m.range.location))
                    stamps.append(ReferenceTime(date: pastTime(hit, now: now, calendar: calendar), source: phrase, hasTime: hit.hasTime))
                }
            }
        }
        return (ranges, stamps)
    }

    /// A timestamp is never in the future: "Mon" means the last Monday, "Nov 28" the last Nov 28.
    /// A date with no time counts as midday (so the after-midnight "tmr" rule doesn't apply to it).
    private func pastTime(_ hit: DateHit, now: Date, calendar: Calendar) -> Date {
        var date = hit.start
        if !hit.hasTime, let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) { date = noon }
        var guardCount = 0
        while date > now.addingTimeInterval(60), guardCount < 5 {
            let step: Calendar.Component = date.timeIntervalSince(now) <= 7 * 86400 ? .weekOfYear : .year
            date = calendar.date(byAdding: step, value: -1, to: date) ?? date
            guardCount += 1
        }
        return date
    }

    // MARK: Events in a block

    /// A run of stacked items with no punctuation between them (owner 2026-12-06): each item is a line with its own date,
    /// plus any undated lines under it (its room: review 2026-12-06), and each item starts fresh (a capital or a number,
    /// the line before not ending in "and" / "," / "in" …). Each item is then read as its own sentence, so titles, places
    /// and "due" don't run across. A first line with no date is the heading. `named`: the dated line has words of its
    /// own ("Midterm Thu …"); one without ("Fri Dec 11 10am–2pm") keeps the heading's name. Nil otherwise.
    static func lineItems(_ hits: [DateHit], in text: String) -> [(range: NSRange, named: Bool)]? {
        let ns = text as NSString
        var lines: [NSRange] = []
        var location = 0
        for line in ns.components(separatedBy: "\n") {
            let length = (line as NSString).length
            lines.append(NSRange(location: location, length: length))
            location += length + 1
        }
        guard lines.count >= 2, hits.count >= 2 else { return nil }
        func line(of r: NSRange) -> Int? { lines.firstIndex { NSLocationInRange(r.location, $0) && NSMaxRange(r) <= NSMaxRange($0) } }
        let hitLines = hits.map { h in Set(h.ranges.map(line)) }
        guard hitLines.allSatisfy({ $0.count == 1 && $0.first! != nil }) else { return nil }
        let owners = hitLines.compactMap { $0.first! }
        guard Set(owners).count == hits.count else { return nil }
        // Lines with nothing left to read (a blanked term line, a lone "·") are skipped.
        let readable = lines.indices.filter { ns.substring(with: lines[$0]).contains { $0.isLetter || $0.isNumber } }
        guard let firstDated = readable.firstIndex(where: owners.contains), firstDated <= 1 else { return nil }
        // Items: a dated line and the undated lines under it.
        var groups: [[Int]] = []
        for i in readable[firstDated...] {
            if owners.contains(i) { groups.append([i]) } else { groups[groups.count - 1].append(i) }
        }
        func lineText(_ i: Int) -> String { ns.substring(with: lines[i]).trimmingCharacters(in: .whitespaces) }
        for (a, b) in zip(groups, groups.dropFirst()) {
            let next = lineText(b[0])
            guard let first = next.first, first.isUppercase || first.isNumber,
                  !Self.continuesOnNextLine.matches(in: lineText(a.last!)) else { return nil }
        }
        return groups.map { g in
            let range = NSUnionRange(lines[g.first!], lines[g.last!])
            let dated = lines[g[0]]
            let own = hits.filter { NSLocationInRange($0.ranges[0].location, dated) }.flatMap(\.ranges)
                .map { NSRange(location: $0.location - dated.location, length: $0.length) }
            let words = ns.substring(with: dated).blanking(own)
            return (range, words.contains { $0.isLetter })
        }
    }
    private static let continuesOnNextLine = Patterns.regex(#"(?:[,;:–—-]|\b(?:and|or|to|from|the|a|an|at|in|on|by|of|for|with|until|through))\s*$"#)

    private func events(in block: Block, allRows: [Row], allText: String, term: Term, now: Date, calendar: Calendar) -> [CapturedEvent] {
        let reference = block.reference
        let readAt = reference?.date ?? now
        let text = Shorthand.expand(block.text)
        let hits = finder.find(in: text, now: readAt, calendar: calendar)
        let allDateRanges = hits.flatMap(\.ranges)
        // A date's own full stop stays ("at 11:59 PM. Upload the …"), so a place can't run across into the next sentence.
        let blanked = text.blanking(allDateRanges.map { r in
            r.length > 1 && (text as NSString).character(at: NSMaxRange(r) - 1) == 46 ? NSRange(location: r.location, length: r.length - 1) : r
        })

        let itemLines = Self.lineItems(hits, in: text)
        return scheduleHits(hits, in: text, block: block, now: readAt, calendar: calendar).map { hit, schedule in
            let item = itemLines?.first { NSLocationInRange(hit.ranges[0].location, $0.range) }
            let sentenceRange = item?.range
                ?? Self.part(of: Self.sentence(containing: hit.ranges[0], in: text), for: hit, among: hits, in: text)
            let sentence = text.substring(sentenceRange)
            // The block's line the date is on ("Due Date: …"): a label line takes its title from the nearest line above.
            let rowIndex = min(block.rows.count - 1, (text as NSString).substring(to: hit.ranges[0].location).filter { $0 == "\n" }.count)
            let label = Self.dateLabel.firstMatch(in: block.rows[rowIndex].clean)
            let saysDue = label.map { $0.range(at: 1).location != NSNotFound || $0.range(at: 2).location != NSNotFound } ?? false
            let isDeadline = saysDue || Patterns.deadline.matches(in: sentence)

            var draft = EventDraft()
            var when = QuickAddParser.when(from: hit, isDeadline: isDeadline, calendar: calendar)
            if reference == nil && hit.isRelative { when.confidence = .guess }  // no written-at time: "friday" is a guess
            draft.apply(when)

            let blankedSentence = blanked.substring(sentenceRange)
            let titleAbove = label == nil ? nil : block.rows[..<rowIndex].last { !Self.isLabel($0.clean) && $0.clean.contains(where: \.isLetter) }
            // A clearly bigger heading (a flyer's name) still wins over the line just above "When:".
            let candidates = titleCandidates(block: block, sentence: sentence, blanked: blankedSentence, wholeBlock: hits.count == 1, ownLine: item?.named == true)
            // Stacked item lines name themselves; the heading above stays context (a course prefix).
            let bigHeading = item?.named == true ? nil : candidates.first.flatMap { c in
                c.confident && (block.heading != nil && !block.isListItem || Self.hasLargestLine(block)) ? c : nil
            }
            if let title = rowNameCell(block.rows[rowIndex], now: now, calendar: calendar) {
                // A table row that names itself in its first cell ("Midterm 1 | Wed Oct 21 | …"): that's its title,
                // even under a bigger heading ("Exams and deadlines"), which stays context.
                draft.title = title
                draft.titleConfidence = .confident
            } else if bigHeading == nil, let row = titleAbove, let title = cleanedTitle(row.clean) {
                draft.title = title
                draft.titleConfidence = .confident
            } else if let title = candidates.first {
                draft.title = title.text
                draft.titleConfidence = title.confident ? .confident : .guess
            }
            // "The first review session will be Fri …. The second will be Tue …": both are "Review session", and an email
            // whose subject names a course ("GLS 201 — two review sessions") puts it in front.
            if let m = Self.ordinalStart.firstMatch(in: sentence.trimmingCharacters(in: .whitespacesAndNewlines)) {
                let own = sentence.trimmingCharacters(in: .whitespacesAndNewlines).substring(m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                let earlier = Self.ordinalStart.allMatches(in: (text as NSString).substring(to: sentenceRange.location))
                    .map { (text as NSString).substring(to: sentenceRange.location).substring($0.range(at: 1)).trimmingCharacters(in: .whitespaces) }
                    .last { !$0.isEmpty }
                // "The next one is …", "The first day of class is …": not a name, so the usual title stays.
                if let noun = (own.isEmpty ? earlier : own).flatMap(cleanedTitle), eventPhrase(in: noun) != nil {
                    // "The first day of class", "the last week of term": the ordinal is part of the name.
                    let ordinal = sentence.trimmingCharacters(in: .whitespacesAndNewlines).substring(m.range)
                        .split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    draft.title = own.lowercased().hasPrefix("day") || own.lowercased().hasPrefix("week") || own.lowercased().hasPrefix("night")
                        ? ordinal.prefix(1).uppercased() + ordinal.dropFirst().lowercased() + " " + noun.lowercased() : noun
                    draft.titleConfidence = .confident
                }
            }
            // "The first is Thursday at 5", "This ends Saturday": say what it is from the heading or the email's subject.
            if draft.titleConfidence != .confident, let context = block.context, let fallback = cleanedTitle(context),
               !Self.weakTitle.matches(in: fallback),
               draft.title.isEmpty || Self.weakTitle.matches(in: draft.title)
                || (Self.pronounStart.matches(in: sentence.trimmingCharacters(in: .whitespacesAndNewlines)) && eventPhrase(in: draft.title) == nil) {
                draft.title = fallback
                draft.titleConfidence = .guess
            }
            // "both in …" / "all in …" / "each in …" gives every event in the sentence that place; otherwise the place
            // in the event's own part; the whole block's only when it has just this one event.
            let fullSentence = blanked.substring(Self.sentence(containing: hit.ranges[0], in: text))
            let shared = Self.sharedPlace.firstMatch(in: fullSentence).flatMap { m in
                LocationFinder.find(in: (fullSentence as NSString).substring(from: m.range(at: 1).location))  // from "in …"
            }
            // "Location: Ackerman Ballroom" / "Where: Powell Library": the nearest one after the date's line, else before it.
            let labelled = (block.rows[rowIndex...] + block.rows[..<rowIndex].reversed()).lazy.compactMap { row -> String? in
                guard let m = Self.placeLabel.firstMatch(in: row.clean) else { return nil }
                let value = (row.clean as NSString).substring(from: NSMaxRange(m.range)).trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : value
            }.first
            // An item's own line under its date that's a whole place name ("Student Union Plaza").
            let itemPlace = item.flatMap { item in
                text.substring(item.range).components(separatedBy: "\n").dropFirst().lazy.compactMap { LocationFinder.placeName($0) }.first
            }
            if let labelled {
                draft.location = labelled
                draft.locationConfidence = .confident
            } else if let itemPlace {
                draft.location = itemPlace
                draft.locationConfidence = .confident
            } else if let place = shared ?? LocationFinder.find(in: blankedSentence) ?? (hits.count == 1 ? LocationFinder.find(in: blanked) : nil) {
                draft.location = place.value
                draft.locationConfidence = place.confidence
            }
            draft.notes = Self.notes(allText, now: now, reference: reference)

            // "Final Exam: Tuesday March 16 …" under a course: "Linguistics 20 Final Exam".
            if schedule == nil, let m = Self.lineLabel.firstMatch(in: block.rows[rowIndex].clean) {
                let label = block.rows[rowIndex].clean.substring(m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                if Self.examLabel.matches(in: label),
                   let course = course(above: block.rows[rowIndex], block: block, allRows: allRows, now: readAt, calendar: calendar, headingsOnly: true) {
                    draft.title = "\(course) \(label)"
                    draft.titleConfidence = .confident
                    // Its place is on its own line or nowhere (not a neighbouring "Grade Type: …" line).
                    let own = Shorthand.expand(block.rows[rowIndex].clean)
                    let place = LocationFinder.find(in: own.blanking(finder.find(in: own, now: readAt, calendar: calendar).flatMap(\.ranges)))
                        .map(\.value) ?? Self.scheduleRoom(row: block.rows[rowIndex], blanked: own.blanking(finder.find(in: own, now: readAt, calendar: calendar).flatMap(\.ranges)))
                    draft.location = place ?? ""
                }
            }

            if schedule == nil {
                let row = block.rows[rowIndex]
                // "Midterm 1 is Tue Jan 26, …": the exam word in the event's own part names it (not the page heading).
                if !row.isTable, let m = Self.examWord.firstMatch(in: blankedSentence),
                   !draft.title.lowercased().contains(blankedSentence.substring(m.range).lowercased()) {
                    draft.title = blankedSentence.substring(m.range).prefix(1).uppercased() + String(blankedSentence.substring(m.range).dropFirst())
                    draft.titleConfidence = .confident
                }
                // "Reflection 1 is due …", "Submit the map brief by …": the deadline's own phrase names it, over the page heading.
                // Lines joined only where a phrase wraps (the next line starts in lower case), not onto a heading above.
                var oneLine = sentence.replacingOccurrences(of: #"\s*\n\s*(?=[a-z])"#, with: " ", options: .regularExpression)
                // A phrase wrapped from the line above ("… Upload the final" / "report no later than …").
                if oneLine.trimmingCharacters(in: .whitespaces).first?.isLowercase == true,
                   let above = allRows.filter({ $0.y < row.y }).max(by: { $0.y < $1.y }), !Self.isSentence(above.clean) {
                    let tail = above.clean.components(separatedBy: CharacterSet(charactersIn: ".!?")).last ?? ""
                    oneLine = tail.trimmingCharacters(in: .whitespaces) + " " + oneLine.trimmingCharacters(in: .whitespaces)
                }
                let chatLine = Self.speaker.matches(in: row.clean) && !Self.isLabel(row.clean)  // "Sam: my rent is due …"
                if draft.isDeadline, !chatLine, let m = Self.duePhrases.lazy.compactMap({ $0.firstMatch(in: oneLine) }).first,
                   let t = cleanedTitle(oneLine.substring(m.range(at: 1))) {
                    draft.title = t
                    draft.titleConfidence = .confident
                }
                // "Problem Set 8" / "Due Date: Sat Dec 12 9:00 AM": the line above a due date names it, over the page heading.
                if draft.isDeadline, !row.isTable, Self.dueLabel.matches(in: row.clean),
                   let above = allRows.filter({ $0.y < row.y }).max(by: { $0.y < $1.y }),
                   !Self.isLabel(above.clean), finder.find(in: above.clean, now: readAt, calendar: calendar).isEmpty,
                   let t = cleanedTitle(above.clean),
                   above.size < 1.2 * row.size {
                    draft.title = t
                    draft.titleConfidence = .confident
                }
                if row.isTable {
                    // A table's own place: its Location cell after the time, or "All day • Pebble Garden".
                    if let room = row.cells.lazy.compactMap({ c -> String? in
                        Self.allDayCell.firstMatch(in: c.text).flatMap { m in
                            m.range(at: 1).location == NSNotFound ? nil : c.text.substring(m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                        }
                    }).first(where: { !Self.notAPlace.matches(in: $0) }) {
                        draft.location = room
                        draft.locationConfidence = .confident
                    } else if draft.location.isEmpty,
                              // A row that starts with its name or date ("Midterm 1 | Tue Jan 26 | … | Prism 201"), not a
                              // sentence that runs into another column ("Due Thu Dec 3 by 11:59pm | Points 10").
                              !(row.cells.first.map { Self.dueWords.matches(in: $0.text) } ?? false),
                              let room = Self.scheduleRoom(row: row, blanked: row.clean), !Self.notARoom.matches(in: room) {
                        draft.location = room
                        draft.locationConfidence = .confident
                    }
                }
                if Self.notAPlace.matches(in: draft.location) { draft.location = "" }
                // On a course's page, exams and deadlines take its code ("PHY 216 Midterm 1", "MTH 47 Problem Set 8").
                let named = Self.examTitle.matches(in: draft.title) || draft.isDeadline || (row.isTable && rowNameCell(row, now: readAt, calendar: calendar) != nil)
                if named, !draft.title.isEmpty, !(Self.speaker.matches(in: row.clean) && !Self.isLabel(row.clean)),
                   let course = course(above: row, block: block, allRows: allRows, now: readAt, calendar: calendar, headingsOnly: true),
                   course.lowercased() != draft.title.lowercased(),
                   !draft.title.lowercased().replacingOccurrences(of: " ", with: "").contains(course.lowercased().replacingOccurrences(of: " ", with: "")) {
                    draft.title = "\(course) \(draft.title)"
                }
                // An email about a course ("Subject: GLS 122 consult and worksheet"): what the subject names ("Our consult
                // is tomorrow …", "The worksheet is due …") takes the course. Only what the subject itself mentions.
                if let subject = block.subject, let cm = Self.courseCode.firstMatch(in: subject),
                   // A department in capitals ("GLS 122"), not "Dec 12", "Friday 12/4" or "Apt 4".
                   subject.substring(cm.range).split(separator: " ").first.map({ w in w.count >= 2 && w.allSatisfy { $0.isUppercase } }) == true {
                    let course = subject.substring(cm.range)
                    var t = draft.title.replacingOccurrences(of: #"^(?i:the|our|your|this|my)\s+"#, with: "", options: .regularExpression)
                    let head = t.split(separator: " ").last.map { $0.lowercased() } ?? ""
                    let subjectWords = Set(subject.lowercased().split(whereSeparator: { !$0.isLetter }).map { w in w.hasSuffix("s") ? String(w.dropLast()) : String(w) })
                    if head.count >= 3, subjectWords.contains(head.hasSuffix("s") ? String(head.dropLast()) : head),
                       !t.lowercased().replacingOccurrences(of: " ", with: "").contains(course.lowercased().replacingOccurrences(of: " ", with: "")) {
                        t = t.prefix(1).uppercased() + t.dropFirst()
                        draft.title = "\(course) \(t)"
                        draft.titleConfidence = .confident
                    }
                }
            }

            var startsUnticked = false
            if let schedule {
                // A schedule line: one repeating event, titled "<course> <label>", placed from its own line.
                let row = block.rows[rowIndex]
                let scheduleName = scheduleTitle(row: row, block: block, allRows: allRows, now: readAt, calendar: calendar)
                if let scheduleName {
                    draft.title = scheduleName
                    draft.titleConfidence = .confident
                }
                let rowText = Shorthand.expand(row.clean)
                let rowBlanked = rowText.blanking(finder.find(in: rowText, now: readAt, calendar: calendar).flatMap(\.ranges))
                if row.isTable, let room = Self.scheduleRoom(row: row, blanked: rowBlanked) {
                    draft.location = room  // a table's Location cell, whole ("Engineering Hall 2100B")
                    draft.locationConfidence = .confident
                } else if let place = LocationFinder.find(in: rowBlanked) {
                    draft.location = place.value
                    draft.locationConfidence = place.confidence
                } else if let room = Self.scheduleRoom(row: row, blanked: rowBlanked) {
                    draft.location = room
                    draft.locationConfidence = .guess
                } else if hits.count > 1 {
                    draft.location = ""
                }
                // "Office hours: Tue 4–4:50pm, Thu 1–2pm" / "Both in Paper Hall 212.": the next line gives the place.
                if draft.location.isEmpty, let next = allRows.filter({ $0.y > row.y }).min(by: { $0.y < $1.y }),
                   let m = Self.sharedPlaceLine.firstMatch(in: next.clean) {
                    draft.location = next.clean.substring(m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    draft.locationConfidence = .confident
                }
                // A flyer's "Location: Lantern Commons 3" a few lines below the meeting line.
                if draft.location.isEmpty, let labelled {
                    draft.location = labelled
                    draft.locationConfidence = .confident
                }
                if scheduleName == nil {
                    // Only the place, days, times and short bits left ("Room 210; Monday 3"): no title, so you type one.
                    var rest = draft.title
                    if !draft.location.isEmpty { rest = rest.replacingOccurrences(of: draft.location, with: " ", options: .caseInsensitive) }
                    let words = rest.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    if words.allSatisfy({ w in Self.weekdayWord.matches(in: String(w)) || w.contains(where: \.isNumber) || w.count <= 2 }) {
                        draft.title = ""
                        draft.titleConfidence = .unknown
                    }
                }
                // "Winter quarter 2027" read as a building and room: a term, not a place.
                if Self.termAsPlace.matches(in: draft.location) { draft.location = "" }
                let tied = parser.repeating(schedule, in: text, hit: hit, title: draft.title, now: readAt, calendar: calendar,
                                            captured: true, termStart: term.start, termEnd: term.end)
                var w = QuickAddParser.when(from: tied.hit, isDeadline: false, calendar: calendar)
                w.confidence = tied.repeats.startConfidence == .guess ? .guess : .confident
                draft.apply(w)
                draft.repeats = tied.repeats
                startsUnticked = !hit.hasTime  // "Lectures meet Mon/Wed/Fri": no time, so only if you tick it
            }

            // A room number wrapped onto the next line ("… in Meridian Hall" / "9. These are …") belongs to the building.
            if !draft.location.isEmpty, !draft.location.last!.isNumber {
                let esc = NSRegularExpression.escapedPattern(for: draft.location)
                // Only when the line ran full width (a long sentence that wrapped) and the sentence carries on after the
                // number ("9. These are …"); not "Powell Hall" / "2. Bring your notes." or a lone "3".
                if let m = Patterns.regex(#"(?m)^(.*)"# + esc + #"[ \t]*\n[ \t]*(\d{1,4}[A-Z]?)(?=[.,;]\s+\S)"#, caseInsensitive: false).firstMatch(in: text),
                   (text.substring(m.range(at: 1)) as NSString).length + (draft.location as NSString).length >= 80 {
                    draft.location += " " + text.substring(m.range(at: 2))
                }
            }
            draft.classTimeMissing = hit.beforeClass && draft.isDeadline && draft.isAllDay
            var event = CapturedEvent(draft: draft, isPast: Self.isPast(draft, now: now, calendar: calendar), reference: reference,
                                      startsUnticked: startsUnticked)
            event.draft.amPMGuessed = hit.amPMGuessed
            event.basis = schedule == nil ? hit.basis : .relative
            event.said = Self.shortDays(hit.ranges.sorted { $0.location < $1.location }.map { text.substring($0) }.joined(separator: " "))
            let after = (text as NSString).substring(from: hit.ranges.map(NSMaxRange).max() ?? 0)
            event.possessiveDay = !hit.hasTime && (after.hasPrefix("'s") || after.hasPrefix("’s"))
            event.beforeClass = hit.beforeClass && draft.isDeadline
            event.writtenTime = hit.writtenTime
            return event
        }
    }

    /// "wednesday 4pm" → "Wed 4pm" (what a waiting row shows of what was read).
    static func shortDays(_ text: String) -> String {
        var out = text
        for m in Patterns.weekday.allMatches(in: text).reversed() {
            guard let n = Patterns.weekdayNumber(text.substring(m.range)), let r = Range(m.range, in: out) else { continue }
            out.replaceSubrange(r, with: ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][n - 1])
        }
        return out
    }

    /// A repeating event is past only when its last day has gone (a finished term's schedule).
    static func isPast(_ draft: EventDraft, now: Date, calendar: Calendar) -> Bool {
        let end = draft.end ?? draft.start ?? now
        return draft.repeats.map { r in r.until.map { $0 < calendar.startOfDay(for: now) } ?? false }
            ?? (draft.isAllDay ? end < calendar.startOfDay(for: now) : end < now)
    }

    private static let sentenceBreak = Patterns.regex(#"[.!?](?=\s|$)"#)
    private static let sharedPlace = Patterns.regex(#"\b(?:both|all|each)\s+((?:in|at)\b)"#)
    private static let sharedPlaceLine = Patterns.regex(#"^\s*(?:both|all|each)(?:\s+(?:are|meet|held))?\s+(?:in|at)\s+([A-Z][^.;,\n]{1,40}?\d{1,4}[A-Z]?)\s*(?:[.;,]|$)"#)
    private static let clauseBreak = Patterns.regex(#"[;,]|\band\b"#)

    private static let dateListGap = Patterns.regex(#"^(?:\s|[,;&/+]|\band\b|\bor\b|\bthen\b)*$"#)

    /// With several dates in one sentence, each event gets only its own part: split at the first "and", ";" or ","
    /// between one date and the next ("the review session is Friday … in MS 4000, and the final is Monday …").
    /// Commas inside a date ("Friday, Dec 4") are never a split. Dates with nothing but "," / "and" / "or" between
    /// them are a list ("Mon, Wed and Fri 3pm", "Dec 4 and Dec 5") and share their part, so they keep the title and place.
    static func part(of sentence: NSRange, for hit: DateHit, among hits: [DateHit], in text: String) -> NSRange {
        func span(_ h: DateHit) -> (start: Int, end: Int) {
            (h.ranges.map(\.location).min() ?? 0, h.ranges.map(NSMaxRange).max() ?? 0)
        }
        let ns = text as NSString
        // Dates in the sentence, grouped into lists.
        var groups: [(start: Int, end: Int)] = []
        for d in hits.map(span).filter({ NSLocationInRange($0.start, sentence) }).sorted(by: { $0.start < $1.start }) {
            if let last = groups.last, d.start >= last.end,
               dateListGap.matches(in: ns.substring(with: NSRange(location: last.end, length: d.start - last.end))) {
                groups[groups.count - 1].end = max(last.end, d.end)
            } else if let last = groups.last, d.start < last.end {
                groups[groups.count - 1].end = max(last.end, d.end)  // overlapping (a date and its time)
            } else {
                groups.append(d)
            }
        }
        let mine = span(hit)
        guard groups.count >= 2, let i = groups.firstIndex(where: { $0.start <= mine.start && mine.start < max($0.end, $0.start + 1) })
        else { return sentence }
        /// The first split between the end of one group and the start of the next.
        func split(from: Int, to: Int) -> NSRange? {
            guard to > from else { return nil }
            return clauseBreak.firstMatch(in: text, options: [], range: NSRange(location: from, length: to - from))?.range
        }
        var start = sentence.location
        var end = NSMaxRange(sentence)
        if i > 0, let b = split(from: groups[i - 1].end, to: groups[i].start) { start = NSMaxRange(b) }
        if i + 1 < groups.count, let b = split(from: groups[i].end, to: groups[i + 1].start) { end = b.location }
        return NSRange(location: start, length: end - start)
    }

    static func sentence(containing range: NSRange, in text: String) -> NSRange {
        let ns = text as NSString
        var start = 0
        var end = ns.length
        let breaks = Self.sentenceBreak.allMatches(in: text).map { NSMaxRange($0.range) }
        for b in breaks {
            if b <= range.location { start = b } else if b >= NSMaxRange(range) { end = b; break }
        }
        return NSRange(location: start, length: end - start)
    }

    // MARK: Weekly topic tables (syllabi 2026-12-04)

    /// "Week | Date | Topic | Due" under "… meet 1:00–2:00 PM in Ledger 7. … due at 11:59 PM on the date shown.":
    /// each row is a session (topic, its date at the meeting time, in that room) and a deadline (the Due cell's date at
    /// the due time, titled by the cell's own words, else "<topic> due"). The time sentences and the table's rows aren't
    /// read again. Only when the table has Date and Due columns and the page gives a meeting time with no day.
    func topicTable(rows: [Row], allText: String, now: Date, calendar: Calendar) -> (events: [CapturedEvent], skip: Set<Double>) {
        func cellText(_ c: OCRLine) -> String { c.text.trimmingCharacters(in: .whitespaces) }
        // A "Date | Topic | Due" table, or (owner 2026-12-06) a plain "<Name> | Date" table with no time column of its own
        // ("Workshop | Date", "Session | Date"): the time written once above applies to every row.
        guard let header = rows.first(where: { r in
            r.cells.contains { Self.dateHeader.matches(in: cellText($0)) } && (r.cells.contains { Self.dueHeader.matches(in: cellText($0)) }
                || r.cells.count >= 2 && r.cells.contains { Self.plainDateHeader.matches(in: cellText($0)) }
                   && !r.cells.contains { Self.timeHeader.matches(in: cellText($0)) })
        }), let dateX = header.cells.first(where: { Self.dateHeader.matches(in: cellText($0)) })?.x else { return ([], []) }
        let dueX = header.cells.first(where: { Self.dueHeader.matches(in: cellText($0)) })?.x
        // The row's name: the Topic column; in a plain table, its first column. (A "Milestone | Date | Due" table keeps
        // its own row names, read the usual way.)
        guard let topicX = header.cells.first(where: { Self.topicHeader.matches(in: cellText($0)) })?.x
                ?? (dueX == nil ? header.cells.filter({ $0.x != dateX }).min(by: { $0.x < $1.x })?.x : nil) else { return ([], []) }
        // The time sentences above the table: times with no day.
        let above = rows.filter { $0.y < header.y }
        var timeRows: [Row] = []
        var meeting: DateHit?, due: DateHit?, place: String?
        var meetingRow = 0, meetingSentence = ""
        for (i, r) in above.enumerated() {
            // A sentence can wrap onto the next line ("… due at 11:59" / "PM on the date shown.").
            let joined = r.clean + (i + 1 < above.count ? " " + above[i + 1].clean : "")
            let hits = finder.find(in: joined, now: now, calendar: calendar)
            guard !hits.isEmpty, hits.allSatisfy({ $0.hasTime && !$0.hasDay }) || hits.contains(where: { $0.hasTime && !$0.hasDay }) && !hits.contains(where: \.hasDay) else { continue }
            // Only times that start on this line (the next one is there just to finish a wrapped time).
            for h in hits where h.hasTime && h.ranges[0].location < (r.clean as NSString).length {
                let clause = joined.substring(Self.clause(around: h.ranges[0], in: joined))
                let sentence = joined.substring(Self.sentence(containing: h.ranges[0], in: joined))
                if Self.dueWordsAnywhere.matches(in: clause) || Self.dueWordsAnywhere.matches(in: sentence) && !Self.meetWords.matches(in: clause) {
                    due = due ?? h
                } else if Self.meetWords.matches(in: sentence) || Self.timeLabel.matches(in: r.clean), h.duration > 0 {
                    if meeting == nil { meetingRow = i; meetingSentence = sentence }
                    meeting = meeting ?? h
                    let labelled = Self.placeLabel.firstMatch(in: joined).map { m in
                        (joined as NSString).substring(from: NSMaxRange(m.range)).components(separatedBy: CharacterSet(charactersIn: "·•|\n")).first ?? ""
                    }.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
                    place = place ?? labelled ?? LocationFinder.find(in: sentence.blanking(hits.flatMap(\.ranges).filter { NSLocationInRange($0.location, Self.sentence(containing: h.ranges[0], in: joined)) }.map {
                        NSRange(location: $0.location - Self.sentence(containing: h.ranges[0], in: joined).location, length: $0.length) }))?.value
                }
            }
            timeRows.append(r)
            if i + 1 < above.count, finder.find(in: r.clean, now: now, calendar: calendar).allSatisfy({ !$0.hasDay }) { timeRows.append(above[i + 1]) }
        }
        guard let meeting else { return ([], []) }
        // A plain "<Name> | Date" table (review 2026-12-06): the time must describe its rows: the line names their kind
        // ("All workshops …" over "Workshop"), or it's a "Time:" / "When:" line right above the table. Never homework,
        // assignment or exam tables ("Office hours 3–4 PM" isn't when HW 1 happens).
        if dueX == nil {
            let name = header.cells.first(where: { $0.x == topicX }).map(cellText)?.lowercased() ?? ""
            guard !Self.taskHeader.matches(in: name) else { return ([], []) }
            let stem = name.hasSuffix("s") ? String(name.dropLast()) : name
            let namesKind = stem.count >= 4 && meetingSentence.lowercased().contains(stem)
            let labelRightAbove = meetingRow >= above.count - 2 && Self.timeLabel.matches(in: above[meetingRow].clean)
            guard namesKind || labelRightAbove else { return ([], []) }
        }
        // The course: the page's biggest line with a code.
        let typical = Self.median(rows.map(\.size))
        let course = above.filter { r in r.size >= 1.15 * min(typical, Self.median(above.filter { $0.y != r.y }.map(\.size))) }.sorted { $0.size > $1.size }.compactMap { r in Self.courseCode.firstMatch(in: r.clean).map { r.clean.substring($0.range) } }.first
        func titled(_ t: String) -> String { course.map { "\($0) \(t)" } ?? t }
        let cal = calendar
        func at(_ day: Date, _ time: DateHit) -> Date {
            let c = cal.dateComponents([.hour, .minute], from: time.start)
            return cal.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: 0, of: day) ?? day
        }
        var out: [CapturedEvent] = []
        var skip = Set(timeRows.map(\.y))
        skip.insert(header.y)
        for r in rows where r.y > header.y {
            func cell(near x: Double) -> String? { r.cells.first(where: { abs($0.x - x) < 40 }).map(cellText) }
            guard let dateCell = cell(near: dateX), let day = finder.find(in: dateCell, now: now, calendar: calendar).first(where: \.hasDay)
            else { if out.isEmpty { continue } else { break } }
            skip.insert(r.y)
            // A row marked "(all day)" keeps that (the time line says "unless noted").
            let rawTopic = cell(near: topicX) ?? ""
            let ownAllDay = Self.allDayMark.firstMatch(in: rawTopic)
            let topicText = (ownAllDay.map { (rawTopic as NSString).replacingCharacters(in: $0.range, with: " ") } ?? rawTopic)
                .trimmingCharacters(in: .whitespaces).isEmpty ? "" : cleanedTitle(ownAllDay.map { (rawTopic as NSString).replacingCharacters(in: $0.range, with: " ") } ?? rawTopic) ?? ""
            var session = EventDraft()
            session.title = titled(topicText)
            session.titleConfidence = .confident
            if ownAllDay != nil {
                session.start = cal.startOfDay(for: day.start)
                session.end = cal.date(byAdding: .day, value: 1, to: session.start!)
                session.isAllDay = true
            } else {
                session.start = at(day.start, meeting)
                session.end = session.start!.addingTimeInterval(meeting.duration)
                session.amPMGuessed = meeting.amPMGuessed
                session.hasTimeRange = meeting.duration > 0
            }
            session.dateConfidence = .confident
            session.location = place ?? ""
            session.locationConfidence = place == nil ? .unknown : .confident
            session.notes = Self.notes(allText, now: now, reference: nil)
            var sessionEvent = CapturedEvent(draft: session, isPast: session.end! < now, reference: nil)
            sessionEvent.basis = day.basis
            out.append(sessionEvent)
            if let dueX, let dueCell = cell(near: dueX), let dueHit = finder.find(in: dueCell, now: now, calendar: calendar).first(where: \.hasDay) {
                let words = cleanedTitle(dueCell.blanking(dueHit.ranges).trimmingCharacters(in: CharacterSet(charactersIn: " •·|,-–—")))
                var d = EventDraft()
                d.title = titled(words ?? (topicText.isEmpty ? "Due" : "\(topicText) due"))
                d.titleConfidence = .confident
                let when = due.map { at(dueHit.start, $0) } ?? cal.date(bySettingHour: 23, minute: 59, second: 0, of: dueHit.start)!
                d.start = when.addingTimeInterval(-QuickAddParser.deadlineLength)
                d.end = when
                d.isDeadline = true
                d.dateConfidence = due == nil ? .guess : .confident
                d.amPMGuessed = due?.amPMGuessed ?? false
                d.notes = session.notes
                var dueEvent = CapturedEvent(draft: d, isPast: when < now, reference: nil)
                dueEvent.basis = dueHit.basis
                out.append(dueEvent)
            }
        }
        return out.isEmpty ? ([], []) : (out, skip)
    }
    private static let dateHeader = Patterns.regex(#"^(?:date|day|when)s?$"#)
    private static let taskHeader = Patterns.regex(#"\b(?:homework|hw|assignments?|problem\s+sets?|psets?|exams?|midterms?|finals?|quiz(?:zes)?|tests?|due|deadlines?|projects?|essays?|papers?|labs?\s+due)\b"#)
    private static let allDayMark = Patterns.regex(#"\(?\s*all[\s-]+day\s*\)?"#)
    private static let plainDateHeader = Patterns.regex(#"^(?:date|dates|when)$"#)
    private static let timeHeader = Patterns.regex(#"^(?:time|times|hours?|start|starts)$"#)
    private static let timeLabel = Patterns.regex(#"^\s*(?:time|times|when)\s*:"#)
    private static let dueHeader = Patterns.regex(#"^(?:due|deadline|due\s+date|assignment\s+due|hw\s+due)$"#)
    private static let topicHeader = Patterns.regex(#"^(?:topic|topics|subject|reading|session|title)(?:\s*/.*)?$"#)
    private static let dueWordsAnywhere = Patterns.regex(#"\b(?:due|close|closes|submit|submissions?|deadline)\b"#)
    private static let meetWords = Patterns.regex(#"\b(?:meet|meets|session|sessions|class|classes|lecture|lectures|workshop|workshops|seminar)\b"#)

    // MARK: Schedules (milestone 6)

    /// The course's first and last day, when the capture says so.
    struct Term {
        var start: Date?
        var end: Date?
        /// The page has a term line ("Classes begin …", "Winter quarter • Jan 4–Mar 12"): its dates are anchored.
        var line = false
        /// Holidays and "no class" days; `kind` nil = every class, else "lecture" / "discussion" / "lab".
        var skips: [(day: Date, kind: String?)] = []
    }

    /// "02/22/2027 (Monday of 8th week)": the Monday that starts week 1.
    /// Only right after its own date (with a year), naming that date's weekday; `range` covers the phrase and its brackets.
    func weekAnchor(in text: String, now: Date, calendar: Calendar) -> (weekOne: Date, range: NSRange)? {
        let ns = text as NSString
        for m in Self.weekOfTerm.allMatches(in: text) {
            guard let n = [2, 3].lazy.compactMap({ i in m.range(at: i).location == NSNotFound ? nil : Int(text.substring(m.range(at: i))) }).first,
                  (1...20).contains(n), let named = Patterns.weekdayNumber(text.substring(m.range(at: 1))) else { continue }
            let before = ns.substring(to: m.range.location)
            guard let hit = finder.find(in: before, now: now, calendar: calendar).last(where: {
                if case .withYear = $0.basis { return true } else { return false }
            }), let end = hit.ranges.map(NSMaxRange).max(),
                  // Only a bracket or a comma/dash between the date and the phrase.
                  ns.substring(with: NSRange(location: end, length: m.range.location - end))
                      .trimmingCharacters(in: CharacterSet(charactersIn: " (,–-[")).isEmpty,
                  calendar.component(.weekday, from: hit.start) == named else { continue }
            let day = hit.start
            let monday = calendar.date(byAdding: .day, value: -((calendar.component(.weekday, from: day) + 5) % 7), to: calendar.startOfDay(for: day))!
            var range = NSRange(location: end, length: NSMaxRange(m.range) - end)
            if NSMaxRange(range) < ns.length, ns.substring(with: NSRange(location: NSMaxRange(range), length: 1)) == ")" { range.length += 1 }
            return (calendar.date(byAdding: .day, value: -7 * (n - 1), to: monday)!, range)
        }
        return nil
    }
    private static let weekOfTerm = Patterns.regex(#"\b((?:mon|tue|wed|thu|fri|sat|sun)[a-z]*)\.?\s+of\s+(?:the\s+)?(?:(\d{1,2})(?:st|nd|rd|th)?\s+week|week\s+(\d{1,2}))\b"#)

    // MARK: Holidays and "no class" days

    /// "No class", "No lecture", "No discussion/section/lab".
    private static let noClass = Patterns.regex(#"\bno\s+(class(?:es)?|lectures?|lec|discussions?|dis|sections?|labs?|recitations?|school|instruction)\b"#)
    /// "Holiday:", "Campus closed", "Spring break", "Reading week" (not a "holiday party").
    private static let closedWords = Patterns.regex(#"\b(?:holiday|campus\s+closed|university\s+closed|school\s+closed|(?:spring|winter|fall|autumn|thanksgiving|mid-?term|mid-?quarter|mid-?semester)\s+break|recess|reading\s+(?:week|period|days?))\b(?!\s+(?:party|parties|sale|market|dinner|lunch|brunch|concert|potluck|celebration|show|special|social|hours?|card|gift|shopping|event|dance|game|movie))"#)
    private static let notASkip = Patterns.regex(#"\b(?:trip|travel(?:ing|ling)?|flights?|fly(?:ing)?|vacation|inn|hotel|resort|party|parties|concert|dinner|lunch|reunion|camp)\b"#)
    private static let resumes = Patterns.regex(#"\b(?:classes|class|instruction|lectures?|school)\s+(?:resumes?|restarts?|reopens?)\b|\bback\s+(?:on|in\s+class)\b"#)
    private static let sentenceEnd = Patterns.regex(#"(?<=[a-z0-9)])[.;](?:\s+|$)"#)
    private static let rangeJoin = Patterns.regex(#"^\s*(?:-|–|—|to|through|thru)\s*$"#)
    /// Words that make a long date range on its line the term's first and last day.
    /// With no class on the page, only words that can't be anything but a term ("Summer research session" can).
    private static let termWordsAlone = Patterns.regex(#"\b(?:instruction|quarter|semester|classes)\b"#)
    private static let termLineWords = Patterns.regex(#"\b(?:instruction|quarter|semester|term|session|winter|spring|summer|fall|autumn|classes)\b"#)
    private static let sameMonthEnd = Patterns.regex(#"^\s*[-–—]\s*(\d{1,2})\b"#)

    /// A line that says there's no class on some days ("Holiday: Jan 18", "No class Wed Feb 17", "Reading week Feb 15–19",
    /// a table row "Thu 29-Oct | No Class"): those days, with which classes they apply to. Dates only, no times
    /// (a "Holiday party Fri 7pm" is an event).
    /// Without a class in the capture, only an explicit "No class / No lecture …" line counts ("Holiday: Dec 25" or an
    /// office-closed email stays an event). Trips, flights and hotels are never skips ("Spring break trip", "Holiday Inn").
    func skipDays(in text: String, schedule: Bool, now: Date, calendar: Calendar) -> [(day: Date, kind: String?)]? {
        let kindMatch = Self.noClass.firstMatch(in: text)
        guard kindMatch != nil || (schedule && Self.closedWords.firstMatch(in: text) != nil) else { return nil }
        guard Self.notASkip.firstMatch(in: text) == nil else { return nil }
        let resume = Self.resumes.firstMatch(in: text)?.range.location ?? Int.max
        let hits = finder.find(in: text, now: now, calendar: calendar)
            .filter { ($0.ranges.map(\.location).min() ?? 0) < resume }  // "Classes resume Monday, Mar 29"
            .sorted { ($0.ranges.map(\.location).min() ?? 0) < ($1.ranges.map(\.location).min() ?? 0) }
        guard !hits.isEmpty, hits.allSatisfy({ $0.hasDay && !$0.hasTime }) else { return nil }
        var kind: String?
        if let k = kindMatch.map({ text.substring($0.range(at: 1)).lowercased() }) {
            if k.hasPrefix("lec") { kind = "lecture" }
            else if k.hasPrefix("dis") || k.hasPrefix("sec") || k.hasPrefix("rec") { kind = "discussion" }
            else if k.hasPrefix("lab") { kind = "lab" }
        }
        var days: [Date] = []
        func addSpan(_ a: Date, _ b: Date) {
            var d = calendar.startOfDay(for: a)
            let last = calendar.startOfDay(for: b)
            guard last >= d, last.timeIntervalSince(d) < 60 * 86400 else { days.append(d); return }
            while d <= last { days.append(d); d = calendar.date(byAdding: .day, value: 1, to: d)! }
        }
        var i = 0
        let ns = text as NSString
        while i < hits.count {
            let h = hits[i]
            let endOfHit = h.ranges.map(NSMaxRange).max() ?? 0
            if i + 1 < hits.count, let next = hits[i + 1].ranges.map(\.location).min(), next >= endOfHit,
               Self.rangeJoin.matches(in: ns.substring(with: NSRange(location: endOfHit, length: next - endOfHit))) {
                addSpan(h.start, hits[i + 1].start)  // "Mar 23 - Mar 27"
                i += 2
                continue
            }
            let after = ns.substring(from: min(endOfHit, ns.length))
            if let m = Self.sameMonthEnd.firstMatch(in: after), let n = Int(after.substring(m.range(at: 1))),
               n > calendar.component(.day, from: h.start),
               let end = calendar.date(bySetting: .day, value: n, of: h.start) {
                addSpan(h.start, end)  // "Feb 15–19"
            } else {
                days.append(calendar.startOfDay(for: h.start))
            }
            i += 1
        }
        return days.map { ($0, kind) }
    }

    /// Which classes a skip applies to, from the event's title.
    static func skipApplies(_ kind: String?, to title: String) -> Bool {
        switch kind {
        case nil: return true
        case "lecture": return title.range(of: #"(?i)\b(?:lec|lectures?)\b"#, options: .regularExpression) != nil
        case "discussion": return title.range(of: #"(?i)\b(?:dis|disc|discussions?|sections?|sec|recitations?|rec)\b"#, options: .regularExpression) != nil
        case "lab": return title.range(of: #"(?i)\blabs?\b"#, options: .regularExpression) != nil
        default: return true
        }
    }

    private static let termStartWords = Patterns.regex(#"\b(?:(?:classes|class|instruction|lectures?|(?:the\s+)?(?:quarter|semester|term))\s+(?:begins?|starts?)|first\s+day\s+of\s+(?:instruction|classes|class))\s*(?:on\s*)?:?\s*"#)
    private static let termEndWords = Patterns.regex(#"\b(?:last\s+day\s+of\s+(?:instruction|classes|class)|(?:classes|instruction|lectures?|(?:the\s+)?(?:quarter|semester|term))\s+ends?)\s*(?:on\s*)?:?\s*"#)

    /// "Classes begin Jan 5", "Last day of instruction: Mar 13": the dates, and the text to remove (so they aren't events).
    /// Dates that aren't events: a "Day key" legend of weekday names (3+ bare weekdays, no times, no repeat), and a
    /// finals window ("Finals: Mar 15-19", "Finals period: Mar 15–19").
    func legendAndWindows(in text: String, now: Date, calendar: Calendar) -> [NSRange] {
        let hits = finder.find(in: text, now: now, calendar: calendar)
        var out: [NSRange] = []
        let bareDays = hits.filter { h in
            !h.hasTime && Self.weekdayWord.matches(in: h.ranges.map { text.substring($0) }.joined(separator: " "))
                && !h.ranges.contains { text.substring($0).contains(where: \.isNumber) }
        }
        if bareDays.count >= 3, !hits.contains(where: \.hasTime), Self.legendWord.firstMatch(in: text) != nil,
           RepeatFinder.find(in: Shorthand.expand(Self.expandDayLetters(text))) == nil {
            out += bareDays.flatMap(\.ranges)
        }
        // "Office hours Tue or Thu by appointment": no set time, so nothing to add (owner 2026-12-04).
        // Only the dates in its own clause ("Advising by appointment; workshop Thu Dec 10" keeps the workshop).
        for m in Self.byAppointment.allMatches(in: text) {
            let clause = Self.clause(around: m.range, in: text)
            let mine = hits.filter { h in h.ranges.allSatisfy { NSLocationInRange($0.location, clause) } }
            if !mine.contains(where: \.hasTime) { out += mine.flatMap(\.ranges) }
        }
        let ns = text as NSString
        for h in hits where h.hasDay && !h.hasTime {
            let start = h.ranges.map(\.location).min() ?? 0, end = h.ranges.map(NSMaxRange).max() ?? 0
            guard Self.finalsWindow.firstMatch(in: ns.substring(to: start)) != nil else { continue }
            let after = ns.substring(from: end)
            if let m = Self.sameMonthEnd.firstMatch(in: after) {
                out += h.ranges + [NSRange(location: end, length: m.range.length)]
            } else if let next = hits.first(where: { ($0.ranges.map(\.location).min() ?? 0) >= end }),
                      let nextStart = next.ranges.map(\.location).min(),
                      Self.rangeJoin.firstMatch(in: ns.substring(with: NSRange(location: end, length: nextStart - end))) != nil {
                out += h.ranges + next.ranges + [NSRange(location: end, length: nextStart - end)]
            }
        }
        return out
    }
    private static let legendWord = Patterns.regex(#"\b(?:key|legend|abbreviations?)\s*:"#)
    /// The clause a phrase sits in: between the nearest ".", ";" or "," (and line ends) on either side.
    static func clause(around range: NSRange, in text: String) -> NSRange {
        let ns = text as NSString
        let stops = CharacterSet(charactersIn: ".;,\n")
        var a = range.location, b = NSMaxRange(range)
        while a > 0, let c = Unicode.Scalar(ns.character(at: a - 1)), !stops.contains(c) { a -= 1 }
        while b < ns.length, let c = Unicode.Scalar(ns.character(at: b)), !stops.contains(c) { b += 1 }
        return NSRange(location: a, length: b - a)
    }
    /// "Sam: my rent is due Dec 15": a chat line, someone else's.
    static let speaker = Patterns.regex(#"^\s*[A-Z][a-z]+(?:\s[A-Z][a-z]*)?:\s"#, caseInsensitive: false)
    /// "The first review session will be …", "The second will be …": group 1 is what it is (may be empty).
    static let ordinalStart = Patterns.regex(#"(?:^|(?<=[.!?]\s))the\s+(?:first|second|third|fourth|final|last|next|other)\b((?:\s+[a-z]+){0,4}?)\s+(?:will\s+be|is|are|takes\s+place|happens)\b"#)
    static let termAsPlace = Patterns.regex(#"^(?:(?:winter|spring|summer|fall|autumn)\s+)?(?:quarter|semester|term|session|winter|spring|summer|fall|autumn)\s+(?:19|20)\d\d$"#)
    private static let byAppointment = Patterns.regex(#"\bby\s+appointment\b|\bto\s+(?:arrange|schedule|book)\s+a\s+time\b|\bby\s+request\b"#)
    private static let finalsWindow = Patterns.regex(#"\bfinals?(?:\s+(?:week|period|window|exam\s+period|exams?))?\s*:?\s*$"#)

    func termDates(in text: String, now: Date, calendar: Calendar, keywords: Bool = true) -> (ranges: [NSRange], start: Date?, end: Date?) {
        var ranges: [NSRange] = []
        var found: [Date?] = [nil, nil]
        let hits = finder.find(in: text, now: now, calendar: calendar)
        for (k, pattern) in (keywords ? [Self.termStartWords, Self.termEndWords] : []).enumerated() {
            for m in pattern.allMatches(in: text) {
                let end = NSMaxRange(m.range)
                guard let hit = hits.first(where: { h in
                    let start = h.ranges.map(\.location).min() ?? 0
                    return h.hasDay && start >= end && start <= end + 2
                }) else { continue }
                ranges.append(m.range)
                ranges += hit.ranges
                found[k] = found[k] ?? calendar.startOfDay(for: hit.start)
            }
        }
        // "Winter 2027 · Jan 4–Mar 12", "Instruction: Jan 19 – May 7", "January 19 through May 7": two dates, no times,
        // 4 weeks to 7 months apart, on a line that names the term (or is the class line itself).
        let lineIsTerm = (keywords ? Self.termLineWords : Self.termWordsAlone).firstMatch(in: text) != nil
            || RepeatFinder.find(in: Shorthand.expand(Self.expandDayLetters(text))) != nil
        if found[0] == nil, found[1] == nil, lineIsTerm {
            let ns = text as NSString
            // Sentence by sentence, so the next sentence's class time doesn't join the term's last day
            // ("… through May 7. Lectures meet … from 2 to 3:15").
            var pieces: [NSRange] = []
            var from = 0
            for m in Self.sentenceEnd.allMatches(in: text) {
                pieces.append(NSRange(location: from, length: m.range.location - from)); from = NSMaxRange(m.range)
            }
            pieces.append(NSRange(location: from, length: ns.length - from))
            search: for piece in pieces {
                let part = ns.substring(with: piece) as NSString
                let shift = { (r: NSRange) in NSRange(location: r.location + piece.location, length: r.length) }
                let ordered = finder.find(in: part as String, now: now, calendar: calendar)
                    .sorted { ($0.ranges.map(\.location).min() ?? 0) < ($1.ranges.map(\.location).min() ?? 0) }
                for (a, b) in zip(ordered, ordered.dropFirst()) {
                    let endA = a.ranges.map(NSMaxRange).max() ?? 0
                    guard let startB = b.ranges.map(\.location).min(), startB >= endA, a.hasDay, b.hasDay, !a.hasTime, !b.hasTime,
                          Self.rangeJoin.firstMatch(in: part.substring(with: NSRange(location: endA, length: startB - endA))) != nil else { continue }
                    let days = b.start.timeIntervalSince(a.start) / 86400
                    guard days >= 28, days <= 215 else { continue }
                    ranges += (a.ranges + b.ranges + [NSRange(location: endA, length: startB - endA)]).map(shift)
                    found = [calendar.startOfDay(for: a.start), calendar.startOfDay(for: b.start)]
                    // "Spring semester 2027 · Jan 19–May 7. Seminar: MW …": the words up to the range end are the term's.
                    let endB = (b.ranges.map(NSMaxRange).max() ?? startB) + piece.location
                    if RepeatFinder.find(in: Shorthand.expand(Self.expandDayLetters(ns.substring(from: endB)))) != nil,
                       Self.termLineWords.firstMatch(in: ns.substring(to: endB)) != nil {
                        var cut = endB
                        while cut < ns.length, let c = Unicode.Scalar(ns.character(at: cut)), ".,;:·|•– ".unicodeScalars.contains(c) { cut += 1 }
                        ranges.append(NSRange(location: 0, length: cut))
                    }
                    break search
                }
            }
        }
        return (ranges, found[0], found[1])
    }

    /// "9:12:05 AM": the seconds are blanked (same length), so the time reads as 9:12 AM.
    private static let seconds = Patterns.regex(#"(?<=\d:\d\d)(:\d\d)(?=\s*[ap]\.?m\b)"#)
    static func dropSeconds(_ text: String) -> String { text.blanking(seconds.allMatches(in: text).map(\.range)) }

    /// Registrar day letters on their own before a time ("F 10:00–10:50 AM", a table's "R" cell): R = Thursday.
    /// Capital letters only, so words aren't touched.
    private static let dayLetter = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])(Tu|Th|Sa|Su|M|T|W|R|F)(?![A-Za-z0-9])(?=\s+\d{1,2}(?::\d{2})?\s*(?:[aApP]\.?[mM]\.?|[–—-]|to\b))"#)
    static func expandDayLetters(_ text: String) -> String {
        let names = ["M": "Mon", "T": "Tue", "Tu": "Tue", "W": "Wed", "R": "Thu", "Th": "Thu", "F": "Fri", "Sa": "Sat", "Su": "Sun"]
        var out = text as NSString
        for m in dayLetter.matches(in: text, range: NSRange(location: 0, length: out.length)).reversed() {
            out = out.replacingCharacters(in: m.range, with: names[out.substring(with: m.range)] ?? "") as NSString
        }
        return out as String
    }

    /// One-time things: a single day next to these stays one-off ("Midterm: Monday 3pm").
    private static let oneTime = Patterns.regex(#"\b(?:exams?|midterms?|finals?|quiz(?:zes)?|review(?:\s+session)?|due|deadline|presentations?|make-?ups?)\b"#)
    /// A line that starts with a label: "Lecture:", "Office hours:", "Time of lecture:".
    private static let lineLabel = Patterns.regex(#"^\s*([^:\n]{2,40}?)\s*:(?!\d)"#)  // not the colon in "3:00"
    /// Labels of things that meet every week.
    private static let scheduleWord = Patterns.regex(#"\b(?:lectures?|lec|discussions?|disc?|labs?|sections?|sec|seminars?|sem|recitations?|rec|tutorials?|tut|studio|office\s+hours?|oh|tutoring|class(?:es)?|practicum|clinic)\b"#)
    /// "Tue or Thu": one of them, never both.
    private static let dayOrDay = Patterns.regex(#"\b(?:\#(Patterns.weekdayNames))s?\s+or\s+(?:\#(Patterns.weekdayNames))s?\b"#)
    /// "Thursdays": every Thursday.
    private static let pluralDay = Patterns.regex(#"\b(?:mondays|tuesdays|wednesdays|thursdays|fridays|saturdays|sundays)\b"#)
    static let weekdayWord = Patterns.regex(#"\b(?:\#(Patterns.weekdayNames))s?\b"#)
    static let notJustAWeekday = Patterns.regex(#"\b(?:today|tonight|tomorrow|tmrw?|next|this|last|week|jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec|january|february|march|april|june|july|august|september|october|november|december)\b|\d{1,2}/\d{1,2}|\d{1,2}-[a-z]{3}"#)

    /// Which hits are schedule lines, as repeat phrases: a set of days ("TR", "Tue/Thu", "Tuesdays and Thursdays",
    /// "every Wednesday"), or a single weekday with a time on a labelled line or table row ("Office hours: Mon 3–4 PM")
    /// unless the label is a one-time thing. Hits inside the same set become one; "starting Jan 7" isn't an event.
    func scheduleHits(_ hits: [DateHit], in text: String, block: Block, now: Date, calendar: Calendar) -> [(DateHit, RepeatMatch?)] {
        let matches = RepeatFinder.findAll(in: text)
        func overlaps(_ a: [NSRange], _ b: [NSRange]) -> Bool { a.contains { x in b.contains { NSIntersectionRange(x, $0).length > 0 } } }
        let ns = text as NSString
        /// The days and the time side by side ("TR 2:00–3:15 PM", "Tuesdays and Thursdays from 2 to 3:15").
        func near(_ a: [NSRange], _ b: [NSRange]) -> Bool {
            overlaps(a, b) || a.contains { x in b.contains { y in
                let (lo, hi) = NSMaxRange(x) <= y.location ? (NSMaxRange(x), y.location) : (NSMaxRange(y), x.location)
                return hi >= lo && hi - lo <= 8 && Self.dayTimeGap.matches(in: ns.substring(with: NSRange(location: lo, length: hi - lo)))
            } }
        }
        // Each set's hit: the first one with a time ("Mon, Wed and Fri 3pm": the time sits next to Fri), else the first.
        var chosen: [Int: Int] = [:]
        for (k, m) in matches.enumerated() {
            let own = hits.indices.filter { near(hits[$0].ranges, m.ranges) }
            if let pick = own.first(where: { hits[$0].hasTime }) ?? own.first { chosen[k] = pick }
        }
        var used = Set<Int>()
        var out: [(DateHit, RepeatMatch?)] = []
        for (index, hit) in hits.enumerated() {
            if matches.contains(where: { m in overlaps(hit.ranges, [m.startRange, m.untilRange].compactMap { $0 }) }) { continue }
            let dayText = hit.ranges.map { text.substring($0) }.joined(separator: " ")
            let weekdayOnly = hit.hasDay && Self.weekdayWord.matches(in: dayText) && !Self.notJustAWeekday.matches(in: dayText)
            let row = block.rows[min(block.rows.count - 1, (text as NSString).substring(to: hit.ranges.first?.location ?? 0).filter { $0 == "\n" }.count)]
            let label = Self.lineLabel.firstMatch(in: row.clean).map { row.clean.substring($0.range(at: 1)) }
            let oneTime = Self.oneTime.matches(in: label ?? row.clean)
            if let k = matches.indices.first(where: { near(hit.ranges, matches[$0].ranges) }), !oneTime {
                if used.insert(k).inserted, let pick = chosen[k] { out.append((hits[pick], matches[k])) }
                _ = index
                continue
            }
            // One day repeats only on a class-like line ("Office hours: Mon 3–4 PM", "Lab | R | 2–4:50 PM", a course
            // code): a chat's "Alex: dinner Saturday at 7?" or a due-date table stays one-off (review 2026-12-03).
            let rowLabel = row.isTable ? tableLabel(row, now: now, calendar: calendar) : label.flatMap { Self.isLabel($0 + ":") ? nil : $0 }
            // Also a line that gives two or more weekdays each with its own time ("Monday 3–3:50pm, Friday 2–3pm").
            let rowRange = (text as NSString).range(of: row.clean)
            let timedDaysOnRow = hits.filter { h in
                h.hasTime && h.ranges.contains { NSIntersectionRange($0, rowRange).length > 0 }
                    && Self.weekdayWord.matches(in: h.ranges.map { text.substring($0) }.joined(separator: " "))
            }.count
            let listsDays = timedDaysOnRow >= 2 && !Self.isSentence(row.clean)
                && row.clean.range(of: #"(?i)\bor\b"#, options: .regularExpression) == nil
            let classLike = listsDays
                || (rowLabel.map { Self.scheduleWord.matches(in: $0) || Self.courseCode.firstMatch(in: $0) != nil } ?? false)
            let saysOr = Self.dayOrDay.matches(in: row.clean)
            if weekdayOnly, !oneTime, !saysOr, hit.hasTime && classLike || Self.pluralDay.matches(in: dayText) {
                var m = RepeatMatch()
                m.weekdays = [Calendar(identifier: .gregorian).component(.weekday, from: hit.start)]
                out.append((hit, m))
                continue
            }
            out.append((hit, nil))
        }
        return out
    }

    private static let dayTimeGap = Patterns.regex(#"^[\s,:;·•|–—-]*(?:(?:from|at|on|@)\s*)?$"#)
    /// "CS 101", "PHYS 2B", "COM SCI 31", "Math 32A"; not a section ("LEC 1", "Dis 1A") or "Week 9", "Room 12".
    private static let courseCode = Patterns.regex(#"\b(?!(?i:page|pg|lec|lecture|dis|disc|discussion|lab|sec|section|sem|seminar|rec|tut|week|wk|room|rm|hall|unit|units|ch|chapter|ps|hw|set|midterm|final|quiz|exam|fall|winter|spring|summer|grade|step|part|level|floor|suite|bldg)\b)[A-Z][A-Za-z]{1,7}(?:\s+[A-Z][A-Za-z]{1,7})?(?:\s?\d{1,3}|\s[A-Z]\d{1,3})[A-Z]{0,2}\b"#, caseInsensitive: false)
    private static let dotLabel = Patterns.regex(#"^\s*([A-Za-z][A-Za-z ]{1,30}?)\s*[·•|—]\s"#)
    private static let proseLabel = Patterns.regex(#"(?:^|[.!?]\s+)\s*((?:[A-Za-z0-9]+\s+){0,2}[A-Za-z0-9]+)\s+(?:meet|meets|are\s+held|is\s+held|take\s+place|takes\s+place)\b"#)
    private static let labelLead = Patterns.regex(#"^(?:(?:meeting\s+)?times?|days?|schedule)\s+(?:of|for)\s+"#)
    private static let plurals = ["lectures": "lecture", "discussions": "discussion", "labs": "lab", "sections": "section",
                                  "classes": "class", "seminars": "seminar", "recitations": "recitation"]

    /// "CS 101 Lecture": the nearest course code above (a heading, the block's big line) plus the line's label
    /// ("Lecture:", a table's first cells, "Lectures meet …"). nil when the line has no label.
    func scheduleTitle(row: Row, block: Block, allRows: [Row], now: Date, calendar: Calendar) -> String? {
        var label: String?
        if row.isTable {
            label = tableLabel(row, now: now, calendar: calendar)
        } else if let m = Self.lineLabel.firstMatch(in: row.clean), !Self.isLabel(row.clean) {
            label = row.clean.substring(m.range(at: 1))
        } else if let m = Self.dotLabel.firstMatch(in: row.clean), Self.scheduleWord.matches(in: row.clean.substring(m.range(at: 1))) {
            label = row.clean.substring(m.range(at: 1))  // "Lecture · TuTh · 2:00–3:15 PM"
        } else if let m = Self.proseLabel.firstMatch(in: row.clean) {
            label = row.clean.substring(m.range(at: 1))
        }
        guard var label = label?.trimmingCharacters(in: .whitespaces), label.contains(where: \.isLetter) else { return nil }
        label = Self.dropSectionCode(label)
        if let m = Self.labelLead.firstMatch(in: label) { label = (label as NSString).replacingCharacters(in: m.range, with: "") }
        label = label.split(separator: " ").map { w -> String in Self.plurals[w.lowercased()] ?? String(w) }.joined(separator: " ")
        label = label.prefix(1).uppercased() + label.dropFirst()
        if Self.courseCode.firstMatch(in: label) != nil { return label }
        return course(above: row, block: block, allRows: allRows, now: now, calendar: calendar).map { "\($0) \(label)" } ?? label
    }

    /// "Royce 190", "Royce Hall 156": a capitalised name and a room number, in its own table cell or after a comma.
    private static let room = Patterns.regex(#"^[A-Z][A-Za-z.&'-]*(?:\s+(?:[A-Z][A-Za-z.&'-]*|and|of|the|for|&)){0,5}\s+[A-Z]?\d{1,4}[A-Z]?$"#, caseInsensitive: false)
    private static let timeLike = Patterns.regex(#"\d\s*(?:[ap]\.?m\b|:\d\d)"#)
    static func scheduleRoom(row: Row, blanked: String) -> String? {
        // In a table, only the cells after the time ("Lec 1" before it is the section, not a room).
        let cells = row.cells.map(\.text)
        // (No time: every cell but the first, the row's own name: "HW 1 | Jan 15".)
        var afterTime = cells.firstIndex { timeLike.matches(in: $0) }.map { Array(cells[($0 + 1)...]) } ?? Array(cells.dropFirst())
        if afterTime.isEmpty, let timeCell = cells.last(where: { timeLike.matches(in: $0) }) {
            let bits = timeCell.components(separatedBy: CharacterSet(charactersIn: "•·|,;"))
            if let t = bits.firstIndex(where: { timeLike.matches(in: $0) }) { afterTime = Array(bits[(t + 1)...]) }
        }
        let pieces = row.isTable ? afterTime : blanked.replacingOccurrences(of: #"(?<=\d)\.\s+"#, with: ";", options: .regularExpression)
            .components(separatedBy: CharacterSet(charactersIn: ",;"))
        guard let found = pieces.map({ $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "."))) })
            .last(where: { room.matches(in: $0) && !monthDay.matches(in: $0) }) else { return nil }
        // A warning icon in front of a table's room is read as a lone letter ("A Kinsey Pavilion 1220B"): not part of it.
        if row.isTable, let icon = iconLetter.firstMatch(in: found) {
            let rest = found.substring(icon.range(at: 1))
            if room.matches(in: rest) { return rest }
        }
        return found
    }
    /// "Jan 15", "Sept 3": a date cell, not a building and room.
    private static let monthDay = Patterns.regex(#"^(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+\d{1,2}$"#)
    private static let iconLetter = Patterns.regex(#"^[A-Z!△⚠]\s+([A-Z][a-z].*)$"#, caseInsensitive: false)

    /// A table row's name: its text cells before the days or time ("CS 31 | LEC 1 | MW | …" → "CS 31 LEC 1").
    func tableLabel(_ row: Row, now: Date, calendar: Calendar) -> String? {
        var parts: [String] = []
        for cell in row.cells {
            let t = Self.expandDayLetters(cell.text.trimmingCharacters(in: .whitespaces))
            if !finder.find(in: Shorthand.expand(t), now: now, calendar: calendar).isEmpty || RepeatFinder.find(in: t) != nil
                || DateFinder.classDays(t) != nil || t.count <= 2 { break }
            let kept = Self.statusWords.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: (t as NSString).length), withTemplate: " ")
                .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            if kept.contains(where: \.isLetter) { parts.append(kept) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    /// A study list's status columns ("Enrolled", "Not Applicable"): never part of a title.
    private static let statusWords = Patterns.regex(#"\b(?:enrolled|waitlisted|wait\s*listed|not\s+applicable|open|closed|full|dropped|cancell?ed|approved|pending|change)\b"#)
    /// "20 - Introduction to Language" under "Linguistics": the course number line of a two-line name.
    /// The course title after the number is in title case ("Introduction to Language"), not a step ("Submit the form").
    private static let numberedCourse = Patterns.regex(#"^(\d{1,3}[A-Z]{0,3})\s*[-–—:]\s+[A-Z][A-Za-z]*(?:\s+(?:[A-Z][A-Za-z]*|and|of|to|the|in|for|&|-))*\s*$"#, caseInsensitive: false)
    private static let subjectName = Patterns.regex(#"^[A-Z][A-Za-z&.]*(?:\s+(?:[A-Z][A-Za-z&.]*|and|of|&)){0,4}$"#, caseInsensitive: false)
    /// "Final Exam:", "Midterm 2:": one-time labels that take the course name too ("Linguistics 20 Final Exam").
    /// A title that is an exam ("Midterm 1", "Practical exam", "Final").
    static let examTitle = Patterns.regex(#"^(?:final(?:\s+exam)?|midterm(?:\s+exam)?(?:\s*\d)?|quiz(?:\s*\d+)?|(?:practical|oral|lab|written)\s+exam|exam(?:\s*\d)?)$"#)
    static let examWord = Patterns.regex(#"\b(?:midterm(?:\s+exam)?(?:\s*\d+)?|final\s+exam|quiz\s*\d+|(?:practical|oral)\s+exam)\b(?=\s+(?:is|will\s+be|on|takes?\s+place)\b)"#)
    static let dueLabel = Patterns.regex(#"^\s*(?:due(?:\s+date)?|deadline|submit\s+by)\s*:"#)
    static let examLabel = Patterns.regex(#"^(?:final(?:\s+exam)?|midterm(?:\s+exam)?(?:\s*\d)?|quiz(?:\s*\d+)?)$"#)

    /// The nearest course above a row: a heading, a line with a code ("CS 101 · Fall 2026"), or a two-line name
    /// ("Linguistics" / "20 - Introduction to Language" → "Linguistics 20").
    /// `headingsOnly` (exam lines): only a heading's code or a two-line name, not any line that mentions a code.
    func course(above row: Row, block: Block, allRows: [Row], now: Date, calendar: Calendar, headingsOnly: Bool = false) -> String? {
        func code(_ h: String) -> String? {
            guard let m = Self.courseCode.firstMatch(in: h) else { return nil }
            // Headings only: a course page's heading ("PHY 216 • Signals", "CS 35L Schedule"), not an email subject
            // ("Fwd: PHYS 1B lab cancelled") or a group's name ("CS 31 study group").
            if headingsOnly {
                if Self.replyPrefix.matches(in: h) || Self.subjectLine.matches(in: h) { return nil }
                let rest = (h as NSString).substring(from: NSMaxRange(m.range)).trimmingCharacters(in: .whitespaces)
                if let first = rest.first, first.isLetter, first.isLowercase { return nil }
                if let w = rest.split(separator: " ").dropFirst().first(where: { $0.first?.isLetter == true }),
                   w.first!.isLowercase, !["and", "of", "to", "the", "in", "for", "on", "with", "a"].contains(String(w)) { return nil }
            }
            return h.substring(m.range)
        }
        if let h = block.heading?.clean, let c = code(h) { return c }
        let typical = Self.median(allRows.map(\.size))
        let sorted = allRows.sorted { $0.y < $1.y }.filter { $0.y < row.y }
        func firstCell(_ r: Row) -> String { (r.cells.first?.text ?? r.clean).trimmingCharacters(in: .whitespaces) }
        for i in sorted.indices.reversed() {
            let r = sorted[i]
            guard finder.find(in: Shorthand.expand(r.clean), now: now, calendar: calendar).isEmpty else { continue }
            let first = firstCell(r)
            // The subject is the nearest line above that starts where the number line starts (not a side column).
            if let m = Self.numberedCourse.firstMatch(in: first), let x = r.cells.first?.x,
               let subject = sorted[..<i].last(where: { abs(($0.cells.first?.x ?? -999) - x) < 20 }).map(firstCell),
               Self.subjectName.matches(in: subject) {
                return subject + " " + first.substring(m.range(at: 1))
            }
            // A heading: clearly bigger than the other lines (Vision's sizes wobble a little, so 1.15×).
            if let c = code(r.clean), !headingsOnly || r.size >= 1.15 * typical
                || r.size >= 1.15 * Self.median(allRows.filter { $0.y != r.y }.map(\.size)) { return c }
        }
        return headingsOnly ? nil : block.context.flatMap(code)
    }

    // MARK: Titles

    struct TitleCandidate {
        var text: String
        var confident: Bool
    }

    private static let duePhrases = [
        Patterns.regex(#"(?:^|[.!?]\s+|\n\s*)([^.!?\n]{2,60}?)\s+(?:is|are)\s+due\b"#),
        Patterns.regex(#"\b(?:submit|upload|turn\s+in|hand\s+in)\s+(?:the\s+|your\s+|a\s+)?([^.!?\n]{2,40}?)\s+(?:by|no\s+later\s+than|before)\b"#),
    ]
    private static let pronouns: Set<String> = ["it", "this", "that", "we", "they", "there", "i", "you", "he", "she", "which", "who", "what"]

    private static let patterns: [(NSRegularExpression, Bool)] = [
        (Patterns.regex(#"\b(?:hosting|throwing|holding|having)\s+(?:a|an|the|our)?\s*([^.!?\n]{2,60}?)\s*(?=[.!?\n]|$)"#), false),
        (Patterns.regex(#"\bjoin\s+us\s+(?:for|at)\s+(?:a|an|the|our)?\s*([^.!?\n]{2,60}?)\s*(?=[.!?\n]|$)"#), false),
        (Patterns.regex(#"(?:^|[.!?]\s+)([^.!?\n]{2,60}?)\s+will\s+(?:take\s+place|be\s+held)\b"#), false),
        (Patterns.regex(#"(?:^|[.!?]\s+)([^.!?\n]{2,60}?)\s+(?:is|are)\s+due\b"#), true),
        (Patterns.regex(#"\b(?:submit|upload|turn\s+in|hand\s+in)\s+(?:the\s+|your\s+|a\s+)?([^.!?\n]{2,40}?)\s+(?:by|no\s+later\s+than|before)\b"#), true),
        (Patterns.regex(#"\bdeadline\s+(?:for|to)\s+([^.!?,\n]{2,60}?)\s*(?=[.!?,\n]|$|\s+(?:is|on|by)\b)"#), true),
    ]

    private static let eventWords = Patterns.regex(
        #"\b(?:office hours|final exam|midterm exam|review session|study session|study group|bbq|barbecue|meeting|exam|midterm|final|quiz|workshop|party|social|lecture|discussion|lab|interview|game|concert|dinner|lunch|brunch|breakfast|coffee|class|seminar|session|review|presentation|deadline|appointment|call|practice|rehearsal|show|movie|trivia|meetup|talk|tutoring|recitation|section|webinar|conference|orientation|ceremony|graduation|fair|festival|potluck)\b"#)

    /// Title candidates in the spec's order: largest line, phrase patterns, an event-word phrase, then the sentence.
    /// `wholeBlock: false` when the block has several events: phrase patterns then look only in this event's part.
    func titleCandidates(block: Block, sentence: String, blanked: String, wholeBlock: Bool = true, ownLine: Bool = false) -> [TitleCandidate] {
        var out: [TitleCandidate] = []
        func add(_ raw: String, confident: Bool) {
            if let t = cleanedTitle(raw) { out.append(TitleCandidate(text: t, confident: confident)) }
        }

        // 1. The largest line, if it's clearly larger than the rest (or a big heading just above the block).
        // (Not for stacked item lines: each names itself, the heading stays context.)
        if !ownLine, let heading = block.heading { add(heading.clean, confident: true) }
        if !ownLine, Self.hasLargestLine(block), let largest = block.rows.max(by: { $0.size < $1.size }) { add(largest.clean, confident: true) }
        // 2. Phrase patterns.
        let fullText = (wholeBlock ? block.text : sentence).replacingOccurrences(of: " \n ", with: " ")
        for (pattern, confident) in Self.patterns {
            if let m = pattern.firstMatch(in: fullText) { add(fullText.substring(m.range(at: 1)), confident: confident) }
        }
        // 3. A phrase around an event word ("review session", "Math 27b midterm 2").
        if let phrase = eventPhrase(in: blanked) { add(phrase, confident: false) }
        // 4. What's left of the sentence once the date and place are taken out, or its start.
        add(parser.parse(sentence).title, confident: false)
        add(String(blanked.prefix(40)), confident: false)
        return out
    }

    /// One line in the block is clearly larger than the rest.
    static func hasLargestLine(_ block: Block) -> Bool {
        guard block.rows.count >= 2, let largest = block.rows.max(by: { $0.size < $1.size }) else { return false }
        return largest.size >= 1.35 * median(block.rows.filter { $0.y != largest.y }.map(\.size))
    }

    /// A line or phrase made into a title: dates, labels, a term code ("26F") and a status ("(Open)") taken out.
    func cleanedTitle(_ raw: String) -> String? {
        var words = raw.blanking(finder.find(in: raw).flatMap(\.ranges))
        for pattern in [Self.dateLabel, Self.placeLabel, Self.termCode, Self.status] {
            if let m = pattern.firstMatch(in: words) { words = (words as NSString).replacingCharacters(in: m.range, with: " ") }
        }
        var t = QuickAddParser.cleanTitle(words.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression))
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "!?.,:;- "))
        t = Self.stripStrayWords(t)
        guard t.count >= 2, t.rangeOfCharacter(from: .letters) != nil,
              let first = t.split(separator: " ").first, !Self.pronouns.contains(first.lowercased()) else { return nil }
        if t.count > 60 { t = String(t.prefix(57)).trimmingCharacters(in: .whitespaces) + "…" }
        return Self.tidyCase(t)
    }

    /// "26F MATH 47 …": a term code at the start (26F, 25W, 26S, 26SU…).
    private static let termCode = Patterns.regex(#"^\s*\d{2}(?:F|W|S|SU|SP|FA|WI)\s+(?=\S)"#)
    /// "… (Open)" / "(Closed)" at the end, also cut short by the reader ("(Open", "(Open).").
    private static let status = Patterns.regex(#"\s*\((?:open|closed|completed|submitted|missing|late)\b\)?[.\s]*$"#)

    /// Extends an event word to its neighbouring nouns, adjectives and numbers (stopping at gaps left by dates).
    private static let kindNouns: Set<String> = ["quiz", "workshop", "session", "interview", "lab", "class", "seminar", "exam",
        "assignment", "group", "lecture", "discussion", "review", "test", "practice", "tutorial", "clinic", "circle"]
    private static let actionWords: Set<String> = ["having", "getting", "going", "attending", "skipping", "missing", "doing", "taking",
        "making", "grabbing", "hosting", "throwing", "holding", "joining", "starting", "finishing", "eating", "bringing", "planning",
        "leaving", "coming", "meeting", "moving", "rescheduling", "cancelling", "canceling", "booking", "seeing", "visiting"]

    func eventPhrase(in text: String) -> String? {
        guard let m = Self.eventWords.firstMatch(in: text) else { return nil }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        // English, said up front: guessing the language of a short line ("Midterm 1:") can load another language's
        // model on first use (50–100 ms) and tag the words wrongly.
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
        var tokens: [(range: Range<String.Index>, tag: NLTag?)] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation]) { tag, range in
            tokens.append((range, tag))
            return true
        }
        guard let wordRange = Range(m.range, in: text),
              let first = tokens.firstIndex(where: { $0.range.overlaps(wordRange) }),
              let last = tokens.lastIndex(where: { $0.range.overlaps(wordRange) }) else { return text.substring(m.range) }
        let joinable: Set<NLTag> = [.noun, .adjective, .number, .otherWord]
        // Chat filler is never part of a title ("nvm quiz is thursday" → "Quiz").
        func filler(_ i: Int) -> Bool { Self.fillerWords.contains(text[tokens[i].range].lowercased()) }
        func adjacent(_ a: Range<String.Index>, _ b: Range<String.Index>) -> Bool {
            text[a.upperBound..<b.lowerBound].allSatisfy { $0 == " " } && text.distance(from: a.upperBound, to: b.lowerBound) <= 1
        }
        func isNumberLike(_ word: Substring) -> Bool { word.range(of: #"^\d{1,3}[a-zA-Z]?$"#, options: .regularExpression) != nil }
        var lo = first, hi = last
        // "Reading quiz", "Writing workshop", "Coding interview": an -ing word naming the kind joins (the tagger calls it a
        // verb), not an action ("having dinner", "attending lecture"). Owner 2026-12-06.
        func kindWord(_ i: Int) -> Bool {
            let w = text[tokens[i].range].lowercased()
            // Only before a class or task word ("cooking dinner" is an activity, not a kind of dinner: review 2026-12-06).
            let eventWord = text[tokens[first].range].lowercased()
            return tokens[i].tag == .verb && w.count > 5 && w.hasSuffix("ing") && !Self.actionWords.contains(w)
                && Self.kindNouns.contains(eventWord)
        }
        while lo > 0, lo > first - 3, let tag = tokens[lo - 1].tag, joinable.contains(tag) || kindWord(lo - 1), !filler(lo - 1),
              adjacent(tokens[lo - 1].range, tokens[lo].range) { lo -= 1 }
        // "No class", "no lecture": the "no" changes the meaning, so it stays.
        if lo > 0, text[tokens[lo - 1].range].lowercased() == "no", adjacent(tokens[lo - 1].range, tokens[lo].range) { lo -= 1 }
        while hi + 1 < tokens.count, hi < last + 2, let tag = tokens[hi + 1].tag,
              tag == .number || tag == .noun || isNumberLike(text[tokens[hi + 1].range]),  // "Midterm 1:" ("1" isn't always tagged)
              adjacent(tokens[hi].range, tokens[hi + 1].range) { hi += 1 }
        return String(text[tokens[lo].range.lowerBound..<tokens[hi].range.upperBound])
    }

    private static let fillerWords: Set<String> = [
        "nvm", "ok", "okay", "btw", "lol", "fyi", "pls", "plz", "please", "hey", "hi", "hello", "yeah", "yes",
        "also", "so", "reminder", "update", "updated", "new", "omg", "ngl", "tbh", "idk", "ya", "yo", "guys", "all",
    ]

    private static let leadingStray = Patterns.regex(#"^(?:(?:then|also|and|plus|next)\b[\s,]*)+"#)
    /// Linking verbs and "happens"-type verbs left before a date: "presentations are", "lab 6 meets", "class starts".
    private static let trailingStray = Patterns.regex(
        #"(?:\s+(?:is|are|will\s+be|was|were|meets|meet|starts|start|begins|begin|happens|takes\s+place|is\s+held|are\s+held))+$"#)

    /// "then gym" → "gym", "presentations are" → "presentations", "lab 6 meets" → "lab 6": words left over from a sentence.
    static func stripStrayWords(_ t: String) -> String {
        var t = t
        for pattern in [leadingStray, trailingStray] {
            if let m = pattern.firstMatch(in: t), m.range.length < (t as NSString).length {
                t = (t as NSString).replacingCharacters(in: m.range, with: "")
            }
        }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: "!?.,:;- "))
    }

    /// "WINTER SOCIAL" → "Winter Social"; otherwise only the first letter is raised.
    static func tidyCase(_ t: String) -> String {
        let letters = t.filter(\.isLetter)
        if letters.count > 3, letters.allSatisfy(\.isUppercase) {
            let words = t.split(separator: " ")
            return words.indices.map { i in
                let w = words[i]
                if w.contains(where: \.isNumber) { return String(w) }  // "M73A", "27B", "1F"
                // "DIS 3A", "LEC 1": a section word before its number stays as written.
                if DateFinder.sectionWords.contains(w.lowercased()), i + 1 < words.count, words[i + 1].contains(where: \.isNumber) { return String(w) }
                return w.prefix(1) + w.dropFirst().lowercased()
            }.joined(separator: " ")
        }
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    // MARK: Notes

    /// The line that marks notes as captured text (kept as-is in the popup).
    public static let capturedMarker = "\n\nCaptured with Speedate on "

    static func notes(_ text: String, now: Date, reference: ReferenceTime?) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE MMM d, yyyy 'at' h:mm a"
        var s = "\(text)\(capturedMarker)\(f.string(from: now))"
        if let reference { s += "\nDates read as of \(f.string(from: reference.date)) (from “\(reference.source)”)" }
        return s
    }
}
