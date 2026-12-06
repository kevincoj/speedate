import Foundation
import SpeedateCore

/// Runs the phrase table (tests/parser-cases.txt) against a fixed "now" and reports expected vs. got.
public enum CaseTable {
    public static let timeZone = TimeZone(identifier: "America/Los_Angeles")!

    public static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }

    /// Mon Nov 30, 2026, 9:00 PM.
    public static var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 21))!
    }

    public static var defaultFile: URL {
        // Packages/SpeedateCore/Sources/SpeedateCases/CaseTable.swift → repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tests/parser-cases.txt")
    }

    public struct Case {
        public var line: Int
        public var phrase: String
        public var strict: Bool
        public var title: String?
        public var when: String?
        public var location: String?
        /// Repeating, e.g. "weekly Mon Wed Fri until Wed Feb 10 2027 (guess)"; "-" = must not repeat.
        public var repeats: String?
        /// A row-specific "now", written "[now Tue Dec 1 2026 12:45 AM] phrase".
        public var now: Date?
        /// "[move Title · Tue Dec 1 7:00 PM–8:00 PM] tmr at 9": the event being moved; the phrase is what's typed after "to".
        public var moving: CalendarEvent?
        /// The phrase as written in the table (with any [now …] prefix), for the report.
        public var label: String
    }

    public struct Result {
        public var testCase: Case
        public var gotTitle: String
        public var gotWhen: String
        public var gotLocation: String
        public var gotRepeats: String = "-"
        public var mismatches: [String]
        public var passed: Bool { mismatches.isEmpty }

        public var got: String {
            "\(gotTitle.isEmpty ? "—" : gotTitle) · \(gotWhen) · \(gotLocation.isEmpty ? "—" : gotLocation)"
                + (testCase.repeats == nil && gotRepeats == "-" ? "" : " · repeats: \(gotRepeats)")
        }
        public var expected: String {
            let t = testCase.title.map { $0 == "*" ? "(any title)" : ($0 == "-" ? "—" : $0) } ?? "(any title)"
            let w = testCase.when.map { $0 == "*" ? "(any date)" : $0 } ?? "(any date)"
            let l = testCase.location.map { $0 == "*" ? "(any place)" : ($0 == "-" ? "—" : $0) } ?? "(any place)"
            let r = testCase.repeats.map { " · repeats: " + ($0 == "*" ? "(any)" : $0) } ?? ""
            return "\(t) · \(w) · \(l)\(r)"
        }
    }

    public static func load(_ url: URL = defaultFile) throws -> [Case] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var cases: [Case] = []
        var strict = true
        for (i, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased() == "## strict" { strict = true; continue }
            if line.lowercased() == "## open" { strict = false; continue }
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            var phrase = parts[0]
            let label = phrase
            var rowNow: Date?
            if phrase.hasPrefix("[now "), let close = phrase.firstIndex(of: "]") {
                let stamp = String(phrase[phrase.index(phrase.startIndex, offsetBy: 5)..<close])
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.timeZone = timeZone
                f.dateFormat = "EEE MMM d yyyy h:mm a"
                guard let date = f.date(from: stamp) else {
                    throw NSError(domain: "CaseTable", code: 1, userInfo: [NSLocalizedDescriptionKey: "Line \(i + 1): can't read the time in [now \(stamp)]"])
                }
                rowNow = date
                phrase = phrase[phrase.index(after: close)...].trimmingCharacters(in: .whitespaces)
            }
            var moving: CalendarEvent?
            if phrase.hasPrefix("[move "), let close = phrase.firstIndex(of: "]") {
                let inside = String(phrase[phrase.index(phrase.startIndex, offsetBy: 6)..<close])
                let bits = inside.components(separatedBy: " · ")
                guard bits.count == 2, let event = movingEvent(title: bits[0], when: bits[1]) else {
                    throw NSError(domain: "CaseTable", code: 1, userInfo: [NSLocalizedDescriptionKey: "Line \(i + 1): can't read [move \(inside)] (write [move Title · Tue Dec 1 7:00 PM–8:00 PM])"])
                }
                moving = event
                phrase = phrase[phrase.index(after: close)...].trimmingCharacters(in: .whitespaces)
            }
            if phrase == "\"\"" { phrase = "" }
            cases.append(Case(line: i + 1, phrase: phrase, strict: strict,
                              title: parts.count > 1 ? parts[1] : nil,
                              when: parts.count > 2 ? parts[2] : nil,
                              location: parts.count > 3 ? parts[3] : nil,
                              repeats: parts.count > 4 ? parts[4] : nil,
                              now: rowNow, moving: moving, label: label))
        }
        return cases
    }

    /// "Tue Dec 1 7:00 PM–8:00 PM" (same day) as a timed event in this year.
    static func movingEvent(title: String, when: String) -> CalendarEvent? {
        let halves = when.components(separatedBy: "–")
        guard halves.count == 2 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "EEE MMM d yyyy h:mm a"
        let year = calendar.component(.year, from: now)
        guard let start = f.date(from: "\(halves[0].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").prefix(3).joined(separator: " ")) \(year) \(halves[0].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").dropFirst(3).joined(separator: " "))") else { return nil }
        let day = halves[0].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").prefix(3).joined(separator: " ")
        guard let end = f.date(from: "\(day) \(year) \(halves[1].trimmingCharacters(in: .whitespaces))") else { return nil }
        let place = Destination(provider: .google, calendarID: "table", calendarName: "Table")
        return CalendarEvent(id: "table", destination: place, title: title, start: start, end: end)
    }

    /// A /move row as a draft, so it's described and compared like any other.
    static func moveDraft(_ event: CalendarEvent, typed: String, now: Date) -> EventDraft {
        var d = EventDraft()
        d.title = event.title
        guard let plan = MovePlanner.plan(event, typed: typed, now: now, calendar: calendar) else { return d }
        d.start = plan.start
        d.end = plan.end
        d.isAllDay = plan.isAllDay
        d.dateConfidence = plan.isGuess ? .guess : .confident
        return d
    }

    public static func run(_ cases: [Case]) -> [Result] {
        let parser = QuickAddParser()
        return cases.map { c in
            let d = c.moving.map { moveDraft($0, typed: c.phrase, now: c.now ?? now) } ?? parser.parse(c.phrase, now: c.now ?? now, calendar: calendar)
            let when = describe(d)
            var mismatches: [String] = []
            if let t = c.title, t != "*" {
                if t == "-" ? !d.title.isEmpty : d.title != t { mismatches.append("title") }
            }
            if let w = c.when, w != "*", !whenMatches(expected: w, got: when) { mismatches.append("when") }
            if let l = c.location, l != "*" {
                let wantGuess = l.hasSuffix(" (guess)")
                let place = wantGuess ? String(l.dropLast(" (guess)".count)) : l
                if place == "-" ? !d.location.isEmpty : d.location != place { mismatches.append("location") }
                else if wantGuess && d.locationConfidence != .guess { mismatches.append("location should be a guess") }
            }
            let gotRepeats = describeRepeat(d)
            if let r = c.repeats, r != "*", r != gotRepeats { mismatches.append("repeats") }
            if c.moving == nil, d.canSave != (d.start != nil) { mismatches.append("save") }
            let place = d.locationConfidence == .guess && !d.location.isEmpty ? d.location + " (guess)" : d.location
            return Result(testCase: c, gotTitle: d.title, gotWhen: when, gotLocation: place, gotRepeats: gotRepeats, mismatches: c.strict ? mismatches : [])
        }
    }

    /// The draft's date in the table's notation, e.g. "Tue Dec 1 6:30 PM–7:30 PM (guess)".
    public static func describe(_ d: EventDraft) -> String {
        if let p = d.pending { return "unknown · " + p.label }
        guard let start = d.start, let end = d.end else { return "none" }
        let cal = calendar
        func day(_ date: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = cal.component(.year, from: date) == cal.component(.year, from: now) ? "EEE MMM d" : "EEE MMM d yyyy"
            return f.string(from: date)
        }
        func time(_ date: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = "h:mm a"
            return f.string(from: date)
        }
        var s: String
        if d.isAllDay {
            s = (d.isDeadline ? "deadline all-day " : "all-day ") + day(start)
        } else if d.isDeadline {
            s = "deadline \(day(end)) ending \(time(end))"
        } else if cal.isDate(start, inSameDayAs: end) {
            s = "\(day(start)) \(time(start))–\(time(end))"
        } else {
            s = "\(day(start)) \(time(start))–\(day(end)) \(time(end))"
        }
        if d.dateConfidence == .guess { s += " (guess)" }
        return s
    }

    /// The draft's repeating in the table's notation: "weekly Mon Wed Fri until Wed Feb 10 2027 (guess)", "every day no end", "-".
    public static func describeRepeat(_ d: EventDraft) -> String {
        guard let r = d.repeats else { return "-" }
        let names = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        var s: String
        if r.isDaily {
            s = r.interval == 1 ? "every day" : "every \(r.interval) days"
        } else {
            s = (r.interval == 1 ? "weekly " : "every \(r.interval) weeks ") + r.weekdays.map { names[$0] }.joined(separator: " ")
        }
        if let until = r.until {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = calendar.component(.year, from: until) == calendar.component(.year, from: now) ? "EEE MMM d" : "EEE MMM d yyyy"
            s += " until " + f.string(from: until) + (r.endConfidence == .guess ? " (guess)" : "")
        } else {
            s += " no end"
        }
        if r.startConfidence == .guess { s += " · start (guess)" }
        let shownSkips = d.start.map { r.activeSkips(first: $0, calendar: calendar) } ?? []
        if !shownSkips.isEmpty {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            s += " · skips " + shownSkips.map { d in
                f.dateFormat = calendar.component(.year, from: d) == calendar.component(.year, from: now) ? "EEE MMM d" : "EEE MMM d yyyy"
                return f.string(from: d)
            }.joined(separator: ", ")
        }
        return s
    }

    static func whenMatches(expected: String, got: String) -> Bool {
        var exp = expected
        var gotCore = got
        let gotGuess = got.hasSuffix(" (guess)")
        if gotGuess { gotCore = String(got.dropLast(" (guess)".count)) }
        if exp.hasSuffix(" (guess)") {
            guard gotGuess else { return false }
            exp = String(exp.dropLast(" (guess)".count))
        } else if exp.hasSuffix(" (sure)") {
            guard !gotGuess else { return false }
            exp = String(exp.dropLast(" (sure)".count))
        }
        return glob(exp, gotCore)
    }

    /// "*" matches any run of characters.
    static func glob(_ pattern: String, _ text: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: pattern).replacingOccurrences(of: "\\*", with: ".*")
        return text.range(of: "^\(escaped)$", options: .regularExpression) != nil
    }

    /// The readable report: phrase · expected · got, then a summary line.
    public static func report(_ results: [Result]) -> String {
        var out: [String] = []
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "EEE MMM d, yyyy, h:mm a"
        out.append("Parser cases · now = \(f.string(from: now)) (Los Angeles)")

        let strict = results.filter(\.testCase.strict)
        let open = results.filter { !$0.testCase.strict }
        let width = min(44, (results.map { $0.testCase.label.count + 2 }.max() ?? 10))
        func pad(_ s: String) -> String { s.count >= width ? s : s + String(repeating: " ", count: width - s.count) }
        func quoted(_ s: String) -> String { s.isEmpty || s == "\"\"" ? "(empty)" : s }

        out.append("")
        out.append("STRICT  (must pass)")
        out.append("     \(pad("phrase"))  expected / got")
        for r in strict {
            let mark = r.passed ? "PASS" : "FAIL"
            out.append(" \(mark) \(pad(quoted(r.testCase.label)))  \(r.expected)")
            let note = r.passed ? "" : "   ✗ \(r.mismatches.joined(separator: ", "))"
            out.append("      \(pad(""))  \(r.got)\(note)")
        }
        if !open.isEmpty {
            out.append("")
            out.append("OPEN  (shown, not checked: needs a rule decision)")
            for r in open {
                out.append("  ·  \(pad(quoted(r.testCase.label)))  \(r.got)")
            }
        }
        let failed = strict.filter { !$0.passed }
        out.append("")
        out.append("Strict: \(strict.count - failed.count)/\(strict.count) passed" + (failed.isEmpty ? "" : " · FAILED: " + failed.map { "“\($0.testCase.phrase)” (line \($0.testCase.line))" }.joined(separator: ", ")) + " · Open: \(open.count)")
        return out.joined(separator: "\n")
    }
}
