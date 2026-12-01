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
        finish(failures)
    }

    /// The bubble: Undo on the title's line at the right, centered on the title; several actions line up under the text.
    private static func checkBubble(_ check: (Bool, String) -> Void) {
        let bubble = BubbleController()
        bubble.show(.success, "Added “Test speedate”", detail: "Tue Dec 1, 3:00 PM", actions: [.init("Undo") {}])
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let content = bubble.panel.contentView,
              let title = content.allSubviews(of: NSTextField.self).first(where: { $0.stringValue.hasPrefix("Added") }),
              let detail = content.allSubviews(of: NSTextField.self).first(where: { $0.stringValue.hasPrefix("Tue") }),
              let undo = content.allSubviews(of: NSButton.self).first(where: { $0.title == "Undo" })
        else { check(false, "Bubble shows title and Undo"); return }
        content.layoutSubtreeIfNeeded()
        func frame(_ v: NSView) -> NSRect { v.convert(v.bounds, to: content) }
        let t = frame(title), u = frame(undo), d = frame(detail), b = content.bounds
        print("      Bubble: \(Int(b.width)) × \(Int(b.height)); title midY \(Int(t.midY)), Undo midY \(Int(u.midY)); right gap \(Int(b.maxX - u.maxX))")
        check(abs(t.midY - u.midY) <= 1, "Bubble: Undo is vertically centered with the title")
        check(u.minX >= max(t.maxX, d.maxX) - 0.5 && b.maxX - u.maxX <= 12, "Bubble: Undo sits at the right, beside the text")
        check(b.height <= 56, "Bubble: compact (two lines of text, tight padding)")
        bubble.hide()

        bubble.show(.failure, "Couldn't add “Test”", detail: "No internet connection.", actions: [.init("Retry") {}, .init("Edit") {}, .init("Discard") {}])
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if let c = bubble.panel.contentView,
           let ft = c.allSubviews(of: NSTextField.self).first(where: { $0.stringValue.hasPrefix("Couldn't") }),
           let retry = c.allSubviews(of: NSButton.self).first(where: { $0.title == "Retry" }) {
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

    /// Capture without the screen: a drawn picture → real text recognition → the real popup (nothing is saved).
    private static func checkCapture(_ check: @escaping (Bool, String) -> Void) {
        let quickAdd = QuickAddController(parser: QuickAddParser(), calendarName: "Self-check") { _, _ in }
        let bubble = BubbleController()
        let capture = CaptureController(quickAdd: quickAdd, bubble: bubble)
        let extractor = CaptureExtractor()
        let point = NSPoint(x: 400, y: 600)

        guard let chat = CaptureController.picture(["Yesterday 9:41 PM", "study group tmr 4pm in Powell Library"]),
              let blank = CaptureController.picture([]) else { check(false, "Capture: draw test pictures"); return }

        // Wait for the launch warm-up (started by CaptureController) to finish, as it would have in the app.
        let warmStart = CFAbsoluteTimeGetCurrent()
        _ = extractor.extract((try? TextReader.read(CaptureController.picture(["Warm up", "lunch fri 1pm"])!)) ?? [])
        print("      Capture: warm-up at launch took about \(Int((CFAbsoluteTimeGetCurrent() - warmStart) * 1000)) ms (once, in the background)")
        // Like a real capture: the picture is a file that's loaded, deleted at once, then read.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-selfcheck-\(UUID().uuidString).png")
        guard let png = NSBitmapImageRep(cgImage: chat).representation(using: .png, properties: [:]),
              (try? png.write(to: file)) != nil else { check(false, "Capture: write the test picture to a file"); return }
        let t0 = CFAbsoluteTimeGetCurrent()
        let loaded = TextReader.loadAndRemove(file)
        let lines = loaded.flatMap { try? TextReader.read($0) } ?? []
        let result = extractor.extract(lines)
        capture.present(result, near: point)
        let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        print("      Capture: read \(lines.count) lines and showed the popup in \(ms) ms · title “\(quickAdd.shownTitle)” · when “\(quickAdd.shownWhen)” · “\(quickAdd.shownInfo)”")
        check(!FileManager.default.fileExists(atPath: file.path) && !lines.isEmpty, "Capture: the picture's file is deleted before reading, and the text is still read")
        check(quickAdd.isShown && quickAdd.shownTitle == "Study group", "Capture: popup opens with the event read from the picture")
        check(ms <= 300, "Capture: reading + popup within 300 ms (\(ms) ms; the system's capture step itself isn't included)")
        check(quickAdd.shownWhen.hasPrefix("Tue Dec 1, 4:00") && quickAdd.shownInfo.hasPrefix("Read as of"), "Capture: date read relative to the chat time, and it says so")
        quickAdd.close()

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
