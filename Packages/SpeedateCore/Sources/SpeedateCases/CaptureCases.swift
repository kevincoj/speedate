import Foundation
import SpeedateCore

/// The capture example table (tests/capture-cases.txt): screen text laid out like a screenshot, plus what should be found.
///
/// Format (one case per "===" header):
///
///     === BBQ paragraph
///     now: Tue Dec 1 2026 10:00 AM
///     wrap: cells                    ← optional: " / " stacks lines inside " | " table cells only
///     text:
///     [28] BIG TITLE LINE            ← [n] sets the line height (default 16)
///     A normal line
///     Week 10 | Tue Dec 8 | Final    ← " | " splits table cells
///                                    ← a blank line is a gap (new block)
///     expect:
///     events: 1
///     best: Title | Sun Dec 6 12:00 PM–3:00 PM (guess) | Sunset Park
///     event 2: Title | when | place
///     reference: Posted Nov 28       ← part of the text it was read from, or "none"
///     past: 0                        ← how many events are already over
///     no text                        ← nothing readable at all
///     undated: Title                 ← text but no date: the popup's guessed title
///     notes: X / notes not: X        ← the best event's notes hold (or leave out) X; "event 2 notes: X" for others
public enum CaptureCases {
    public struct Case {
        public var name: String
        public var line: Int
        public var now: Date
        public var text: [String]
        public var expect: [String]
        public var style: String = ""
        public var wrapCells: Bool = false
    }

    public struct Result {
        public var testCase: Case
        public var got: [String]
        public var mismatches: [String]
        public var passed: Bool { mismatches.isEmpty }
    }

    public static var defaultFile: URL {
        CaseTable.defaultFile.deletingLastPathComponent().appendingPathComponent("capture-cases.txt")
    }

    public static func load(_ url: URL = defaultFile) throws -> [Case] {
        try parse(String(contentsOf: url, encoding: .utf8))
    }

    public static func parse(_ text: String) throws -> [Case] {
        var cases: [Case] = []
        var current: Case?
        var section = ""
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = CaseTable.timeZone
        f.dateFormat = "EEE MMM d yyyy h:mm a"
        for (i, raw) in text.components(separatedBy: .newlines).enumerated() {
            if raw.hasPrefix("===") {
                if let c = current { cases.append(c) }
                current = Case(name: raw.dropFirst(3).trimmingCharacters(in: .whitespaces), line: i + 1,
                               now: CaseTable.now, text: [], expect: [])
                section = ""
                continue
            }
            guard current != nil else { continue }
            if raw.hasPrefix("#") { continue }
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("now:") {
                let stamp = t.dropFirst(4).trimmingCharacters(in: .whitespaces)
                guard let d = f.date(from: stamp) else {
                    throw NSError(domain: "CaptureCases", code: 1, userInfo: [NSLocalizedDescriptionKey: "Line \(i + 1): can't read “\(stamp)”"])
                }
                current!.now = d
            } else if section.isEmpty, t.hasPrefix("style:") {
                let style = t.dropFirst(6).trimmingCharacters(in: .whitespaces)
                guard style == "terminal" else {
                    throw NSError(domain: "CaptureCases", code: 1, userInfo: [NSLocalizedDescriptionKey: "Line \(i + 1): unknown capture style “\(style)”"])
                }
                current!.style = style
            } else if section.isEmpty, t.hasPrefix("wrap:") {
                let wrap = t.dropFirst(5).trimmingCharacters(in: .whitespaces)
                guard wrap == "cells" else {
                    throw NSError(domain: "CaptureCases", code: 1, userInfo: [NSLocalizedDescriptionKey: "Line \(i + 1): unknown capture wrapping “\(wrap)”"])
                }
                current!.wrapCells = true
            } else if t == "text:" {
                section = "text"
            } else if t == "expect:" {
                section = "expect"
            } else if section == "text" {
                current!.text.append(raw)
            } else if section == "expect", !t.isEmpty {
                current!.expect.append(t)
            }
        }
        if let c = current { cases.append(c) }
        // Trailing blank lines aren't gaps.
        for i in cases.indices {
            while cases[i].text.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { cases[i].text.removeLast() }
        }
        return cases
    }

    /// Lays the text out like a screenshot: lines top to bottom, cells left to right, blank lines as gaps.
    /// With `wrapCells`, " / " in a table cell means a line break at 1.25× line spacing;
    /// shorter cells are vertically centred within the row, as in a web table.
    public static func layout(_ text: [String], wrapCells: Bool = false) -> [OCRLine] {
        var lines: [OCRLine] = []
        var y = 20.0
        for raw in text {
            var s = raw.trimmingCharacters(in: .whitespaces)
            if s.isEmpty { y += 24; continue }
            var height = 16.0
            if s.hasPrefix("["), let close = s.firstIndex(of: "]"), let h = Double(s[s.index(after: s.startIndex)..<close]) {
                height = h
                s = s[s.index(after: close)...].trimmingCharacters(in: .whitespaces)
            }
            let cells = s.components(separatedBy: " | ").map { cell in
                wrapCells && s.contains(" | ") ? cell.components(separatedBy: " / ") : [cell]
            }
            let pitch = height * 1.25
            let rowHeight = height + Double((cells.map(\.count).max() ?? 1) - 1) * pitch
            var x = 20.0
            for cell in cells {
                let cellHeight = height + Double(cell.count - 1) * pitch
                let top = y + (rowHeight - cellHeight) / 2
                let w = cell.map { Double($0.count) * height * 0.5 }.max() ?? 0
                for (index, text) in cell.enumerated() {
                    lines.append(OCRLine(text: text, x: x, y: top + Double(index) * pitch,
                                         width: Double(text.count) * height * 0.5, height: height))
                }
                x += max(w + 40, 180)
            }
            y += rowHeight + 4
        }
        return lines
    }

    public static func run(_ cases: [Case], read: (Case) -> [OCRLine] = { layout($0.text, wrapCells: $0.wrapCells) }) -> [Result] {
        let extractor = CaptureExtractor()
        return cases.map { c in
            let result = extractor.extract(read(c), now: c.now, calendar: CaseTable.calendar)
            return check(c, result)
        }
    }

    public static func check(_ c: Case, _ result: CaptureResult) -> Result {
        var result = result
        var got: [String] = []
        var bad: [String] = []
        func event(_ e: CapturedEvent) -> String {
            let d = e.draft
            let place = d.location.isEmpty ? "—" : d.location
            return "\(d.title.isEmpty ? "—" : d.title) | \(CaseTable.describe(d)) | \(place) | \(CaseTable.describeRepeat(d))"
                + (e.startsUnticked ? " (unticked)" : "")
        }
        if !result.hasText { got.append("no text") }
        for (i, e) in result.events.enumerated() {
            got.append("\(i == result.bestIndex ? "best" : "event \(i + 1)"): \(event(e))\(e.isPast ? " (past)" : "")")
        }
        if let u = result.undated { got.append("undated: \(u.title.isEmpty ? "—" : u.title)") }
        let ref = result.best?.reference
        got.append("reference: \(ref.map { "\($0.source) → \(stamp($0.date))" } ?? "none")")

        for line in c.expect {
            let lower = line.lowercased()
            // "notes not: X" (best event) / "event 2 notes: X" / "event 2 notes not: X": what an event's notes hold or leave out.
            if let m = line.range(of: #"^(?i)(?:event\s+(\d+)\s+)?notes(\s+not)?:"#, options: .regularExpression),
               lower.hasPrefix("event ") || lower.hasPrefix("notes not:") {
                let head = String(line[m])
                let want = line[m.upperBound...].trimmingCharacters(in: .whitespaces)
                let n = head.split(separator: " ").dropFirst().first.flatMap { Int($0) }
                let event = n.map { result.events.indices.contains($0 - 1) ? result.events[$0 - 1] : nil } ?? result.best
                guard let event else { bad.append("no event for “\(head)”"); continue }
                let has = squash(event.draft.notes).contains(squash(want))
                let negated = head.lowercased().hasSuffix(" not:")
                if has == negated { bad.append("\(head) “\(want)”") }
                continue
            }
            if lower.hasPrefix("questions:") {
                let want = line.dropFirst(10).trimmingCharacters(in: .whitespaces).lowercased()
                let got = result.questions.map { $0 == .termStart ? "week" : $0.rawValue }.joined(separator: ", ")
                if got != (want == "none" ? "" : want) { bad.append("questions: expected \(want), got \(got.isEmpty ? "none" : got)") }
                continue
            }
            if lower.hasPrefix("unknown:") {
                let raw = line.dropFirst(8).trimmingCharacters(in: .whitespaces)
                let want = Set(raw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) })
                let got = Set(result.events.indices.filter { result.events[$0].isUnknown }.map { $0 + 1 })
                if got != want { bad.append("unknown: expected \(want.sorted()), got \(got.sorted())") }
                continue
            }
            if lower.hasPrefix("suggests:") {
                // "suggests: none", "suggests: week none", "suggests: from Sun Dec 6 2026", "suggests: year 2026"
                let rest = line.dropFirst(9).trimmingCharacters(in: .whitespaces)
                func shown(_ q: PageQuestion) -> String {
                    switch result.suggestions[q] {
                    case .termStart(let d)?, .from(let d)?:
                        let f = DateFormatter()
                        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = CaseTable.timeZone; f.dateFormat = "EEE MMM d yyyy"
                        return f.string(from: d)
                    case .year(let y)?: return String(y)
                    case nil: return "none"
                    }
                }
                if rest.lowercased() == "none" {
                    if !result.suggestions.isEmpty { bad.append("suggests: expected none, got \(result.suggestions.keys.map { "\($0.rawValue) \(shown($0))" })") }
                } else {
                    let name = rest.lowercased().split(separator: " ").first
                    let q: PageQuestion = name == "from" ? .from : name == "year" ? .year : .termStart
                    let want = rest.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
                    if shown(q) != want { bad.append("suggests \(q == .termStart ? "week" : q.rawValue): expected \(want), got \(shown(q))") }
                }
                continue
            }
            if lower.hasPrefix("answer:") {
                let rest = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
                if rest.lowercased().hasPrefix("year "), let y = Int(rest.dropFirst(5).trimmingCharacters(in: .whitespaces)) {
                    result = result.answering(.year(y), now: c.now, calendar: CaseTable.calendar)
                } else if rest.lowercased().hasPrefix("week ") || rest.lowercased().hasPrefix("from ") {
                    let f = DateFormatter()
                    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = CaseTable.timeZone; f.dateFormat = "EEE MMM d yyyy"
                    guard let day = f.date(from: String(rest.dropFirst(5)).trimmingCharacters(in: .whitespaces)) else { bad.append("can't read “\(line)”"); continue }
                    let answer: PageAnswer = rest.lowercased().hasPrefix("from ") ? .from(day) : .termStart(day)
                    result = result.answering(answer, now: c.now, calendar: CaseTable.calendar)
                } else { bad.append("can't read “\(line)”") }
                got.append("(after \(line))")
                for (i, e) in result.events.enumerated() { got.append("event \(i + 1): \(event(e))\(e.isPast ? " (past)" : "")") }
                continue
            }
            if lower == "no text" {
                if result.hasText { bad.append("expected no text") }
            } else if lower.hasPrefix("events:") {
                let n = Int(line.dropFirst(7).trimmingCharacters(in: .whitespaces)) ?? -1
                if result.events.count != n { bad.append("events: expected \(n), got \(result.events.count)") }
            } else if lower.hasPrefix("repeating:") {
                let n = Int(line.dropFirst(10).trimmingCharacters(in: .whitespaces)) ?? -1
                let got = result.events.filter { $0.draft.repeats != nil }.count
                if got != n { bad.append("repeating: expected \(n), got \(got)") }
            } else if lower.hasPrefix("unticked:") {
                let want = Set(line.dropFirst(9).split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) })
                let got = Set(result.events.indices.filter { result.events[$0].startsUnticked }.map { $0 + 1 })
                if got != want { bad.append("unticked: expected \(want.sorted()), got \(got.sorted())") }
            } else if lower.hasPrefix("past:") {
                let n = Int(line.dropFirst(5).trimmingCharacters(in: .whitespaces)) ?? -1
                let past = result.events.filter(\.isPast).count
                if past != n { bad.append("past: expected \(n), got \(past)") }
            } else if lower.hasPrefix("best:") {
                guard let b = result.best else { bad.append("no best event"); continue }
                if let why = matches(String(line.dropFirst(5)), b.draft) { bad.append("best \(why)") }
            } else if lower.hasPrefix("event "), let colon = line.firstIndex(of: ":"),
                      let n = Int(line[line.index(line.startIndex, offsetBy: 6)..<colon].trimmingCharacters(in: .whitespaces)) {
                guard result.events.indices.contains(n - 1) else { bad.append("no event \(n)"); continue }
                if let why = matches(String(line[line.index(after: colon)...]), result.events[n - 1].draft) { bad.append("event \(n) \(why)") }
            } else if lower.hasPrefix("reference:") {
                let want = line.dropFirst(10).trimmingCharacters(in: .whitespaces)
                if want.lowercased() == "none" {
                    if ref != nil { bad.append("reference: expected none") }
                } else if !(ref.map { squash($0.source).contains(squash(want)) } ?? false) {
                    bad.append("reference: expected “\(want)”")
                }
            } else if lower.hasPrefix("notes:") {
                let want = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                let notes = result.best?.draft.notes ?? result.undated?.notes ?? ""
                if !squash(notes).contains(squash(want)) { bad.append("notes: missing “\(want)”") }
            } else if lower.hasPrefix("undated:") {
                let want = line.dropFirst(8).trimmingCharacters(in: .whitespaces)
                guard let u = result.undated else { bad.append("expected undated"); continue }
                if want != "*" && u.title != want { bad.append("undated title") }
            } else {
                bad.append("can't read expectation “\(line)”")
            }
        }
        return Result(testCase: c, got: got, mismatches: bad)
    }

    /// "Title | when | place" with * for "any"; when uses the phrase table's notation (with (guess)/(sure)).
    static func matches(_ spec: String, _ d: EventDraft) -> String? {
        let parts = spec.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count > 0, parts[0] == "-" { if !d.title.isEmpty { return "title" } }  // "-" = no title
        else if parts.count > 0, parts[0] != "*", !CaseTable.glob(parts[0], d.title) { return "title" }
        if parts.count > 1, parts[1] != "*", !CaseTable.whenMatches(expected: parts[1], got: CaseTable.describe(d)) { return "when" }
        if parts.count > 2, parts[2] != "*" {
            let want = parts[2] == "-" ? "" : parts[2]
            if d.location != want { return "location" }
        }
        if parts.count > 3, parts[3] != "*", parts[3] != CaseTable.describeRepeat(d) { return "repeats" }
        return nil
    }

    /// Compares text the way it reads, ignoring spaces and case ("9:12AM" = "9:12 AM").
    static func squash(_ s: String) -> String { s.lowercased().filter { !$0.isWhitespace } }

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = CaseTable.timeZone
        f.dateFormat = "EEE MMM d h:mm a"
        return f.string(from: d)
    }

    public static func report(_ results: [Result], heading: String = "Capture cases") -> String {
        var out = [heading, ""]
        for r in results {
            out.append(" \(r.passed ? "PASS" : "FAIL") \(r.testCase.name)  (line \(r.testCase.line))")
            if !r.passed {
                for e in r.testCase.expect { out.append("        want  \(e)") }
                for g in r.got { out.append("        got   \(g)") }
                out.append("        ✗ \(r.mismatches.joined(separator: "; "))")
            }
        }
        let failed = results.filter { !$0.passed }
        out.append("")
        out.append("\(heading): \(results.count - failed.count)/\(results.count) passed"
                   + (failed.isEmpty ? "" : " · FAILED: " + failed.map(\.testCase.name).joined(separator: ", ")))
        return out.joined(separator: "\n")
    }
}
