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

    public var best: CapturedEvent? { bestIndex.map { events[$0] } }
}

/// Turns the lines read from a screenshot into events, with the spec's rules (no AI):
/// rows → blocks, sent/posted times as the reference date, one event per date, then title, place and notes.
public final class CaptureExtractor: @unchecked Sendable {  // only constants after init: safe to share between threads
    private let finder: DateFinder
    private let parser: QuickAddParser

    public init(finder: DateFinder = DateFinder()) {
        self.finder = finder
        parser = QuickAddParser(finder: finder)
    }

    public func extract(_ lines: [OCRLine], now: Date = Date(), calendar: Calendar = .current) -> CaptureResult {
        let lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return CaptureResult(events: [], bestIndex: nil, hasText: false, undated: nil) }

        let rows = Self.rows(from: lines)
        let typicalHeight = Self.median(rows.map(\.height))
        // Everything captured, top to bottom (blank line at each gap): it all goes into notes, so nothing is lost.
        var allText = ""
        for (i, row) in rows.enumerated() {
            if i > 0 { allText += row.y - rows[i - 1].maxY > 0.75 * typicalHeight ? "\n\n" : "\n" }
            allText += row.text
        }

        // Walk top to bottom: standalone timestamps ("Yesterday 9:41 PM", "Sent: …") separate blocks and set
        // the reference for what follows; other rows are grouped into blocks by the gaps between them.
        var blocks: [Block] = []
        var allTimestamps: [ReferenceTime] = []
        var lastTimestamp: ReferenceTime?
        var current: Block?
        for row in rows {
            if let stamp = standaloneTimestamp(row.text, now: now, calendar: calendar) {
                if let c = current { blocks.append(c); current = nil }
                lastTimestamp = stamp
                allTimestamps.append(stamp)
                continue
            }
            var row = row
            let inline = inlineTimestamps(in: row.text, now: now, calendar: calendar)
            row.clean = row.text.blanking(inline.ranges)
            allTimestamps += inline.stamps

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
        }

        // A list is one event per line, each with its own title and date, so a date never takes the next line's time:
        // every line has its own day, and either every line has its own time or none does
        // ("Midterm 1: 11:00 am – 11:50 am Friday, October 23" / "Final exam: 11:30 am – 2:30 pm Monday, December 7").
        // Anything else (a flyer's "Friday, December 4" above "7–10 PM", a paragraph that wraps) joins across lines.
        // A list can sit inside a bigger block (a heading above, a paragraph below): only its run of dated lines splits.
        blocks = blocks.flatMap { block -> [Block] in
            guard block.rows.count >= 2 else { return [block] }
            let found = block.rows.map { finder.find(in: Shorthand.expand($0.clean), now: now, calendar: calendar) }
            let hasDay = found.map { $0.contains(where: \.hasDay) }
            let timed = found.map { $0.contains(where: \.hasTime) }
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
                let consistent = run.allSatisfy { timed[$0] } || !run.contains { timed[$0] }
                if run.count >= 2 && consistent {
                    flush()
                    out += run.map { Block(rows: [block.rows[$0]], reference: block.reference, heading: block.heading) }
                    i = j
                } else {
                    pending.append(contentsOf: block.rows[i..<max(j, i + 1)])
                    i = max(j, i + 1)
                }
            }
            flush()
            return out
        }

        // A block with no timestamp above it uses the latest one in the capture, if any.
        let latest = allTimestamps.max { $0.date < $1.date }
        for i in blocks.indices where blocks[i].reference == nil { blocks[i].reference = latest }

        var events: [CapturedEvent] = []
        for block in blocks {
            for event in self.events(in: block, allText: allText, now: now, calendar: calendar)
            where !events.contains(where: { $0.draft.start == event.draft.start && $0.draft.title == event.draft.title }) {
                events.append(event)
            }
        }

        let best = events.firstIndex { !$0.isPast } ?? (events.isEmpty ? nil : 0)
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
        return CaptureResult(events: events, bestIndex: best, hasText: true, undated: undated)
    }

    // MARK: Rows and blocks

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
        /// Rows joined into one line of text, with timestamps removed (dates are found in this).
        var text: String { rows.map(\.clean).joined(separator: " \n ") }
        var originalText: String { rows.map(\.text).joined(separator: "\n") }
    }

    /// Lines at the same height (table cells, two columns) become one row, read left to right.
    static func rows(from lines: [OCRLine]) -> [Row] {
        var rows: [[OCRLine]] = []
        for line in lines.sorted(by: { $0.y < $1.y }) {
            if let i = rows.firstIndex(where: { row in
                row.contains { other in
                    let overlap = min(line.maxY, other.maxY) - max(line.y, other.y)
                    return overlap >= 0.5 * min(line.height, other.height)
                }
            }) {
                rows[i].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { cells in
            let sorted = cells.sorted { $0.x < $1.x }
            let text = sorted.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: "   ")
            return Row(cells: sorted, text: text, clean: text, y: sorted.map(\.y).min()!, maxY: sorted.map(\.maxY).max()!,
                       height: sorted.map(\.height).max()!)
        }.sorted { $0.y < $1.y }
    }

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
    private static let ignoredStampWords = Patterns.regex(#"\b(?:last\s+modified|©|copyright|since)(?:\s+on)?\s*:?\s*"#)

    /// A row that is only a timestamp: a chat separator ("Yesterday 9:41 PM", "Mon 3:12 PM", "Sat Nov 28")
    /// or an email header ("Sent: Monday, November 23, 2026 3:02 PM").
    func standaloneTimestamp(_ text: String, now: Date, calendar: Calendar) -> ReferenceTime? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let m = Self.headerStamp.firstMatch(in: trimmed) {
            let rest = trimmed.substring(m.range(at: 1))
            guard let hit = finder.find(in: rest, now: now, calendar: calendar).first else { return nil }
            return ReferenceTime(date: pastTime(hit, now: now, calendar: calendar), source: trimmed, hasTime: hit.hasTime)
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
    func inlineTimestamps(in text: String, now: Date, calendar: Calendar) -> (ranges: [NSRange], stamps: [ReferenceTime]) {
        var ranges: [NSRange] = []
        var stamps: [ReferenceTime] = []
        let hits = finder.find(in: text, now: now, calendar: calendar)
        for (pattern, isReference) in [(Self.stampWords, true), (Self.ignoredStampWords, false)] {
            for m in pattern.allMatches(in: text) {
                let end = NSMaxRange(m.range)
                guard let hit = hits.first(where: { h in
                    let start = h.ranges.map(\.location).min() ?? 0
                    return start >= end && start <= end + 2
                }) else { continue }
                ranges.append(m.range)
                ranges += hit.ranges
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

    private func events(in block: Block, allText: String, now: Date, calendar: Calendar) -> [CapturedEvent] {
        let reference = block.reference
        let readAt = reference?.date ?? now
        let text = Shorthand.expand(block.text)
        let hits = finder.find(in: text, now: readAt, calendar: calendar)
        let allDateRanges = hits.flatMap(\.ranges)
        let blanked = text.blanking(allDateRanges)

        return hits.map { hit in
            let sentenceRange = Self.part(of: Self.sentence(containing: hit.ranges[0], in: text), for: hit, among: hits, in: text)
            let sentence = text.substring(sentenceRange)
            let isDeadline = Patterns.deadline.matches(in: sentence)

            var draft = EventDraft()
            var when = QuickAddParser.when(from: hit, isDeadline: isDeadline, calendar: calendar)
            if reference == nil && hit.isRelative { when.confidence = .guess }  // no written-at time: "friday" is a guess
            draft.apply(when)

            let blankedSentence = blanked.substring(sentenceRange)
            if let title = titleCandidates(block: block, sentence: sentence, blanked: blankedSentence, wholeBlock: hits.count == 1).first {
                draft.title = title.text
                draft.titleConfidence = title.confident ? .confident : .guess
            }
            // "both in …" / "all in …" / "each in …" gives every event in the sentence that place; otherwise the place
            // in the event's own part; the whole block's only when it has just this one event.
            let fullSentence = blanked.substring(Self.sentence(containing: hit.ranges[0], in: text))
            let shared = Self.sharedPlace.firstMatch(in: fullSentence).flatMap { m in
                LocationFinder.find(in: (fullSentence as NSString).substring(from: m.range(at: 1).location))  // from "in …"
            }
            if let place = shared ?? LocationFinder.find(in: blankedSentence) ?? (hits.count == 1 ? LocationFinder.find(in: blanked) : nil) {
                draft.location = place.value
                draft.locationConfidence = place.confidence
            }
            draft.notes = Self.notes(allText, now: now, reference: reference)

            let end = draft.end ?? draft.start ?? now
            let isPast = when.isAllDay ? end < calendar.startOfDay(for: now) : end < now
            return CapturedEvent(draft: draft, isPast: isPast, reference: reference)
        }
    }

    private static let sentenceBreak = Patterns.regex(#"[.!?](?=\s|$)"#)
    private static let sharedPlace = Patterns.regex(#"\b(?:both|all|each)\s+((?:in|at)\b)"#)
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

    // MARK: Titles

    struct TitleCandidate {
        var text: String
        var confident: Bool
    }

    private static let pronouns: Set<String> = ["it", "this", "that", "we", "they", "there", "i", "you", "he", "she", "which", "who", "what"]

    private static let patterns: [(NSRegularExpression, Bool)] = [
        (Patterns.regex(#"\b(?:hosting|throwing|holding|having)\s+(?:a|an|the|our)?\s*([^.!?\n]{2,60}?)\s*(?=[.!?\n]|$)"#), false),
        (Patterns.regex(#"\bjoin\s+us\s+(?:for|at)\s+(?:a|an|the|our)?\s*([^.!?\n]{2,60}?)\s*(?=[.!?\n]|$)"#), false),
        (Patterns.regex(#"(?:^|[.!?]\s+)([^.!?\n]{2,60}?)\s+will\s+(?:take\s+place|be\s+held)\b"#), false),
        (Patterns.regex(#"(?:^|[.!?]\s+)([^.!?\n]{2,60}?)\s+(?:is|are)\s+due\b"#), true),
        (Patterns.regex(#"\bdeadline\s+(?:for|to)\s+([^.!?,\n]{2,60}?)\s*(?=[.!?,\n]|$|\s+(?:is|on|by)\b)"#), true),
    ]

    private static let eventWords = Patterns.regex(
        #"\b(?:office hours|final exam|midterm exam|review session|study session|study group|bbq|barbecue|meeting|exam|midterm|final|quiz|workshop|party|social|lecture|discussion|lab|interview|game|concert|dinner|lunch|brunch|breakfast|coffee|class|seminar|session|review|presentation|deadline|appointment|call|practice|rehearsal|show|movie|trivia|meetup|talk|tutoring|recitation|section|webinar|conference|orientation|ceremony|graduation|fair|festival|potluck)\b"#)

    /// Title candidates in the spec's order: largest line, phrase patterns, an event-word phrase, then the sentence.
    /// `wholeBlock: false` when the block has several events: phrase patterns then look only in this event's part.
    func titleCandidates(block: Block, sentence: String, blanked: String, wholeBlock: Bool = true) -> [TitleCandidate] {
        var out: [TitleCandidate] = []
        func add(_ raw: String, confident: Bool) {
            let words = raw.blanking(finder.find(in: raw).flatMap(\.ranges))
            var t = QuickAddParser.cleanTitle(words.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression))
            t = t.trimmingCharacters(in: CharacterSet(charactersIn: "!?.,:;- "))
            t = Self.stripStrayWords(t)
            guard t.count >= 2, t.rangeOfCharacter(from: .letters) != nil,
                  let first = t.split(separator: " ").first, !Self.pronouns.contains(first.lowercased()) else { return }
            if t.count > 60 { t = String(t.prefix(57)).trimmingCharacters(in: .whitespaces) + "…" }
            out.append(TitleCandidate(text: Self.tidyCase(t), confident: confident))
        }

        // 1. The largest line, if it's clearly larger than the rest (or a big heading just above the block).
        if let heading = block.heading { add(heading.clean, confident: true) }
        if block.rows.count >= 2, let largest = block.rows.max(by: { $0.size < $1.size }) {
            let others = block.rows.filter { $0.y != largest.y }.map(\.size)
            if largest.size >= 1.35 * Self.median(others) { add(largest.clean, confident: true) }
        }
        // 2. Phrase patterns.
        let fullText = (wholeBlock ? block.text : sentence).replacingOccurrences(of: " \n ", with: " ")
        for (pattern, confident) in Self.patterns {
            if let m = pattern.firstMatch(in: fullText) { add(fullText.substring(m.range(at: 1)), confident: confident) }
        }
        // 3. A phrase around an event word ("review session", "Math 33a midterm 2").
        if let phrase = eventPhrase(in: blanked) { add(phrase, confident: false) }
        // 4. What's left of the sentence once the date and place are taken out, or its start.
        add(parser.parse(sentence).title, confident: false)
        add(String(blanked.prefix(40)), confident: false)
        return out
    }

    /// Extends an event word to its neighbouring nouns, adjectives and numbers (stopping at gaps left by dates).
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
        while lo > 0, lo > first - 3, let tag = tokens[lo - 1].tag, joinable.contains(tag), !filler(lo - 1), adjacent(tokens[lo - 1].range, tokens[lo].range) { lo -= 1 }
        while hi + 1 < tokens.count, hi < last + 2, let tag = tokens[hi + 1].tag,
              tag == .number || tag == .noun || isNumberLike(text[tokens[hi + 1].range]),  // "Midterm 1:" ("1" isn't always tagged)
              adjacent(tokens[hi].range, tokens[hi + 1].range) { hi += 1 }
        return String(text[tokens[lo].range.lowerBound..<tokens[hi].range.upperBound])
    }

    private static let fillerWords: Set<String> = [
        "nvm", "ok", "okay", "btw", "lol", "fyi", "pls", "plz", "please", "hey", "hi", "hello", "yeah", "yes", "no",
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
            return t.split(separator: " ").map { w in
                w.count <= 3 && w.contains(where: \.isNumber) ? String(w) : w.prefix(1) + w.dropFirst().lowercased()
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
