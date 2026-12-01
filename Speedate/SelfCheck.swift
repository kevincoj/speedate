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
