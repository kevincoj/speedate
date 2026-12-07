import AppKit
import SpeedateCore

/// `Speedate --self-check`: opens the real windows, measures them, prints results, and quits.
/// Run by scripts/check.sh. It never sends events and doesn't register shortcuts.
@MainActor
enum SelfCheck {
    static var isRequested: Bool { CommandLine.arguments.contains("--self-check") }

    static func run() {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) {
            print("\(ok ? "PASS" : "FAIL")  \(what)")
            if !ok { failures.append(what) }
        }

        let model = AppModel(automaticRetry: false)
        let settings = SettingsWindowController(model: model, shortcuts: Shortcuts())
        settings.show()
        // Let SwiftUI lay out.
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))

        guard let window = settings.window, let content = window.contentView else {
            check(false, "Settings window exists")
            finish(failures)
            return
        }
        let size = content.frame.size
        print("      Settings content: \(Int(size.width)) × \(Int(size.height)) points")
        check(window.isVisible, "Settings window is visible")
        check(size.width >= 420 && size.height >= 400, "Settings opens at a usable size (not just a title bar)")

        // Everything fits: the form's scrollable content is no taller than the window.
        if let scroll = content.firstSubview(of: NSScrollView.self), let doc = scroll.documentView {
            let needed = doc.frame.height
            print("      Settings controls need: \(Int(needed)) points")
            check(needed <= scroll.contentView.bounds.height + 1, "All Settings controls are visible without scrolling")
        }
        // macOS only hands focus to an app after a real click, which a check can't do; so this is reported, not failed.
        let focused = window.isKeyWindow || NSApp.keyWindow === window
        print("\(focused ? "PASS" : "BY HAND")  Settings window has keyboard focus\(focused ? "" : " (macOS gives focus only after a real click: check by opening Settings from the menu)")")
        check(!window.styleMask.contains(.resizable), "Settings has a fixed size")

        checkBubble(check)
        checkOffline(check)
        checkEditKeepsEvent(check)
        checkCapture(check)
        checkChecklist(check)
        checkSlashCommands(check)
        finish(failures)
    }

    /// The bubble: Undo on the title's line at the right, centered on the title; several actions line up under the text.
    private static func checkBubble(_ check: (Bool, String) -> Void) {
        let bubble = BubbleController()
        bubble.show(.success, "Added “Test speedate”", detail: "Tue Dec 1, 3:00 PM", actions: [.init("Undo") {}], autoHide: 4)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let content = bubble.panel.contentView,
              let title = content.allSubviews(of: NSTextField.self).first(where: { $0.stringValue.hasPrefix("Added") }),
              let detail = content.allSubviews(of: NSTextField.self).first(where: { $0.stringValue.hasPrefix("Tue") }),
              let undo = content.allSubviews(of: NSButton.self).first(where: { $0.title.hasPrefix("Undo") })
        else { check(false, "Bubble shows title and Undo"); return }
        content.layoutSubtreeIfNeeded()
        func frame(_ v: NSView) -> NSRect { v.convert(v.bounds, to: content) }
        let t = frame(title), u = frame(undo), d = frame(detail), b = content.bounds
        print("      Bubble: \(Int(b.width)) × \(Int(b.height)); title midY \(Int(t.midY)), Undo midY \(Int(u.midY)); right gap \(Int(b.maxX - u.maxX))")
        check(abs(t.midY - u.midY) <= 1, "Bubble: Undo is vertically centered with the title")
        check(u.minX >= max(t.maxX, d.maxX) - 0.5 && b.maxX - u.maxX <= 12, "Bubble: Undo sits at the right, beside the text")
        check(b.height <= 56, "Bubble: compact (two lines of text, tight padding)")
        check(undo.title.contains("⌘Z"), "Bubble: Undo shows its key (“\(undo.title)”)")
        check(bubble.activeKeys == ["⌘Z"], "Bubble: ⌘Z works while “Added” shows (\(bubble.activeKeys))")
        bubble.hide()
        check(bubble.activeKeys.isEmpty, "Bubble: once it's gone, ⌘Z is left alone for other apps")

        // The keys run the same action as the buttons, and the bubble goes away.
        var pressed: [String] = []
        bubble.show(.success, "Added “Test”", detail: nil, actions: [.init("Undo") { pressed.append("Undo") }], autoHide: 0.3)
        bubble.pressKey("⌘Z")
        check(pressed == ["Undo"] && !bubble.panel.isVisible && bubble.activeKeys.isEmpty, "Bubble: ⌘Z = Undo, and the bubble closes")
        bubble.show(.success, "Added “Test”", detail: nil, actions: [.init("Undo") {}], autoHide: 0.3)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        check(!bubble.panel.isVisible && bubble.activeKeys.isEmpty, "Bubble: when it fades by itself, ⌘Z is released too")
        bubble.show(.failure, "Couldn't add “Test”", detail: "x", actions: [.init("Retry") { pressed.append("Retry") }, .init("Edit") { pressed.append("Edit") }])
        check(bubble.activeKeys == ["⌘R", "⌘E"], "Bubble: a failed one has ⌘R = Retry and ⌘E = Edit (\(bubble.activeKeys))")
        bubble.pressKey("⌘E")
        check(pressed == ["Undo", "Edit"], "Bubble: ⌘E = Edit")
        bubble.show(.failure, "Couldn't add “Test”", detail: "x", actions: [.init("Retry") { pressed.append("Retry") }, .init("Edit") {}])
        bubble.pressKey("⌘R")
        check(pressed == ["Undo", "Edit", "Retry"], "Bubble: ⌘R = Retry")
        // A partly-failed list stays on screen: ⌘Z mustn't be held there (only on "Added ✓", which fades in 4 s).
        bubble.show(.failure, "Added 2 of 3 · 1 waiting", detail: "x", actions: [.init("Undo") {}, .init("Retry") {}, .init("Edit") {}])
        let undoButton = bubble.panel.contentView?.allSubviews(of: NSButton.self).first { $0.title.hasPrefix("Undo") }
        check(bubble.activeKeys == ["⌘R", "⌘E"] && undoButton?.title == "Undo",
              "Bubble: a bubble that stays (e.g. “Added 2 of 3”) doesn't take ⌘Z (\(bubble.activeKeys), “\(undoButton?.title ?? "-")”)")
        // A failed bubble stays until closed, but its keys stop after a while (10 s in the app); clicks still work.
        bubble.keyLifetime = 0.3
        bubble.show(.failure, "Couldn't add “Test”", detail: "x", actions: [.init("Retry") { pressed.append("Retry2") }, .init("Edit") {}])
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let retryTitle = bubble.panel.contentView?.allSubviews(of: NSButton.self).first { $0.title.hasPrefix("Retry") }?.title
        check(bubble.panel.isVisible && bubble.activeKeys.isEmpty && retryTitle == "Retry",
              "Bubble: a failed bubble's ⌘R / ⌘E stop after a while and its buttons stop showing them (\(bubble.activeKeys), “\(retryTitle ?? "-")”)")
        bubble.press("Retry")
        check(pressed.last == "Retry2", "Bubble: …and clicking still works")
        bubble.keyLifetime = BubbleController.failureKeyLifetime
        check(BubbleController.failureKeyLifetime == 10, "Bubble: failed bubbles keep their keys for 10 s")
        bubble.show(.failure, "Couldn't add “Test”", detail: "x", actions: [.init("Retry") {}, .init("Edit") {}])
        bubble.speedateWindowInFront = { true }
        bubble.refreshKeys()
        check(bubble.activeKeys.isEmpty, "Bubble: while Speedate's own popup or list is in front, its keys (⌘E full edit, ⌘Z) stay theirs")
        bubble.speedateWindowInFront = { false }
        bubble.refreshKeys()
        check(bubble.activeKeys == ["⌘R", "⌘E"], "Bubble: …and come back when it's gone")
        bubble.hide()

        bubble.show(.failure, "Couldn't add “Test”", detail: "No internet connection.", actions: [.init("Retry") {}, .init("Edit") {}, .init("Discard") {}])
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if let c = bubble.panel.contentView,
           let ft = c.allSubviews(of: NSTextField.self).first(where: { $0.stringValue.hasPrefix("Couldn't") }),
           let retry = c.allSubviews(of: NSButton.self).first(where: { $0.title.hasPrefix("Retry") }) {
            c.layoutSubtreeIfNeeded()
            check(abs(ft.convert(ft.bounds, to: c).minX - retry.convert(retry.bounds, to: c).minX) <= 6,
                  "Bubble: Retry · Edit · Discard line up under the text")
        } else {
            check(false, "Failure bubble shows Retry")
        }
        bubble.hide()
    }

    /// Offline: a Google event is marked "No internet connection" at once, without trying to reach Google.
    /// (The calendar ID is empty, so even if it did get past the offline check it couldn't send anything.)
    private static func checkOffline(_ check: @escaping (Bool, String) -> Void) {
        let model = AppModel(automaticRetry: false)
        model.online = false
        var draft = EventDraft()
        draft.title = "Self-check (never sent)"
        let item = OutboxItem(draft: draft, sourceText: "self-check",
                              destination: Destination(provider: .google, calendarID: "", calendarName: "Speedate"))
        let started = Date()
        var result: SendResult?
        Task { @MainActor in result = await model.send(item) }
        while result == nil && Date().timeIntervalSince(started) < 25 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let seconds = Date().timeIntervalSince(started)
        var offlineMessage = false
        if case .offline(let m) = result, m.hasPrefix("No internet connection") { offlineMessage = true }
        print("      Offline send answered in \(String(format: "%.2f", seconds)) s: \(result.map { "\($0)" } ?? "no answer")")
        check(offlineMessage && seconds < 0.5, "Offline: Google event is kept with “No internet connection” immediately")
    }

    /// Edit on a failed event: cancelling keeps it; confirming the edit replaces it. Uses a temporary outbox, offline.
    private static func checkEditKeepsEvent(_ check: @escaping (Bool, String) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-selfcheck-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(automaticRetry: false, outboxURL: dir.appendingPathComponent("outbox.json"))
        model.online = false
        var draft = EventDraft()
        draft.title = "Self-check (never sent)"
        let original = OutboxItem(draft: draft, sourceText: "self-check",
                                  destination: Destination(provider: .google, calendarID: "", calendarName: "Speedate"))
        _ = try? model.outbox.add(original)

        model.edit(original)
        check(model.outbox.item(original.id) != nil, "Edit: the event stays queued while you edit it")
        model.cancelEdit()
        check(model.outbox.item(original.id) != nil, "Edit then cancel (Esc / click away): the event is kept")

        model.edit(original)
        var edited = draft
        edited.title = "Self-check edited (never sent)"
        model.submit(edited, sourceText: "self-check edited")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let titles = model.outbox.items.map(\.draft.title)
        check(titles == ["Self-check edited (never sent)"], "Edit then Enter: the edited version replaces the original")
        model.bubble.hide()
    }

    /// The checklist (step 2): a drawn 3-exam picture → real text recognition → the real checklist window, keys pressed
    /// through the same handling as the keyboard. Saving uses a stand-in calendar: nothing real is sent or deleted.
    private static func checkChecklist(_ check: @escaping (Bool, String) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-selfcheck-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(automaticRetry: false, outboxURL: dir.appendingPathComponent("outbox.json"), historyURL: nil)
        model.openLinks = false  // bubble clicks are recorded, not opened
        let quickAdd = QuickAddController(parser: QuickAddParser(), calendarName: "Self-check") { _, _, _ in }
        let checklist = ChecklistController(model: model, quickAdd: quickAdd)
        let capture = CaptureController(quickAdd: quickAdd, bubble: model.bubble)
        capture.checklist = checklist
        let point = NSPoint(x: 400, y: 700)

        // A Math 47 exam list, as if captured on Tue Dec 1 2026 at 9 AM, at the text size of the real capture
        // (about 12–13 pt on screen; the real 1010 × 174 px capture reads and finds its events in about 120 ms).
        guard let picture = CaptureController.picture(["Midterm 1: 9:00 am - 9:50 am Wednesday, October 21",
                                                       "Midterm 2: 9:00 am - 9:50 am Wednesday, November 18",
                                                       "Final exam: 3:00 pm - 6:00 pm Tuesday, December 8"], fontSize: 13, width: 420)
        else { check(false, "Checklist: draw the test picture"); return }
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9))!
        let extractor = CaptureExtractor()
        // Speed: after the launch warm-up, reading + finding events is timed 5 times and the middle value counts
        // (the first read of a new picture swings 95–330 ms from run to run; every run is printed so slow ones show).
        CaptureController.warmUpNow()
        var results: [CaptureResult] = []
        let reads = (0..<5).map { _ in
            timed { results.append(extractor.extract((try? TextReader.read(picture)) ?? [], now: now)) }
        }
        let result = results[results.count - 1]
        let window = timed { capture.present(result, near: point) }
        let ms = median(reads) + window
        print("      Checklist timing: read + events \(reads.map { "\($0)" }.joined(separator: " / ")) ms (middle \(median(reads))) · window \(window) ms")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        print("      Checklist: \(result.events.count) events in \(ms) ms · \(Int(checklist.panelSize.width)) × \(Int(checklist.panelSize.height)) pt")
        for row in checklist.shownRows { print("        \(row)") }
        check(checklist.isShown && !quickAdd.isShown, "Checklist: 2 or more events open the checklist, not the single popup")
        checklist.close()
        capture.startReading(near: point)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let readingShown = capture.isReadingTagShown && !quickAdd.isShown
        capture.finishReading { capture.present(result, near: point) }
        check(readingShown && checklist.isShown && !quickAdd.isShown && !capture.isReadingTagShown,
              "Checklist: after a slow read, only the “Reading…” tag shows, then the checklist")
        check(ms <= 300, "Checklist: reading + checklist within 300 ms (\(ms) ms, middle of 5 runs)")
        check(checklist.rows.map(\.ticked) == [false, false, true] && checklist.cursor == 2,
              "Checklist: past rows unticked, upcoming ticked, cursor on the first upcoming")
        check(checklist.shownRows.first?.hasSuffix("past") == true, "Checklist: past rows say “past”")
        check(checklist.popupSummary(row: 0).contains("Midterm 1") && !checklist.popupSummary(row: 0).contains("Final exam"),
              "Checklist: ⌘E on a row shows that row's own captured text at the top (“\(checklist.popupSummary(row: 0))”)")
        checklist.clickTickBox(row: 0)
        check(checklist.rows[0].ticked, "Checklist: clicking a past row's tick box ticks it")
        checklist.clickTickBox(row: 0)
        check(!checklist.rows[0].ticked, "Checklist: clicking it again unticks it")
        checklist.press(.up); checklist.press(.up)
        checklist.pressSpaceKey()
        check(checklist.cursor == 0 && checklist.rows[0].ticked, "Checklist: the Space key ticks a past row")
        checklist.pressSpaceKey()
        checklist.press(.down); checklist.press(.down)
        check(checklist.hintText.hasPrefix("type to edit · Tab next · Space tick · ⏎ add 1") && checklist.hintText.contains("add all 3")
              && checklist.hintText.contains("⌘A"),
              "Checklist: the footer shows the keys (type to edit · Tab next · Space tick · ⏎ add) and counts what Enter and ⌘Enter add")
        check(checklist.hintFits, "Checklist: the footer's keys fit on one line")
        checklist.pressKey(48, "\t")
        check(checklist.cursor == 2 && checklist.pickerIsOpen, "Checklist: Tab on the last row goes on to the calendar picker (the cursor stays)")
        checklist.picker.press(.escape)
        checklist.pressKey(48, "\u{19}", shift: true)
        check(checklist.cursor == 1, "Checklist: ⇧Tab moves up a row (real key)")
        checklist.pressKey(48, "\t")
        check(checklist.cursor == 2, "Checklist: Tab moves down a row (real key)")

        // Editing mode.
        checklist.press(.character("M"))
        check(checklist.editingRowLooksEdited && checklist.editBoxText == "M",
              "Checklist: typing a letter starts editing, shown with a box under the row, an “editing” tag and the cursor in it")
        check(checklist.hintText.hasPrefix("Type a date, time, place or title"), "Checklist: the footer says what typing does")
        checklist.press(.space)
        check(checklist.editBoxText == "M " && checklist.rows[2].draft.title == "M" && checklist.rows[2].ticked,
              "Checklist: Space types a space while editing (doesn't untick)")
        checklist.press(.enter)
        check(checklist.isShown && model.outbox.items.isEmpty && model.lastBatchSummary == nil,
              "Checklist: Enter finishes the title and adds nothing")
        checklist.press(.character("Z"))
        checklist.press(.escape)
        check(checklist.isShown && checklist.rows[2].draft.title == "M", "Checklist: Esc while editing undoes that edit (and keeps the list open)")
        checklist.press(.character("F"))
        checklist.press(.tab)
        check(!checklist.editingRowLooksEdited && checklist.rows[2].draft.title == "F", "Checklist: Tab finishes the title")
        checklist.press(.character("G"))
        checklist.click(row: 0)
        check(!checklist.editingRowLooksEdited && checklist.keysGoToList && checklist.cursor == 0 && checklist.rows[2].draft.title == "G",
              "Checklist: clicking another row while editing keeps the new title and gives the keys back to the list")

        // Typing a phrase in the row's box: only what it names changes, live.
        checklist.click(row: 1)
        checklist.press(.character("f"))
        check(checklist.rows[1].draft.title == "Midterm 2", "Checklist: “f” (could still be “fri”) doesn't flash in as the title")
        checklist.typeInBox("ri 3pm")
        let midterm = checklist.rows[1]
        print("      Checklist: “fri 3pm” on Midterm 2 → \(checklist.shownRows[1]) · window \(Int(checklist.panelSize.height)) pt tall while editing")
        check(midterm.draft.title == "Midterm 2" && checklist.shownRows[1].contains("Fri") && checklist.shownRows[1].contains("3:00–3:50 PM")
              && !midterm.isPast && midterm.ticked,
              "Checklist: “fri 3pm” in the box moves Midterm 2 to Friday 3 PM as you type, keeps its title and length, and ticks it")
        checklist.press(.enter)
        checklist.press(.character("T"))
        checklist.typeInBox("h")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let waited = checklist.rows[1].draft.title
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check(waited == "Midterm 2" && checklist.rows[1].draft.title == "Th",
              "Checklist: a partial word is read as it stands after a short pause (“\(waited)” → “\(checklist.rows[1].draft.title)”)")
        checklist.press(.escape)
        checklist.press(.character("i"))
        checklist.typeInBox("n Royce 190")
        check(checklist.rows[1].draft.location == "Royce 190" && checklist.rows[1].draft.title == "Midterm 2" && checklist.shownRows[1].contains("Royce 190"),
              "Checklist: “in Royce 190” sets only the place")
        checklist.press(.enter)
        checklist.press(.character("L"))
        checklist.typeInBox("ab 6")
        check(checklist.rows[1].draft.title == "Lab 6" && checklist.shownRows[1].contains("3:00–3:50 PM"), "Checklist: “Lab 6” is a title, not a time")
        checklist.press(.escape)
        check(checklist.rows[1].draft.title == "Midterm 2", "Checklist: Esc in the box puts the row back")
        checklist.press(.character("t"))
        checklist.typeInBox("hu 3pm Royce Hall")
        check(checklist.rows[1].draft.title == "Midterm 2" && checklist.rows[1].draft.location == "Royce Hall"
              && checklist.shownRows[1].contains("Thu") && checklist.shownRows[1].contains("3:00–3:50 PM"),
              "Checklist: “thu 3pm Royce Hall” moves it and sets the place, without “in”")
        checklist.press(.escape)
        checklist.clickTitle(row: 1)
        check(checklist.editBoxText == "Midterm 2", "Checklist: clicking the highlighted row's title opens the box with the title in it")
        checklist.pressKey(0, "a", command: true)
        check(checklist.boxSelection == 9 && checklist.rows.map(\.ticked) != [true, true, true],
              "Checklist: ⌘A in the box selects what's typed (doesn't tick)")
        checklist.press(.enter)

        // ⌘A, through the real key.
        checklist.pressKey(0, "a", command: true)
        check(checklist.rows.allSatisfy(\.ticked), "Checklist: ⌘A ticks all")
        checklist.pressKey(0, "a", command: true)
        check(checklist.rows.allSatisfy { !$0.ticked }, "Checklist: ⌘A again unticks all")

        // Tab in the box saves and opens the next row's box; ⇧Tab the previous one (real keys into the box).
        checklist.click(row: 0)
        checklist.press(.character("t"))
        checklist.typeInBox("hu")
        checklist.pressKey(48, "\t")
        check(checklist.rows[0].draft.title == "Midterm 1" && checklist.shownRows[0].contains("Thu") && checklist.cursor == 1
              && checklist.editingRowLooksEdited && checklist.editBoxText.isEmpty,
              "Checklist: Tab in the box saves the edit and opens the next row's box, empty")
        checklist.pressKey(48, "\u{19}", shift: true)
        check(checklist.cursor == 0 && checklist.editingRowLooksEdited, "Checklist: ⇧Tab in the box opens the previous row's box")
        checklist.press(.escape)
        check(checklist.shownRows[0].contains("Thu") && checklist.keysGoToList, "Checklist: Esc then closes the box; the saved edit stays")

        // Clicking away with changes keeps the list open; coming back carries on.
        checklist.clickAway()
        check(checklist.isShown && checklist.hintText.hasPrefix("Changes kept"),
              "Checklist: with changes, clicking away keeps the list open and says the changes are kept")
        checklist.clickBack()
        check(checklist.isShown && checklist.hintText.contains("add all") && checklist.rows[1].draft.start != result.events[1].draft.start,
              "Checklist: clicking back on it carries on, with the changes")

        // ⇧⌘E while a list with kept changes waits: the list comes back first; a second ⇧⌘E discards it for a new capture.
        checklist.clickAway()
        check(checklist.holdForNewCapture() && checklist.isShown && checklist.hintText == "⇧⌘E again for a new capture",
              "Checklist: ⇧⌘E with a waiting list that has changes brings it back, saying “⇧⌘E again for a new capture”")
        check(!checklist.holdForNewCapture() && !checklist.isShown, "Checklist: a second ⇧⌘E discards it and goes on to the new capture")
        capture.present(result, near: point)
        check(!checklist.holdForNewCapture(), "Checklist: with no changes, ⇧⌘E goes straight to a new capture")

        // ⇧⌘E while a row is open in the full popup (⌘E): the list comes back (with the popup's edits kept), not lost.
        capture.present(result, near: point)
        checklist.press(.character("4"))
        checklist.typeInBox("pm")
        checklist.press(.enter)
        checklist.press(.commandE)
        check(quickAdd.isShown && !checklist.isShown, "Checklist: ⌘E opens the row in the full popup")
        quickAdd.typeInTitle("Midterm 2 review")
        check(checklist.holdForNewCapture() && checklist.isShown && !quickAdd.isShown
              && checklist.hintText == "⇧⌘E again for a new capture" && checklist.rows[checklist.cursor].draft.title == "Midterm 2 review",
              "Checklist: ⇧⌘E while a row is open in the full popup brings the list back (with the popup's edits), saying “⇧⌘E again for a new capture”")
        check(!checklist.holdForNewCapture() && !checklist.isShown, "Checklist: then a second ⇧⌘E discards it for the new capture")
        capture.present(result, near: point)
        checklist.press(.commandE)
        quickAdd.typeInTitle("Final exam (room change)")
        check(checklist.holdForNewCapture() && checklist.isShown && !quickAdd.isShown && checklist.rows[checklist.cursor].draft.title == "Final exam (room change)",
              "Checklist: edits made only in the full popup also count: ⇧⌘E brings the list back with them")
        checklist.close()
        capture.present(result, near: point)
        checklist.press(.commandE)
        check(!checklist.holdForNewCapture() && !quickAdd.isShown && !checklist.isShown,
              "Checklist: no changes anywhere, a row open in the full popup: ⇧⌘E goes straight to a new capture")
        capture.present(result, near: point)
        checklist.press(.character("4"))
        checklist.typeInBox("pm")
        checklist.press(.enter)

        // Esc with changes: warns first, the warning goes after a couple of seconds, then Esc twice closes.
        checklist.pressKey(53, "\u{1B}")
        check(checklist.isShown && checklist.hintText == "Esc again to discard changes", "Checklist: with changes, the first Esc says “Esc again to discard changes”")
        RunLoop.main.run(until: Date().addingTimeInterval(2.3))
        check(checklist.hintText.contains("add all"), "Checklist: the warning goes after a couple of seconds")
        checklist.pressKey(53, "\u{1B}")
        checklist.pressKey(53, "\u{1B}")
        check(!checklist.isShown, "Checklist: Esc twice closes it")

        // No changes: Esc closes at once.
        capture.present(result, near: point)
        checklist.pressKey(53, "\u{1B}")
        check(!checklist.isShown, "Checklist: with no changes, Esc closes at once")
        capture.present(result, near: point)
        checklist.pressSpaceKey()  // a tick isn't a change
        checklist.clickAway()
        check(!checklist.isShown, "Checklist: with no changes, clicking away closes it (as before)")

        // Partial failure: a stand-in calendar adds the first two and is offline for the third.
        capture.present(result, near: point)
        var sent = 0
        model.testSend = { item in
            sent += 1
            return sent <= 2 ? .sent(eventID: "selfcheck-\(item.draft.title)") : .offline("No internet connection. Will send when you're back online.")
        }
        var deleted: [String] = []
        model.testDelete = { _, id in deleted.append(id) }
        checklist.press(.commandEnter)
        let deadline = Date().addingTimeInterval(3)
        while model.lastBatchSummary == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        print("      Checklist: bubble “\(model.bubble.shownTitle)” · \(model.bubble.shownDetail.replacingOccurrences(of: "\n", with: " / "))")
        check(!checklist.isShown && model.bubble.shownTitle == "Added 2 of 3 · 1 waiting",
              "Checklist: ⌘Enter adds all; partial failure says “Added 2 of 3 · 1 waiting”")
        check(model.outbox.items.map(\.draft.title) == ["Final exam"], "Checklist: the one that wasn't added is kept, waiting")
        model.bubble.clickBody()
        let soonest = RecentlyAdded.link(eventID: "selfcheck-Midterm 1", destination: model.outbox.items[0].destination)
        check(model.lastOpened != nil && model.lastOpened == soonest,
              "Bubble: clicking “Added 2 of 3” opens the soonest-dated event added (Midterm 1, not Midterm 2 saved after it)")
        let menu = NSMenu()
        StatusMenu.fill(menu, model: model, .init())
        let recent = recentLines(menu)
        print("      Menu: Recently added = \(recent)")
        check(recent == ["Midterm 2\tWed Nov 18, 9:00 AM", "Midterm 1\tWed Oct 21, 9:00 AM"],
              "Menu: “Recently added” lists the 2 events just added, newest first, with date and time (one calendar: no name)")
        check(menu.items.first { $0.title.hasPrefix("Midterm 2") }?.isEnabled == true, "Menu: a recent event can be clicked")

        // Already added: capturing the same exams again.
        capture.present(result, near: point)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(checklist.rows.allSatisfy { $0.alreadyAdded && !$0.ticked } && checklist.shownRows.allSatisfy { $0.hasSuffix("already added") },
              "Checklist: capturing the same events again shows them unticked, “already added” (also the one still waiting)")
        check(checklist.hintText.contains("⏎ add 0 ·") && checklist.hintText.contains("add all 0"), "Checklist: already-added rows aren't in ⌘Enter")
        checklist.close()

        // Undo removes only the two that were added.
        model.bubble.press("Undo")
        let undoDeadline = Date().addingTimeInterval(2)
        while deleted.count < 2 && Date() < undoDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(deleted.sorted() == ["selfcheck-Midterm 1", "selfcheck-Midterm 2"], "Checklist: Undo removes only the events that were added")
        StatusMenu.fill(menu, model: model, .init())
        check(recentLines(menu).isEmpty && !menu.items.contains { $0.title == "Recently added" },
              "Menu: after Undo, “Recently added” is gone (nothing left in it)")
        capture.present(result, near: point)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(checklist.rows.map(\.alreadyAdded) == [false, false, true], "Checklist: after Undo, those events are no longer “already added”")
        checklist.close()
        model.bubble.hide()

        // A captured class schedule (milestone 6): repeating rows with a Repeats line; typing "starting jan 5" moves the start.
        if let schedule = CaptureController.picture(["CS 101", "Classes begin Tue Dec 1 2026", "Lecture: TR 2:00–3:15 PM, Royce 190", "Office hours: Mon 3–4 PM, Boelter 4532", "Holiday: Dec 8"]) {
            let found = extractor.extract((try? TextReader.read(schedule)) ?? [], now: now)
            capture.present(found, near: point)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            for row in checklist.shownRows { print("        \(row)") }
            check(checklist.isShown && checklist.rows.count == 2 && checklist.rows.allSatisfy { $0.ticked && $0.draft.repeats != nil }
                  && checklist.shownRows[0].contains("CS 101 Lecture") && checklist.shownRows[0].contains("Repeats: Tue, Thu · from Tue Dec 1 · until "),
                  "Schedule: captured class lines are ticked repeating rows titled “CS 101 Lecture”, with “Repeats: Tue, Thu · from Tue Dec 1 · until …” (the page's “Classes begin”)")
            check(checklist.rows.count == 2 && checklist.shownRows[0].contains("· skips Tue Dec 8") && !checklist.shownRows[1].contains("skips"),
                  "Skips: “Holiday: Dec 8” is no row; the Tue/Thu lecture's Repeats line says “skips Tue Dec 8”, Monday office hours don't")
            let columns = checklist.whenColumnX
            print("      Schedule: date column at \(columns.map { Int($0) }) pt")
            check(columns.count == 2 && columns.allSatisfy { abs($0 - columns[0]) < 1 && $0 < 80 },
                  "Schedule: a long Repeats line doesn't push the date column aside (same place on every row, next to the tick box)")
            checklist.press(.character("s"))
            checklist.typeInBox("tarting jan 5")
            let moved = checklist.rows[0].draft
            print("      Schedule: “starting jan 5” → \(checklist.shownRows[0])")
            check(moved.title == "CS 101 Lecture" && moved.location == "Royce 190" && checklist.shownRows[0].contains("Tue Jan 5")
                  && checklist.shownRows[0].contains("from Tue Jan 5, 2027 ·") && moved.repeats?.weekdays == [3, 5]
                  && !checklist.shownRows[0].contains("skips"),  // Dec 8 is before the new first day
                  "Schedule: “starting jan 5” on a row moves only its first day (title, place, days kept)")
            checklist.press(.escape)
            checklist.close()
        } else {
            check(false, "Schedule: couldn't draw the stand-in schedule")
        }
        // Made-up drafts keep the footer check independent of text recognition and real calendars.
        guard let reviewTemplate = result.events.first else {
            check(false, "Checklist: no stand-in event for the five-row footer check")
            return
        }
        var reviewResult = result
        reviewResult.events = (0..<5).map { i in
            var draft = EventDraft()
            draft.title = "Practice session \(i + 1)"
            draft.start = now.addingTimeInterval(Double(i + 1) * 86400)
            draft.end = draft.start?.addingTimeInterval(3600)
            draft.amPMGuessed = i == 1
            var event = reviewTemplate
            event.draft = draft
            event.isPast = false
            event.reference = nil
            event.startsUnticked = false
            return event
        }
        reviewResult.questions = []
        checklist.show(reviewResult, summary: "Practice sessions", info: "", near: point, now: now)
        let reviewCountShown = checklist.guessReviewText == "⚠ 1 to check · ⏎ check them"
        checklist.press(.enter)
        check(reviewCountShown && checklist.guessReviewText.hasPrefix("⚠ 1 to check · this one: ")
              && checklist.hintText == "⏎ looks right · type to fix · ⌘⏎ add now without checking · Esc cancel"
              && checklist.shownRows[1].contains("▸") && checklist.messageText.isEmpty,
              "Checklist: a five-row list shows the guess count, current guess, marker and review keys")
        checklist.close()
        checkCalendarPicker(check, model: model, checklist: checklist, quickAdd: quickAdd, capture: capture, result: result, point: point)
        checkPageQuestions(check, checklist: checklist, quickAdd: quickAdd, capture: capture, point: point)
    }

    /// ⌘K: the list's calendar, a row's own (⌘E), remembered for next time; the popup's picker. Stand-in calendars only:
    /// your settings aren't touched (the remembered calendar is the stand-in's).
    /// A page that counts weeks with no "Classes begin" line (owner 2026-12-05/06): the question box at the top starts
    /// with the page's suggestion and has the keys; waiting rows can't be ticked; Enter fills them in and folds the box.
    private static func checkPageQuestions(_ check: @escaping (Bool, String) -> Void, checklist: ChecklistController, quickAdd: QuickAddController,
                                           capture: CaptureController, point: NSPoint) {
        func settle(_ seconds: Double = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        let texts: [(String, Double, Double)] = [
            ("CS 101 · Winter 2027", 20, 24), ("Deadlines and exams, by week of the quarter", 52, 16),
            ("Welcome mixer: Tue Jan 5 2027, 5:00 PM, Oak Hall 5", 92, 16), ("Problem set 1 due Friday of week 2", 132, 16),
            ("Midterm: Week 5 Wed, 11:00 AM, Pine Hall 120", 172, 16), ("Final project due Friday of week 10", 212, 16),
            ("Lab section: every Friday 9:00–10:50 AM, Cedar Hall 2", 252, 16),
        ]
        let lines = texts.map { OCRLine(text: $0.0, x: 20, y: $0.1, width: Double($0.0.count) * 7, height: $0.2) }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10))!
        let result = CaptureExtractor().extract(lines, now: now, calendar: cal)
        capture.present(result, near: point, now: now)
        settle(0.3)
        print("      Questions: \(checklist.shownQuestions)")
        for r in checklist.shownRows { print("      Questions row: \(r)") }
        check(checklist.shownQuestions.first?.hasPrefix("⚠ This page counts weeks. Week 1 starts: [Tue Jan 5 2027] · 4 rows wait") == true,
              "Questions: “Week 1 starts” is asked at the top, pre-filled from the page")
        check(checklist.questionHasKeys, "Questions: the cursor starts in the answer box")
        check(checklist.shownRows.dropFirst().allSatisfy { $0.hasPrefix("☐ ? ") && $0.contains("· waiting") },
              "Questions: the 3 week-number rows and the weekly lab wait, unticked, with “? … which week?”")
        check(checklist.shownRows.last?.hasSuffix("· waiting · Repeats: every Friday") == true,
              "Questions: a waiting class shows only its days, no made-up first or last day")
        checklist.click(row: 1)
        settle()
        checklist.pressSpaceKey()
        settle()
        check(!checklist.questionHasKeys && checklist.shownRows[1].hasPrefix("☐") && checklist.messageText.contains("answer the question above"),
              "Questions: Space on a waiting row doesn't tick it and says why")
        checklist.press(.up)
        checklist.press(.up)
        settle()
        check(checklist.questionHasKeys, "Questions: ↑ from the first row goes back to the answer box")
        let before = checklist.panelSize.height
        checklist.pressKey(36, "\r")
        settle(0.3)
        print("      Questions after ⏎: \(checklist.shownQuestions)")
        for r in checklist.shownRows { print("      Questions row: \(r)") }
        check(checklist.shownQuestions == ["✓ Week 1: Mon Jan 4 – Sun Jan 10"], "Questions: Enter takes the answer and folds the box to one line")
        check(checklist.shownRows[1].hasPrefix("☑ Due Fri Jan 15") && checklist.shownRows[2].hasPrefix("☑ Wed Feb 3, 2027, 11:00") && !checklist.shownRows.contains { $0.contains("waiting") },
              "Questions: every waiting row is filled in and ticked")
        check(checklist.keysGoToList && checklist.cursor == 1, "Questions: the keys go to the first row that was waiting")
        // ⌘E on a filled-in row: the popup shows its room (owner 2026-12-06: Location came up empty).
        checklist.click(row: 2)
        checklist.press(.commandE)
        settle()
        print("      Questions ⌘E: title “\(quickAdd.shownTitle)” · location “\(quickAdd.shownLocation)” · calendar “\(quickAdd.shownCalendar)”")
        check(quickAdd.shownTitle == "Midterm" && quickAdd.shownLocation == "Pine Hall 120", "Questions: ⌘E on a filled-in row shows its title and room")
        quickAdd.pressKey(53, "\u{1b}")
        settle()
        let lab = checklist.rows.firstIndex { $0.draft.repeats != nil }
        check(lab != nil, "Questions: the weekly lab is on the list")
        if let lab {
            checklist.click(row: lab)
            checklist.press(.commandE)
            settle()
            print("      Questions ⌘E (weekly): title “\(quickAdd.shownTitle)” · location “\(quickAdd.shownLocation)”")
            check(quickAdd.shownLocation == "Cedar Hall 2", "Questions: ⌘E on a weekly class shows its room")
            quickAdd.pressKey(53, "\u{1b}")
            settle()
        }
        check(checklist.panelSize.height < before - 10, "Questions: the list shrinks when the box folds (\(Int(before)) → \(Int(checklist.panelSize.height)) pt)")
        // "Show details" (owner 2026-12-06): ⌘I expands every row inline; again hides them.
        let compact = checklist.panelSize.height
        check(!checklist.showsDetails && checklist.rowDetailsText(2) == nil && checklist.detailsButtonTitle == "Show details ⌘I",
              "Details: a new list starts compact")
        checklist.pressKey(34, "i", command: true)
        settle(0.3)
        print("      Details row 2: \(checklist.rowDetailsText(2) ?? "-")")
        print("      Details row 1: \(checklist.rowDetailsText(1) ?? "-")")
        check(checklist.showsDetails && checklist.detailsButtonTitle == "Hide details ⌘I", "Details: ⌘I shows details (the button says Hide)")
        check(checklist.rowDetailsText(2)?.hasPrefix("Where: Pine Hall 120") == true && checklist.rowDetailsText(2)?.contains("Calendar: ") == true,
              "Details: a row shows its place and calendar")
        check(checklist.rowDetailsText(1)?.contains("Where: no place found") == true, "Details: a row with no place says so")
        check(checklist.panelSize.height > compact + 40, "Details: the list grows to fit (\(Int(compact)) → \(Int(checklist.panelSize.height)) pt)")
        checklist.pressKey(34, "i", command: true)
        settle(0.3)
        check(!checklist.showsDetails && checklist.rowDetailsText(2) == nil && abs(checklist.panelSize.height - compact) < 1,
              "Details: ⌘I again hides them (\(checklist.showsDetails) · \(checklist.rowDetailsText(2) ?? "-") · \(Int(checklist.panelSize.height)) pt)")
        checklist.close()
        settle()

        let relativeNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 18, minute: 30))!
        let relativeLines = ["dinner tmr", "dinner 2 days from now", "dinner in 3 days", "dinner in a week"]
            .enumerated().map { i, text in
                OCRLine(text: text, x: 20, y: Double(24 + i * 40), width: Double(text.count) * 7, height: 16)
            }
        let relative = CaptureExtractor().extract(relativeLines, now: relativeNow, calendar: cal)
        capture.present(relative, near: point, now: relativeNow)
        settle(0.3)
        print("      Relative question: \(checklist.shownQuestions)")
        check(checklist.shownQuestions.first?.hasPrefix("⚠ Relative dates count from: [Sun Dec 6 2026] · 4 rows wait") == true
              && checklist.questionHasKeys, "Relative question: today's suggested date has the keys in the shared question view")
        check(checklist.rows.count == 4 && checklist.rows.allSatisfy { $0.isWaiting && !$0.ticked }
              && checklist.shownRows.allSatisfy { $0.contains("counts from the date above") },
              "Relative question: all four rows wait with their relative phrases")
        checklist.pressKey(36, "\r")
        settle(0.3)
        check(checklist.shownQuestions == ["✓ Relative dates count from: Sun Dec 6"] && checklist.keysGoToList
              && checklist.rows.allSatisfy { !$0.isWaiting && $0.ticked },
              "Relative question: Enter accepts today, dates every row and folds the question")
        checklist.pressKey(48, "\u{19}", shift: true)
        settle()
        check(checklist.questionHasKeys, "Relative question: Shift-Tab reopens the shared answer box")
        checklist.pressKey(0, "a", command: true)
        checklist.typeInBox("Nov 30")
        checklist.pressKey(36, "\r")
        settle(0.3)
        let expectedStarts = [(1, 19), (2, 19), (3, 19), (7, 19)].map { day, hour in
            cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
        }
        print("      Relative question after older day: \(checklist.shownQuestions)")
        for (index, row) in checklist.rows.enumerated() {
            print("      Relative row \(index + 1) start: \(String(describing: row.draft.start))")
        }
        check(checklist.shownQuestions == ["✓ Relative dates count from: Mon Nov 30"]
              && checklist.rows.map { $0.draft.start } == expectedStarts.map { Optional($0) },
              "Relative question: typing an older day and Enter moves every relative row")
        checklist.close()
        settle()
    }

    private static func checkCalendarPicker(_ check: @escaping (Bool, String) -> Void, model: AppModel, checklist: ChecklistController,
                                            quickAdd: QuickAddController, capture: CaptureController, result: CaptureResult, point: NSPoint) {
        func settle(_ seconds: Double = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func dest(_ name: String) -> Destination { Destination(provider: .google, calendarID: name.lowercased() + "@selfcheck", calendarName: name) }
        let main = CalendarChoice(destination: dest("Main calendar"), colorHex: "#039be5")
        let classes = CalendarChoice(destination: dest("Classes"), colorHex: "#33b679")
        let personal = CalendarChoice(destination: dest("Personal"), colorHex: "#f4511e")
        model.destinationOverride = main.destination
        defer { model.destinationOverride = nil }
        model.testChoices = { [main, personal, classes] }
        defer { model.testChoices = nil }
        quickAdd.defaultCalendar = { model.destination }
        quickAdd.calendarChoices = { model.pickerChoices }
        quickAdd.refreshCalendars = { await model.refreshCalendarChoices() }
        quickAdd.calendarColor = { model.color(of: $0) }

        capture.present(result, near: point)
        settle(0.3)
        print("      Calendar: footer “\(checklist.calendarText)”")
        check(checklist.calendarText == "Calendar: ● Main calendar  ⌘K", "Calendar: the checklist's footer shows the calendar in use with its colour dot and ⌘K")
        checklist.pressKey(40, "k", command: true)
        check(checklist.pickerIsOpen && !checklist.keysGoToList, "Calendar: ⌘K opens the picker with the cursor in its search box")
        print("      Calendar: picker \(checklist.picker.shownLines)")
        check(checklist.picker.shownLines == ["▸ ● Main calendar", "  ● Personal", "  ● Classes"],
              "Calendar: the picker lists your calendars in the order given, on the one in use")
        checklist.picker.type("cla")
        check(checklist.picker.shownLines == ["▸ ● Classes"], "Calendar: typing “cla” leaves only Classes")
        checklist.picker.press(.enter)
        settle()
        check(!checklist.pickerIsOpen && checklist.batchCalendar == classes.destination && checklist.calendarText.hasPrefix("Calendar: ● Classes")
              && checklist.keysGoToList, "Calendar: Enter picks Classes for the whole list; the keys go back to the list")
        while checklist.cursor < checklist.rows.count - 1 { checklist.press(.tab) }
        let before = checklist.panelSize
        checklist.press(.tab)
        check(checklist.pickerIsOpen && checklist.panelSize.height > before.height, "Calendar: Tab past the last row opens the picker (the list grows to show it)")
        checklist.picker.press(.escape)
        check(abs(checklist.panelSize.height - before.height) < 1, "Calendar: closing the picker shrinks the list back (\(Int(before.height)) → \(Int(checklist.panelSize.height)) pt)")
        check(!checklist.pickerIsOpen && checklist.batchCalendar == classes.destination && checklist.keysGoToList,
              "Calendar: Esc closes the picker without changing the calendar")

        // A row's own calendar, in the full popup (⌘E).
        let last = checklist.rows.count - 1
        checklist.press(.commandE)
        settle()
        check(quickAdd.isEditingRow && quickAdd.shownCalendar.hasPrefix("● Classes"), "Calendar: ⌘E shows the row's calendar (the list's) in the popup")
        quickAdd.pressCommandK()
        quickAdd.picker.type("pers")
        quickAdd.picker.press(.enter)
        check(!quickAdd.pickerIsOpen && quickAdd.shownCalendar.hasPrefix("● Personal"), "Calendar: ⌘K in the popup picks Personal for that event")
        quickAdd.pressEnter()
        settle()
        print("      Calendar: rows \(checklist.shownRows)")
        check(checklist.isShown && checklist.shownRows[last].contains("● Personal") && !checklist.shownRows[0].contains("●"),
              "Calendar: back in the list, only that row shows its own calendar (“● Personal”)")
        checklist.pickCalendarForList(main.destination)
        check(checklist.rows.indices.map { checklist.rows[$0].calendar } == checklist.rows.indices.map { $0 == last ? personal.destination : nil }
              && checklist.shownRows[last].contains("● Personal"),
              "Calendar: changing the footer later moves every row except the one changed by hand")
        checklist.pressKey(40, "k", command: true)
        checklist.picker.type("classes")
        checklist.picker.press(.enter)

        var sentTo: [String: String] = [:]
        model.testSend = { item in sentTo[item.draft.title] = item.destination.calendarName; return .sent(eventID: "cal-\(item.draft.title)") }
        model.lastBatchSummaryReset()
        checklist.press(.commandEnter)
        let deadline = Date().addingTimeInterval(3)
        while model.lastBatchSummary == nil && Date() < deadline { settle(0.05) }
        print("      Calendar: sent to \(sentTo.sorted { $0.key < $1.key })")
        let titles = result.events.map(\.draft.title)
        check(sentTo == Dictionary(uniqueKeysWithValues: titles.enumerated().map { ($0.element, $0.offset == last ? "Personal" : "Classes") }),
              "Calendar: ⌘Enter sends each event to its calendar (the list's Classes, the changed row to Personal)")
        check(model.destination == classes.destination, "Calendar: the list's calendar (Classes) is remembered for next time")
        model.bubble.hide()

        // The popup: starts on the remembered calendar; ⌘K picks another for this event; that one is remembered.
        var popupSent: Destination?
        let popup = QuickAddController(parser: QuickAddParser(), calendarName: "Self-check") { draft, text, calendar in
            model.submit(draft, sourceText: text, to: calendar)
            popupSent = calendar
        }
        popup.defaultCalendar = { model.destination }
        popup.calendarChoices = { model.pickerChoices }
        popup.calendarColor = { model.color(of: $0) }
        popup.show()
        popup.typeInTopBox("lunch with sam fri 1pm")
        check(popup.shownCalendar.hasPrefix("● Classes"), "Calendar: the popup starts on the last calendar used (Classes)")
        popup.pressCommandK()
        check(popup.pickerIsOpen, "Calendar: ⌘K opens the popup's picker")
        popup.picker.type("main")
        popup.picker.press(.enter)
        popup.pressEnter()
        settle(0.3)
        check(popupSent == main.destination && model.destination == main.destination,
              "Calendar: Enter adds the event to the calendar picked in the popup, and it's remembered")
        model.bubble.hide()
        checklist.close()
    }

    /// Stands in for your calendars: nothing real is searched or changed.
    @MainActor
    final class StandInCalendar: CalendarEditing {
        var log: [String] = []
        func move(_ e: CalendarEvent, start: Date, end: Date, isAllDay: Bool) async throws -> CalendarEvent {
            log.append("move \(e.title)")
            var m = e; m.start = start; m.end = end; m.isAllDay = isAllDay
            return m
        }
        func delete(_ e: CalendarEvent) async throws { log.append("delete \(e.title)") }
        func restore(_ e: CalendarEvent) async throws -> CalendarEvent { log.append("restore \(e.title)"); return e }
    }

    /// History (accuracy step 4): the window lists each batch; "Undo this batch" works later and asks when events were
    /// changed since. Stand-in calendars only; this model's History is in memory.
    private static func checkHistory(_ check: @escaping (Bool, String) -> Void, model: AppModel, standIn: StandInCalendar,
                                     settle: (Double) -> Void, waitFor: (() -> Bool) -> Void) {
        let window = HistoryWindowController(model: model)
        window.show()
        settle(0.2)
        for r in window.shownRows { print("      History row: \(r)") }
        check(window.shownRows.count == 2 && window.shownRows[0].hasPrefix("Deleted “Dinner with Sam” · Home")
              && window.shownRows[0].hasSuffix("Undo this batch") && window.shownRows[1].hasPrefix("Moved “Midterm 2” · Classes")
              && window.shownRows[1].hasSuffix("Undone"), "History: the delete and the move (already undone) are listed, newest first")
        model.testCurrent = { _ in nil }   // the deleted dinner is gone from the stand-in calendar
        if let deleted = model.batchHistory.entries.first?.id { window.undo(deleted) }
        waitFor { standIn.log.last == "restore Dinner with Sam" }
        settle(0.2)
        window.reload()
        check(standIn.log.last == "restore Dinner with Sam" && model.lastHistoryUndo == "Put back “Dinner with Sam”" && window.shownRows[0].hasSuffix("Undone"
              ) == true, "History: “Undo this batch” puts the deleted event back, and the row says Undone")

        // A checklist batch of 2; one was moved by hand since.
        var removed: [String] = []
        model.testSend = { item in .sent(eventID: "h-\(item.draft.title)") }
        model.testDeleteAdded = { e in removed.append(e.title) }
        let parser = QuickAddParser()
        model.lastBatchSummaryReset()
        model.submitBatch([parser.parse("quiz fri 10am"), parser.parse("lab sat 2pm")], sourceText: "Made-up page\nquiz fri 10am")
        waitFor { model.lastBatchSummary != nil }
        window.reload()
        print("      History row: \(window.shownRows.first ?? "-")")
        check(window.shownRows.first?.hasPrefix("Added 2 events · ") == true && window.shownRows.first?.contains("from “Made-up page”") == true,
              "History: a checklist batch is one row, “Added 2 events … from “Made-up page””")
        guard let batch = model.batchHistory.entries.first else { return }
        model.testCurrent = { e in
            if removed.contains(e.title) { return nil }  // already removed
            var now = e
            if e.title == "Lab" { now.start = now.start.addingTimeInterval(3600); now.end = now.end.addingTimeInterval(3600) }
            return now
        }
        var asked = 0
        window.answerChanged = { _ in asked += 1; return .skipChanged }
        window.undo(batch.id)
        waitFor { model.lastHistoryUndo == "Removed “Quiz”" }
        print("      History question: \(window.lastQuestion ?? "-") · bubble: \(model.lastHistoryUndo ?? "-") · \(model.bubble.shownDetail)")
        check(asked == 1 && window.lastQuestion == "1 event was changed since: Lab" && removed == ["Quiz"],
              "History: an event changed since is asked about; “Skip changed” removes only the others")
        window.reload()
        check(window.shownRows.first?.hasSuffix("Undo this batch") == true, "History: after skipping, the batch can still be undone")
        window.answerChanged = { _ in .all }
        window.undo(batch.id)
        waitFor { removed.count == 2 }
        settle(0.2)
        window.reload()
        check(removed == ["Quiz", "Lab"] && window.shownRows.first?.hasSuffix("Undone") == true, "History: “Undo anyway” removes the changed one too")
        window.close()
        model.testCurrent = nil
    }

    /// "/move" and "/delete" in the real popup with real key presses, against stand-in calendars.
    private static func checkSlashCommands(_ check: @escaping (Bool, String) -> Void) {
        let cal = Calendar.current
        func at(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))! }
        let now = at(10, 6, 18)  // Tue Oct 6 2026, 6 PM
        let classes = Destination(provider: .google, calendarID: "classes", calendarName: "Classes")
        let home = Destination(provider: .apple, calendarID: "Home", calendarName: "Home")
        let events = [
            CalendarEvent(id: "m1", destination: classes, title: "Midterm 1", start: at(10, 21, 9), end: at(10, 21, 9, 50)),
            CalendarEvent(id: "m2", destination: classes, title: "Midterm 2", start: at(11, 18, 9), end: at(11, 18, 9, 50), guestCount: 3, isRecurring: true),
            CalendarEvent(id: "d1", destination: home, title: "Dinner with Sam", start: at(10, 7, 19), end: at(10, 7, 20)),
            CalendarEvent(id: "r1", destination: home, title: "Review", start: at(10, 8, 10), end: at(10, 8, 11), guestCount: 2),
            CalendarEvent(id: "s1", destination: Destination(provider: .apple, calendarID: "speedtest changes", calendarName: "speedtest changes"),
                          title: "Shared studio", start: at(10, 9, 13), end: at(10, 9, 14), notYours: true),
        ]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-selfcheck-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(automaticRetry: false, outboxURL: dir.appendingPathComponent("outbox.json"), historyURL: nil)
        model.openLinks = false  // bubble clicks are recorded, not opened
        var fetches = 0
        model.testFetch = { _ in fetches += 1; return events }
        let standIn = StandInCalendar()
        model.testEditor = standIn
        let quickAdd = QuickAddController(parser: QuickAddParser(), calendarName: "Self-check") { _, _, _ in }
        quickAdd.clock = { now }
        quickAdd.slash = model.makeSlashSession(now: { now })
        quickAdd.onCommand = { model.perform($0) }
        func settle(_ seconds: Double = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func waitFor(_ condition: () -> Bool) { let end = Date().addingTimeInterval(3); while !condition() && Date() < end { settle(0.05) } }

        quickAdd.show()
        // Repeating (milestone 6): the Repeats line shows only for a repeating event.
        quickAdd.typeInTopBox("math 47 lecture mwf 10–10:50")
        settle()
        print("      repeats: \(quickAdd.shownRepeats ?? "hidden")")
        check(quickAdd.shownRepeats?.hasPrefix("Mon, Wed, Fri · until ") == true, "Repeating: “math 47 lecture mwf 10–10:50” shows “Repeats: Mon, Wed, Fri · until …”")
        quickAdd.typeInTopBox("dinner tmr 7pm")
        settle()
        check(quickAdd.shownRepeats == nil, "Repeating: a one-off event has no Repeats line")
        // A captured schedule with no time: the time is left to type, and Enter waits for it.
        var submittedNoTime = 0
        let noTimeAdd = QuickAddController(parser: QuickAddParser(), calendarName: "Self-check") { _, _, _ in submittedNoTime += 1 }
        noTimeAdd.clock = { now }
        let noTime = CaptureExtractor().extract([OCRLine(text: "Classes begin Mon Jan 4 2027", x: 20, y: 20, width: 300, height: 16),
                                                 OCRLine(text: "Lectures meet Mon/Wed/Fri", x: 20, y: 40, width: 300, height: 16)], now: now)
        if let d = noTime.best?.draft {
            noTimeAdd.showCaptured(d, summary: "Lectures meet Mon/Wed/Fri", info: "", near: NSPoint(x: 400, y: 600))
            settle()
            print("      no-time capture: when “\(noTimeAdd.shownWhen)” · \(noTimeAdd.shownMessage) · repeats \(noTimeAdd.shownRepeats ?? "-")")
            noTimeAdd.pressKey(36, "\r")
            settle()
            check(noTimeAdd.isShown && submittedNoTime == 0 && noTimeAdd.shownMessage == QuickAddController.noTimeMessage
                  && noTimeAdd.shownWhen.hasSuffix(", ") && noTimeAdd.focusedField == "When",
                  "Repeating: a captured schedule with no time shows “No time: type one”, the cursor in When, and Enter waits")
            noTimeAdd.typeInWhen(noTimeAdd.shownWhen + "10am")
            noTimeAdd.pressKey(36, "\r")
            settle()
            check(submittedNoTime == 1 && !noTimeAdd.isShown, "Repeating: once a time is typed, Enter adds it")
        } else {
            check(false, "Repeating: the no-time stand-in found no event")
        }
        quickAdd.typeInTopBox("/")
        settle()
        print("      /: \(quickAdd.shownCommandLines)")
        check(quickAdd.shownCommandLines == ["/move    Move an event to a new time", "/delete    Delete an event"],
              "Commands: typing “/” shows /move and /delete")
        quickAdd.typeInTopBox("/re")
        check(quickAdd.shownCommandLines == ["/move (reschedule)    Move an event to a new time"], "Commands: “/re” offers /move (reschedule)")

        quickAdd.typeInTopBox("/move mid")
        settle()
        print("      /move mid: \(quickAdd.shownCommandLines)")
        check(quickAdd.shownCommandLines.count == 2 && quickAdd.shownCommandLines[0] == "Midterm 1    Wed Oct 21, 9:00–9:50 AM    Classes"
              && quickAdd.shownCommandLines[1].hasPrefix("Midterm 2"), "Commands: “/move mid” lists the matches, soonest first, each with its calendar's name")
        check(fetches == 1, "Commands: your calendar is read once when “/” is typed, then filtered as you type (\(fetches) reads)")
        quickAdd.pressKey(125, String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)))
        quickAdd.pressKey(36, "\r")
        settle()
        print("      picked: “\(quickAdd.shownQuery)” · \(quickAdd.shownCommandLines)")
        check(quickAdd.shownQuery == "/move Midterm 2 to ", "Commands: ↓ then Enter picks Midterm 2")
        check(quickAdd.shownCommandLines.contains("Has 3 guests: they won't be notified.")
              && quickAdd.shownCommandLines.contains("Repeating event: only this one changes."),
              "Commands: guests and repeating-event warnings show before confirming")
        quickAdd.typeInTopBox("/move Midterm 2 to fri 3pm")
        check(quickAdd.shownCommandLines.dropFirst().first == "Wed Nov 18, 9:00–9:50 AM  →  Fri Oct 9, 3:00–3:50 PM",
              "Commands: the popup shows old → new, keeping the length")
        quickAdd.pressKey(36, "\r")
        waitFor { model.lastCommandBubble != nil }
        print("      bubble: \(model.lastCommandBubble ?? "none") · \(model.bubble.shownDetail)")
        check(!quickAdd.isShown && model.lastCommandBubble == "Moved “Midterm 2”" && standIn.log == ["move Midterm 2"],
              "Commands: Enter moves it and the bubble says “Moved “Midterm 2””")
        check(model.recent.items.first?.title == "Midterm 2", "Commands: the moved event goes to the top of Recently added")
        check(model.bubble.opensOnClick, "Bubble: “Moved” opens the event when clicked")
        model.bubble.press("Undo")
        waitFor { model.lastCommandBubble != "Moved “Midterm 2”" }
        check(standIn.log == ["move Midterm 2", "move Midterm 2"] && model.lastCommandBubble == "Moved back “Midterm 2”" && model.recent.items.isEmpty,
              "Commands: Undo moves it back")
        model.bubble.clickBody()
        check(model.lastOpened == RecentlyAdded.link(eventID: "m2", destination: classes), "Bubble: clicking “Moved back” opens the event")

        // Delete, then History (replaces the menu's 10-minute "Undo delete").
        quickAdd.show()
        quickAdd.typeInTopBox("/rm din")
        settle()
        quickAdd.pressKey(36, "\r")
        settle()
        print("      delete: \(quickAdd.shownCommandLines)")
        check(quickAdd.shownCommandLines.first == "Delete “Dinner with Sam” · Wed Oct 7?   ⏎ to confirm", "Commands: delete asks “Delete “Dinner with Sam” · Wed Oct 7?”")
        model.bubble.hide()
        quickAdd.pressKey(36, "\r")
        waitFor { model.lastCommandBubble == "Deleted “Dinner with Sam”" }
        check(standIn.log.last == "delete Dinner with Sam", "Commands: the second Enter deletes it")
        model.bubble.clickBody()
        check(model.lastOpened == NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal"),
              "Bubble: clicking “Deleted” (Apple) opens Calendar (Apple has no link for a day)")
        let menu = NSMenu()
        StatusMenu.fill(menu, model: model, .init())
        check(menu.items.contains { $0.title == "History…" } && !menu.items.contains { $0.title.hasPrefix("Undo delete") },
              "Menu: “History…” is there; the old “Undo delete” item is gone")
        checkHistory(check, model: model, standIn: standIn, settle: settle, waitFor: waitFor)

        // Refused: an Apple event with guests. Flagged: a time that has passed.
        model.bubble.hide()
        quickAdd.show()
        quickAdd.typeInTopBox("/delete review")
        settle()
        quickAdd.pressKey(36, "\r")
        quickAdd.pressKey(36, "\r")
        settle()
        check(quickAdd.isShown && quickAdd.shownCommandMessage == "Has guests: change it in Calendar so you control the notices." && standIn.log.count == 4,
              "Commands: an Apple Calendar event with guests is refused, with the reason")
        quickAdd.typeInTopBox("/move Dinner with Sam to today 9am")  // not picked: searches "Dinner with Sam to today 9am"
        quickAdd.typeInTopBox("/move din")
        settle()
        quickAdd.pressKey(36, "\r")
        quickAdd.typeInTopBox(quickAdd.shownQuery + "today 9am")
        check(quickAdd.shownCommandLines.contains("⚠ This time has passed"), "Commands: a new time that has passed says “⚠ This time has passed”")
        quickAdd.typeInTopBox("/move Dinner with Sam to tmr at 9")
        print("      bare hour: \(quickAdd.shownCommandLines.dropFirst().first ?? "")")
        check(quickAdd.shownCommandLines.dropFirst().first == "Wed Oct 7, 7:00–8:00 PM  →  Wed Oct 7, 9:00–10:00 PM (guess)",
              "Commands: “tmr at 9” for a 7 PM dinner is 9 PM, marked as a guess")
        quickAdd.typeInTopBox("/delete shared")
        settle()
        quickAdd.pressKey(36, "\r")
        settle()
        print("      shared: \(quickAdd.shownCommandLines)")
        check(quickAdd.shownCommandLines.contains("⚠ This is on “speedtest changes” — it changes their calendar too."),
              "Commands: an event on a calendar that isn't yours warns before confirming")
        quickAdd.pressKey(53, "\u{1B}")
        check(!quickAdd.isShown, "Commands: Esc closes the popup")

        // An hour that can't be read is said, not ignored.
        quickAdd.show()
        quickAdd.typeInTopBox("/move din")
        settle()
        quickAdd.pressKey(36, "\r")
        quickAdd.typeInTopBox(quickAdd.shownQuery + "wed night 2")
        print("      unreadable hour: \(quickAdd.shownCommandMessage)")
        check(quickAdd.shownCommandMessage == "Couldn't read “2”: type 2am or 2pm", "Commands: an hour that can't be read says “Couldn't read “2”: type 2am or 2pm”")
        quickAdd.pressKey(53, "\u{1B}")

        // Plain quick-add is unchanged.
        quickAdd.show()
        quickAdd.typeInTopBox("lunch tmr 12")
        check(quickAdd.shownTitle == "Lunch" && quickAdd.shownCommandLines.isEmpty, "Commands: typing without “/” is the usual quick-add")
        quickAdd.close()
        model.bubble.hide()
    }

    /// The lines under "Recently added" in a built menu.
    private static func recentLines(_ menu: NSMenu) -> [String] {
        guard let header = menu.items.firstIndex(where: { $0.title == "Recently added" }) else { return [] }
        return menu.items[(header + 1)...].prefix { !$0.isSeparatorItem }.map { $0.attributedTitle?.string ?? $0.title }
    }

    /// Capture without the screen: a drawn picture → real text recognition → the real popup (nothing is saved).
    private static func checkCapture(_ check: @escaping (Bool, String) -> Void) {
        let quickAdd = QuickAddController(parser: QuickAddParser(), calendarName: "Self-check") { _, _, _ in }
        let bubble = BubbleController()
        let capture = CaptureController(quickAdd: quickAdd, bubble: bubble)
        let extractor = CaptureExtractor()
        let point = NSPoint(x: 400, y: 600)

        guard let chat = CaptureController.picture(["Yesterday 9:41 PM", "study group tmr 4pm in Powell Library"]),
              let blank = CaptureController.picture([]) else { check(false, "Capture: draw test pictures"); return }

        // Wait for the launch warm-up (started by CaptureController) to finish, as it would have in the app.
        let warmStart = CFAbsoluteTimeGetCurrent()
        CaptureController.warmUpNow()  // the same warm-up the app runs at launch
        print("      Capture: warm-up at launch took about \(Int((CFAbsoluteTimeGetCurrent() - warmStart) * 1000)) ms (once, in the background)")
        // Like a real capture: the picture is a file that's loaded, deleted at once, then read.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-selfcheck-\(UUID().uuidString).png")
        guard let png = NSBitmapImageRep(cgImage: chat).representation(using: .png, properties: [:]),
              (try? png.write(to: file)) != nil else { check(false, "Capture: write the test picture to a file"); return }
        let t0 = CFAbsoluteTimeGetCurrent()
        let loaded = TextReader.loadAndRemove(file)
        let lines = loaded.flatMap { try? TextReader.read($0) } ?? []
        // "now" is fixed (Tue Dec 1 2026, 10 AM) so "tmr" from yesterday's chat time is the same day every run.
        let fixedNow = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 10))!
        let result = extractor.extract(lines, now: fixedNow)
        capture.present(result, near: point)
        let first = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        // Speed counts the middle of 5 runs (the first one above plus 4 more reads of the same kind of picture).
        var reads = [first]
        if let png = NSBitmapImageRep(cgImage: chat).representation(using: .png, properties: [:]) {
            for _ in 0..<4 {
                let again = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-selfcheck-\(UUID().uuidString).png")
                guard (try? png.write(to: again)) != nil else { break }
                reads.append(timed {
                    let image = TextReader.loadAndRemove(again)
                    _ = extractor.extract(image.flatMap { try? TextReader.read($0) } ?? [], now: fixedNow)
                    capture.present(result, near: point)
                })
            }
        }
        let ms = median(reads)
        print("      Capture timing: \(reads.map { "\($0)" }.joined(separator: " / ")) ms (middle \(ms))")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        print("      Capture: read \(lines.count) lines and showed the popup in \(ms) ms · title “\(quickAdd.shownTitle)” · when “\(quickAdd.shownWhen)” · “\(quickAdd.shownInfo)”")
        check(!FileManager.default.fileExists(atPath: file.path) && !lines.isEmpty, "Capture: the picture's file is deleted before reading, and the text is still read")
        check(quickAdd.isShown && quickAdd.shownTitle == "Study group", "Capture: popup opens with the event read from the picture")
        check(ms <= 300, "Capture: reading + popup within 300 ms (\(ms) ms, middle of 5 runs; the system's capture step itself isn't included)")
        check(quickAdd.shownWhen.hasPrefix("Tue Dec 1, 4:00") && quickAdd.shownInfo.hasPrefix("Read as of"), "Capture: date read relative to the chat time, and it says so")
        quickAdd.close()

        // A slow read (over 250 ms): the popup shows "Reading…" at once, then fills in when the text is read.
        capture.startReading(near: point)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        check(!quickAdd.isShown && !capture.isReadingTagShown, "Capture: a read under 250 ms shows nothing in between")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check(capture.isReadingTagShown && !quickAdd.isShown,
              "Capture: after 250 ms only the small “Reading…” tag is up, not the quick-add box")
        capture.finishReading { capture.present(result, near: point) }
        check(quickAdd.isShown && !capture.isReadingTagShown && quickAdd.shownTitle == "Study group" && quickAdd.shownInfo.hasPrefix("Read as of"),
              "Capture: …then the tag goes and the popup opens with the event")
        quickAdd.close()
        capture.startReading(near: point)
        capture.finishReading { capture.present(result, near: point) }
        quickAdd.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        check(!quickAdd.isShown, "Capture: a fast read never shows “Reading…” afterwards")
        capture.startReading(near: point)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        capture.pressEscOnReadingTag()  // Esc while reading
        let tagGone = !capture.isReadingTagShown
        var shownAfterEsc = false
        capture.finishReading { shownAfterEsc = true }
        check(tagGone && !quickAdd.isShown && !shownAfterEsc, "Capture: Esc while “Reading…” cancels; nothing appears when the read finishes")
        // ⇧⌘D right after the drag (before the tag's 250 ms): the tag never appears over quick-add.
        capture.startReading(near: point)
        quickAdd.show(prefill: "lunch")
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let tagOverQuickAdd = capture.isReadingTagShown
        capture.finishReading { }
        check(!tagOverQuickAdd && quickAdd.isShown && quickAdd.shownTitle == "Lunch",
              "Capture: ⇧⌘D right after the drag: no “Reading…” tag over quick-add, and what you typed stays")
        quickAdd.close()
        capture.startReading(near: point)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        quickAdd.show(prefill: "dinner fri 7pm")  // ⇧⌘D while it says "Reading…"
        var shownAfterQuickAdd = false
        capture.finishReading { shownAfterQuickAdd = true }
        check(quickAdd.isShown && !shownAfterQuickAdd && quickAdd.shownTitle == "Dinner",
              "Capture: ⇧⌘D while “Reading…” switches to quick-add; the finished read doesn't replace what you typed (“\(quickAdd.shownTitle)”)")
        quickAdd.close()
        capture.startReading(near: point)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        capture.finishReading { capture.present(extractor.extract([]), near: point) }
        check(!quickAdd.isShown && bubble.shownTitle == "No text found", "Capture: “Reading…” then no text: the popup goes and the bubble says so")
        bubble.hide()

        // Text but no date: the cursor goes straight to When.
        guard let undated = CaptureController.picture(["Grocery list", "eggs, milk, coffee beans"]) else { return }
        capture.present(extractor.extract((try? TextReader.read(undated)) ?? []), near: point)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check(quickAdd.isShown && quickAdd.focusedField == "When", "Capture: no date found → popup with the cursor in When (\(quickAdd.focusedField))")

        // Reopened with Edit (after a failed save) and typed in the top box: the captured text stays in notes.
        let captured = extractor.extract((try? TextReader.read(chat)) ?? []).best!.draft
        quickAdd.close()
        quickAdd.show(prefill: "study group tmr 4pm", draft: captured)
        quickAdd.typeInTopBox("study group tmr 5pm")
        check(quickAdd.shownNotes == captured.notes, "Capture: Edit then typing keeps the captured text in notes")
        quickAdd.close()

        capture.present(extractor.extract((try? TextReader.read(blank)) ?? []), near: point)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let bubbleTitle = bubble.panel.contentView?.allSubviews(of: NSTextField.self).first?.stringValue ?? ""
        check(bubble.panel.isVisible && bubbleTitle == "No text found" && !quickAdd.isShown, "Capture: nothing readable shows “No text found”, not an empty popup")
        bubble.hide()
    }

    /// Milliseconds a piece of work takes.
    private static func timed(_ work: () -> Void) -> Int {
        let start = CFAbsoluteTimeGetCurrent()
        work()
        return Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
    }

    private static func median(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private static func finish(_ failures: [String]) {
        print(failures.isEmpty ? "App self-check: all passed" : "App self-check: \(failures.count) failed")
        fflush(stdout)
        exit(failures.isEmpty ? 0 : 1)
    }
}

extension NSView {
    func allSubviews<T: NSView>(of type: T.Type) -> [T] {
        subviews.flatMap { sub -> [T] in ((sub as? T).map { [$0] } ?? []) + sub.allSubviews(of: type) }
    }

    func firstSubview<T: NSView>(of type: T.Type) -> T? {
        for sub in subviews {
            if let match = sub as? T { return match }
            if let match = sub.firstSubview(of: type) { return match }
        }
        return nil
    }
}
