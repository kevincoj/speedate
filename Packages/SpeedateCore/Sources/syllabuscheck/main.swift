import Foundation
import SpeedateCore

// The made-up syllabi in tests/syllabi (pictures + expected.json), read with real text recognition and compared field by
// field. Most aren't fully right yet: the check fails only when one that was fully right (fully-right.txt) slips.
// `--update` records the ones fully right now; `--quiet` prints just the score. Report: evidence/syllabus-report.txt.
let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../..").standardized
    let root = repo.appendingPathComponent("tests/syllabi")
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10))!
    let iso = DateFormatter(); iso.timeZone = cal.timeZone; iso.locale = Locale(identifier: "en_US_POSIX")
    func parse(_ s: String) -> Date? {
        for f in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] { iso.dateFormat = f; if let d = iso.date(from: s) { return d } }
        return nil
    }
    let show = DateFormatter(); show.timeZone = cal.timeZone; show.locale = Locale(identifier: "en_US_POSIX"); show.dateFormat = "EEE MMM d yyyy h:mm a"
    let dayF = DateFormatter(); dayF.timeZone = cal.timeZone; dayF.locale = Locale(identifier: "en_US_POSIX"); dayF.dateFormat = "yyyy-MM-dd"
    let codes = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]
    func norm(_ s: String) -> String { s.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
    var report: [String] = []
    var clean: [String] = []
    var totalExpected = 0, totalPerfect = 0, fixturesClean = 0
    let dirs = try! FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.first?.isNumber == true }.sorted()
    for dir in dirs {
        let folder = root.appendingPathComponent(dir)
        guard let json = try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("expected.json"))) as? [String: Any],
              let image = TextReader.load(folder.appendingPathComponent("image.png")) else { report.append("\(dir): couldn't load"); continue }
        let lines = (try? TextReader.read(image)) ?? []
    // DUMP=<part of a folder name>: print the lines the reader returns for it.
    if let want = ProcessInfo.processInfo.environment["DUMP"], dir.contains(want) {
        print("## \(dir)"); for l in lines { print("  [\(Int(l.x)),\(Int(l.y)) h\(Int(l.height))] \(l.text)") }
        continue
    }
        // Page questions (owner 2026-12-05/06): what's asked, what's suggested and how many rows wait, then the answers.
        var result = CaptureExtractor().extract(lines, now: now, calendar: cal)
        var questionProblems: [String] = []
        let names: [PageQuestion: String] = [.termStart: "term_start", .year: "year", .from: "from"]
        let wantQuestions = (json["questions"] as? [String] ?? []).sorted()
        let gotQuestions = result.questions.compactMap { names[$0] }.sorted()
        if gotQuestions != wantQuestions { questionProblems.append("QUESTIONS asked \(gotQuestions) (want \(wantQuestions))") }
        if let want = json["waiting_before_answer"] as? Int, result.events.filter(\.isUnknown).count != want {
            questionProblems.append("WAITING  \(result.events.filter(\.isUnknown).count) rows wait (want \(want))")
        }
        if let suggested = json["suggested"] as? [String: Any] {
            for (q, name) in names {
                let got: String? = result.suggestions[q].map { a in
                    switch a { case .year(let y): return String(y); case .termStart(let d), .from(let d): return dayF.string(from: d) }
                }
                let want = suggested[name].map { "\($0)" }
                if got != want { questionProblems.append("SUGGESTS \(name) \(got ?? "nothing") (want \(want ?? "nothing"))") }
            }
        }
        for (name, value) in (json["answers"] as? [String: Any]) ?? [:] {
            if name == "year", let y = value as? Int { result = result.answering(.year(y), now: now, calendar: cal) }
            if name == "term_start", let d = (value as? String).flatMap(parse) { result = result.answering(.termStart(d), now: now, calendar: cal) }
            if name == "from", let d = (value as? String).flatMap(parse) { result = result.answering(.from(d), now: now, calendar: cal) }
        }
        let found = result.events
        let got = found.map(\.draft)
        let expected = json["events"] as? [[String: Any]] ?? []
        var used = Set<Int>()
        var problems: [String] = []
        for e in expected {
            totalExpected += 1
            let title = e["title"] as? String ?? ""
            guard let start = (e["start"] as? String).flatMap(parse) else { continue }
            let allDay = e["all_day"] as? Bool ?? false
            // Best unused found event: title words in common, same day, same repeating-ness.
            let deadlineE = e["deadline"] as? Bool ?? false
            let wantWords = Set(norm(title).split(separator: " "))
            let idx = got.indices.filter { !used.contains($0) }.map { i -> (Int, Int) in
                let g = got[i]
                var score = 2 * wantWords.intersection(Set(norm(g.title).split(separator: " "))).count
                let when = g.isDeadline ? g.end : g.start
                if let w = when, cal.isDate(w, inSameDayAs: start) { score += 4 }
                if (e["recurrence"] is [String: Any]) == (g.repeats != nil) { score += 5 }
                if g.isDeadline == deadlineE { score += 1 }
                return (i, score)
            }.filter { $0.1 >= 3 }.max { $0.1 < $1.1 }?.0
            guard let i = idx else { problems.append("MISSING  \(title) · \(e["start"]!)"); continue }
            used.insert(i)
            let g = got[i]
            var diffs: [String] = []
            let noTime = e["no_time"] as? Bool ?? false
            if !wantWords.isSubset(of: Set(norm(g.title).split(separator: " "))) && norm(g.title) != norm(title) { diffs.append("title “\(g.title)” (want “\(title)”)") }
            let gotWhen = g.isDeadline ? g.end : g.start
            if !noTime, let s = gotWhen, abs(s.timeIntervalSince(start)) >= 60, !(allDay && cal.isDate(s, inSameDayAs: start)) { diffs.append("\(g.isDeadline ? "due" : "start") \(show.string(from: s)) (want \(show.string(from: start)))") }
            let ticked = !found[i].isPast && !found[i].startsUnticked && !found[i].isUnknown
            if ticked != (e["ticked"] as? Bool ?? true) { diffs.append(ticked ? "ticked (want unticked)" : "unticked (want ticked)") }
            if noTime { if !found[i].startsUnticked { diffs.append("has a time (want no time)") } } else if g.isAllDay != allDay { diffs.append("all-day \(g.isAllDay) (want \(allDay))") }
            let deadline = e["deadline"] as? Bool ?? false
            if g.isDeadline != deadline { diffs.append("deadline \(g.isDeadline) (want \(deadline))") }
            if !noTime, !deadline, !allDay, let endS = e["end"] as? String, let end = parse(endS), let ge = g.end, abs(ge.timeIntervalSince(end)) >= 60 {
                diffs.append("end \(show.string(from: ge)) (want \(show.string(from: end)))")
            }
            let loc = e["location"] as? String ?? ""
            if norm(g.location) != norm(loc) { diffs.append("place “\(g.location)” (want “\(loc)”)") }
            let rec = e["recurrence"] as? [String: Any]
            switch (rec, g.repeats) {
            case (nil, nil): break
            case (nil, .some): diffs.append("repeats (want one-off)")
            case (.some, nil): diffs.append("one-off (want repeating)")
            case (.some(let r), .some(let gr)):
                let days = ((r["days"] as? [String]) ?? []).compactMap { codes[$0] }.sorted()
                if gr.weekdays != days { diffs.append("days \(gr.weekdays) (want \(days))") }
                if let sd = (r["start_date"] as? String).flatMap(parse), let s = g.start, !cal.isDate(s, inSameDayAs: sd) { diffs.append("first day \(dayF.string(from: s)) (want \(dayF.string(from: sd)))") }
                if let ed = (r["end_date"] as? String).flatMap(parse), let s = g.start {
                    let wantLast = gr.lastDay(onOrBefore: ed, first: s, calendar: cal)
                    if gr.until.map({ !cal.isDate($0, inSameDayAs: wantLast) }) ?? true {
                        diffs.append("last day \(gr.until.map(dayF.string) ?? "none")\(gr.endConfidence == .guess ? " (guess)" : "") (want \(dayF.string(from: wantLast)))")
                    }
                }
                let wantSkips = ((r["skipped_dates"] as? [String]) ?? []).compactMap(parse).map(dayF.string).sorted()
                let gotSkips = g.start.map { gr.activeSkips(first: $0, calendar: cal).map(dayF.string) } ?? []
                if gotSkips != wantSkips { diffs.append("skips \(gotSkips) (want \(wantSkips))") }
            }
            if diffs.isEmpty { totalPerfect += 1 } else { problems.append("DIFF     \(title): " + diffs.joined(separator: "; ")) }
        }
        problems += questionProblems
        for i in got.indices where !used.contains(i) {
            problems.append("EXTRA    “\(got[i].title)” · \(got[i].start.map(show.string) ?? "no date")\(got[i].repeats != nil ? " (repeats)" : "")")
        }
        if problems.isEmpty { fixturesClean += 1; clean.append(dir) }
        report.append("\(problems.isEmpty ? "OK  " : "--  ") \(dir) (\(expected.count) expected, \(got.count) found)")
        report += problems.map { "       " + $0 }
    }
    // A syllabus that was fully right before (tests/syllabi/fully-right.txt) and isn't now is a slip: the check fails.
    let baselineURL = root.appendingPathComponent("fully-right.txt")
    let baseline = ((try? String(contentsOf: baselineURL)) ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    let slipped = baseline.filter { !clean.contains($0) }
    report.insert("Syllabi (tests/syllabi): \(fixturesClean)/\(dirs.count) fully right · events \(totalPerfect)/\(totalExpected)"
                  + (slipped.isEmpty ? "" : " · SLIPPED: " + slipped.joined(separator: ", ")), at: 0)
    if CommandLine.arguments.contains("--update") { try? (clean.joined(separator: "\n") + "\n").write(to: baselineURL, atomically: true, encoding: .utf8) }
    try? FileManager.default.createDirectory(at: repo.appendingPathComponent("evidence"), withIntermediateDirectories: true)
    try? report.joined(separator: "\n").write(to: repo.appendingPathComponent("evidence/syllabus-report.txt"), atomically: true, encoding: .utf8)
    print(CommandLine.arguments.contains("--quiet") ? report[0] : report.joined(separator: "\n"))
    exit(slipped.isEmpty ? 0 : 1)
