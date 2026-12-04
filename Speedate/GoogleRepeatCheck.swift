import AppKit
import Foundation
import SpeedateCore

/// `Speedate.app --google-repeat-check <demo folder>`: repeating quick-adds saved for real to the throwaway demo
/// account's "Speedate" calendar (only the account pinned in <demo folder>/google-account.txt, never the one Speedate
/// normally uses), read back from Google occurrence by occurrence, then removed with the same delete Undo uses.
/// Writes evidence/google-repeat-check.txt. Never active otherwise.
@MainActor
enum GoogleRepeatCheck {
    static var isRequested: Bool { CommandLine.arguments.contains("--google-repeat-check") }

    static func run() {
        let folder = CommandLine.arguments.drop { $0 != "--google-repeat-check" }.dropFirst().first.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("demo")
        let reportURL = folder.deletingLastPathComponent().appendingPathComponent("evidence/google-repeat-check.txt")
        var lines: [String] = []
        var failures = 0
        func note(_ s: String) { lines.append(s); print(s) }
        func expect(_ ok: Bool, _ what: String) { if !ok { failures += 1 }; note((ok ? "PASS  " : "FAIL  ") + what) }
        func finish() -> Never {
            note(failures == 0 ? "RESULT all Google repeat checks passed" : "RESULT \(failures) problem(s)")
            try? FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? (lines.joined(separator: "\n") + "\n").write(to: reportURL, atomically: true, encoding: .utf8)
            exit(failures == 0 ? 0 : 1)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) { exit(2) }

        Task { @MainActor in
            let client = GoogleCalendarClient(auth: GoogleAuth(keychainService: GoogleAuth.demoKeychainService))
            guard let (calendars, email) = try? await client.listCalendars(), let email else {
                note("STOP the demo account isn't signed in (scripts/demo-sign-in.sh)"); failures += 1; finish()
            }
            let pinned = (try? String(contentsOf: DemoSignIn.accountFile(folder), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normal = UserDefaults.standard.string(forKey: "googleEmail")?.lowercased()
            guard let pinned, pinned == email.lowercased(), normal != pinned else {
                note("STOP not the pinned demo account; nothing was saved"); failures += 1; finish()
            }
            guard let target = calendars.first(where: { $0.name == "Speedate" }) else {
                note("STOP the demo account has no “Speedate” calendar (run the demo once)"); failures += 1; finish()
            }
            note("Saving to the demo account's “Speedate” calendar (the address isn't written here)")
            let destination = Destination(provider: .google, calendarID: target.id, calendarName: target.name)
            let cal = Calendar.current
            let window = DateInterval(start: cal.startOfDay(for: Date()), duration: 40 * 86_400)

            for (typed, count, check) in [
                ("Speedate check class mwf 10am for 2 weeks", 6, { (e: CalendarEvent) in
                    [2, 4, 6].contains(cal.component(.weekday, from: e.start)) && cal.component(.hour, from: e.start) == 10 && !e.isAllDay }),
                ("Speedate check plants every sunday for 3 weeks", 3, { (e: CalendarEvent) in
                    cal.component(.weekday, from: e.start) == 1 && e.isAllDay }),
            ] {
                let draft = QuickAddParser().parse(typed, now: Date())
                let item = OutboxItem(draft: draft, sourceText: typed, destination: destination)
                guard case .sent(let id) = await client.send(item) else {
                    expect(false, "“\(typed)”: Google accepted the repeating event"); continue
                }
                let found = ((try? await client.upcoming(window)) ?? []).filter { $0.title == draft.title && $0.destination.calendarID == target.id }
                let f = DateFormatter()
                f.dateFormat = "EEE MMM d h:mm a"
                expect(found.count == count && found.allSatisfy(check) && found.allSatisfy(\.isRecurring),
                       "“\(typed)”: \(count) occurrences in Google, on the right days, marked repeating (\(found.map { f.string(from: $0.start) }))")
                try? await client.delete(eventID: id, calendarID: target.id)
                let left = ((try? await client.upcoming(window)) ?? []).filter { $0.title == draft.title && $0.destination.calendarID == target.id }
                expect(left.isEmpty, "“\(typed)”: Undo removes the whole series (\(left.count) left)")
            }
            // Skipped days (holidays, "no class"): sent as EXDATE; those occurrences don't exist in Google.
            let typed = "Speedate check skips mwf 10am for 2 weeks"
            var draft = QuickAddParser().parse(typed, now: Date())
            if let first = draft.start, let r = draft.repeats {
                var days: [Date] = []
                var d = cal.startOfDay(for: first)
                while days.count < 4 { if r.weekdays.contains(cal.component(.weekday, from: d)) { days.append(d) }; d = cal.date(byAdding: .day, value: 1, to: d)! }
                let skipDays = [days[1], days[3]]
                draft.repeats?.skips = skipDays
                let item = OutboxItem(draft: draft, sourceText: typed, destination: destination)
                if case .sent(let id) = await client.send(item) {
                    let found = ((try? await client.upcoming(window)) ?? []).filter { $0.title == draft.title && $0.destination.calendarID == target.id }
                    let f = DateFormatter()
                    f.dateFormat = "EEE MMM d h:mm a"
                    expect(found.count == 4 && !found.contains { e in skipDays.contains { cal.isDate(e.start, inSameDayAs: $0) } },
                           "Skipped days: 4 of 6 classes in Google, none on the skipped days (\(found.map { f.string(from: $0.start) }))")
                    try? await client.delete(eventID: id, calendarID: target.id)
                    let left = ((try? await client.upcoming(window)) ?? []).filter { $0.title == draft.title && $0.destination.calendarID == target.id }
                    expect(left.isEmpty, "Skipped days: Undo removes the whole series (\(left.count) left)")
                } else {
                    expect(false, "Skipped days: Google accepted the repeating event with skipped days")
                }
            }
            finish()
        }
    }
}
