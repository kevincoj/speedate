import AppKit
import AVFoundation
import CoreImage
import EventKit
import ImageIO
import ScreenCaptureKit
import SpeedateCore
import UniformTypeIdentifiers

/// Records the README demo: `Speedate.app --demo <output folder>` (scripts/record-demo.sh). Never active otherwise.
///
/// It's the real app with scripted input: the same popup, checklist, menu, parser, text reader and Apple Calendar saving,
/// with "now" fixed at Tue Oct 6 2026, 6 PM. It draws its own 800×500 stage (your wallpaper and screen are left
/// alone; everything shows 1.6× bigger than at 1280×800, so it reads at half size), records only Speedate's windows
/// at the screen's 2× sharpness and shrinks that to 1280×800 with a high-quality (Lanczos) filter. Events go to a throwaway "Speedate Demo" calendar On My Mac, which is
/// deleted afterwards; your settings, waiting events and Google calendars are never touched. Every scene is checked
/// against what it should show, and report.txt says plainly if something came out differently.
@MainActor
final class Demo {
    static var isRequested: Bool { CommandLine.arguments.contains("--demo") }
    static let calendarName = "Speedate Demo"
    static let size = NSSize(width: 800, height: 500)
    static let videoSize = NSSize(width: 1280, height: 800)
    static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 6, hour: 18))!

    private let out: URL
    private var report: [String] = []
    private var failures: [String] = []
    private var marks: [String: [(String, Double)]] = [:]

    private var stage: NSWindow!
    private let stageView = StageView(frame: NSRect(origin: .zero, size: Demo.size))
    private var overlay: NSWindow?
    private let overlayView = OverlayView(frame: NSRect(origin: .zero, size: Demo.size))
    private var model: AppModel!
    private var quickAdd: QuickAddController!
    private var checklist: ChecklistController!
    private var capture: CaptureController!
    private let store = EKEventStore()
    private var demoCalendar: EKCalendar?

    static func run() {
        let folder = CommandLine.arguments.drop { $0 != "--demo" }.dropFirst().first.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("demo")
        let demo = Demo(out: folder)
        // Safety stop: a stuck run ends instead of hanging the script (its calendar is removed at the next run).
        DispatchQueue.global().asyncAfter(deadline: .now() + 180) {
            // Its own calendar store, as the app's main thread may be the thing that's stuck.
            var line = "STOP the demo didn't finish within 3 minutes"
            let store = EKEventStore()
            if let id = try? String(contentsOf: folder.appendingPathComponent(".demo-calendar-id"), encoding: .utf8),
               let calendar = store.calendar(withIdentifier: id), calendar.title == Demo.calendarName {
                line += (try? store.removeCalendar(calendar, commit: true)) != nil
                    ? "; “\(Demo.calendarName)” removed" : "; couldn't remove “\(Demo.calendarName)” (the next run removes it, or delete it in Calendar)"
            }
            line += ". Run scripts/record-demo.sh again.\n"
            try? line.write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
            print(line)
            exit(2)
        }
        Task { @MainActor in
            let ok = await demo.record()
            exit(ok ? 0 : 1)
        }
    }

    private init(out: URL) { self.out = out }

    private func note(_ line: String) {
        report.append(line)
        print(line)
    }
    private func expect(_ ok: Bool, _ what: String) {
        note("\(ok ? "OK  " : "DIFF") \(what)")
        if !ok { failures.append(what) }
    }

    // MARK: The whole run

    private func record() async -> Bool {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? report.joined(separator: "\n").appending("\n").write(to: out.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8) }
        note("Speedate demo · \(Date()) · now fixed at Tue Oct 6 2026, 6:00 PM")

        guard CGPreflightScreenCaptureAccess() else {
            note("STOP Speedate has no Screen Recording permission (launch it with `open`, not from a terminal).")
            return false
        }
        do { try await makeCalendar() } catch {
            note("STOP \(error.localizedDescription)")
            return false
        }
        defer {
            removeCalendar()
            try? FileManager.default.removeItem(at: tempFolder)
        }

        guard setUp() else { return false }
        CaptureController.warmUpNow()
        await wait(1.0)

        do {
            let scene1 = out.appendingPathComponent("speedate-scene1-syllabus.mp4")
            let scene2 = out.appendingPathComponent("speedate-scene2-quickadd.mp4")
            try await recordScene(to: scene1, name: "scene1") { await self.sceneSyllabus() }
            try await recordScene(to: scene2, name: "scene2") { await self.sceneQuickAdd() }
            stage.orderOut(nil)

            let both = out.appendingPathComponent("speedate-demo.mp4")
            try await Self.join([scene1, scene2], into: both)
            let gif = out.appendingPathComponent("speedate-demo.gif")
            try await Self.makeGIF(from: both, to: gif)
            try await saveStills(scene1, name: "scene1")
            try await saveStills(scene2, name: "scene2")
            for file in [both, scene1, scene2, gif] {
                let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
                let seconds = file.pathExtension == "mp4" ? (try? await AVURLAsset(url: file).load(.duration).seconds) ?? 0 : 0
                note(String(format: "FILE %@ · %.1f MB%@", file.lastPathComponent, Double(bytes) / 1_000_000,
                            seconds > 0 ? String(format: " · %.1f s", seconds) : ""))
            }
        } catch {
            note("STOP recording failed: \(error.localizedDescription)")
            return false
        }
        note(failures.isEmpty ? "RESULT every scene came out as written" : "RESULT \(failures.count) difference(s): \(failures.joined(separator: "; "))")
        return failures.isEmpty
    }

    // MARK: Throwaway calendar (On My Mac only)

    private struct Stop: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private func makeCalendar() async throws {
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            _ = try? await store.requestFullAccessToEvents()
        }
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            throw Stop("Speedate needs full Calendar access for the demo (System Settings › Privacy & Security › Calendars).")
        }
        // A "Speedate Demo" left by an interrupted run is removed; any other calendar by that name is never touched.
        for calendar in store.calendars(for: .event) where calendar.title == Self.calendarName {
            guard isDemoLeftover(calendar) else {
                throw Stop("A calendar named “\(Self.calendarName)” already exists and has events the demo didn't make; the demo won't use or change it. Delete or rename it in Calendar, then record again.")
            }
            do {
                try store.removeCalendar(calendar, commit: true)
                note("Removed “\(Self.calendarName)” left by an interrupted demo run")
            } catch {
                throw Stop("Couldn't remove “\(Self.calendarName)” left by an interrupted demo run: \(error.localizedDescription). Delete it in Calendar, then record again.")
            }
        }
        // On My Mac if there is one; otherwise iCloud (owner's OK, 2026-12-02). Never Google or any other account.
        let local = store.sources.first { $0.sourceType == .local }
        let iCloud = store.sources.first { $0.sourceType == .calDAV && $0.title == "iCloud" }
        guard let source = local ?? iCloud else {
            throw Stop("This Mac has neither “On My Mac” nor iCloud calendars, so the demo stopped instead of using another account.")
        }
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = Self.calendarName
        calendar.source = source
        let place = source.sourceType == .local ? "On My Mac" : "in iCloud"
        do { try store.saveCalendar(calendar, commit: true) } catch {
            throw Stop("Couldn't create “\(Self.calendarName)” \(place): \(error.localizedDescription). Nothing was created elsewhere.")
        }
        demoCalendar = calendar
        try? calendar.calendarIdentifier.write(to: calendarIDFile, atomically: true, encoding: .utf8)
        note("Calendar “\(Self.calendarName)” created \(place) (deleted at the end)")
    }

    /// Remembers which calendar the demo made, so an interrupted run's calendar can be recognised and removed.
    /// The demo's own outbox lives here and is deleted at the end.
    private let tempFolder = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-demo-\(UUID().uuidString)")
    private var calendarIDFile: URL { out.appendingPathComponent(".demo-calendar-id") }
    static let demoTitles: Set<String> = ["Midterm 1", "Midterm 2", "Project", "Final exam", "Dinner with sam"]

    /// The calendar the last run made (by its ID), or one holding nothing but the demo's own events.
    private func isDemoLeftover(_ calendar: EKCalendar) -> Bool {
        // Only places the demo itself could have made it: On My Mac or iCloud (never Google or another account).
        let source = calendar.source
        guard source?.sourceType == .local || (source?.sourceType == .calDAV && source?.title == "iCloud") else { return false }
        if let id = try? String(contentsOf: calendarIDFile, encoding: .utf8), id == calendar.calendarIdentifier { return true }
        let range = store.predicateForEvents(withStart: Self.now.addingTimeInterval(-86_400 * 365),
                                             end: Self.now.addingTimeInterval(86_400 * 365), calendars: [calendar])
        let events = store.events(matching: range)
        return events.count <= Self.demoTitles.count && events.allSatisfy { Self.demoTitles.contains($0.title ?? "") }
    }

    private func removeCalendar() {
        guard let calendar = demoCalendar else { return }
        store.refreshSourcesIfNecessary()
        let range = store.predicateForEvents(withStart: Self.now.addingTimeInterval(-86_400 * 30),
                                             end: Self.now.addingTimeInterval(86_400 * 120), calendars: [calendar])
        let events = store.events(matching: range)
        for e in events { try? store.remove(e, span: .thisEvent, commit: false) }
        try? store.commit()
        do {
            try store.removeCalendar(calendar, commit: true)
            note("Calendar “\(Self.calendarName)” and its \(events.count) demo events removed")
            try? FileManager.default.removeItem(at: calendarIDFile)
        } catch {
            note("WARN couldn't remove “\(Self.calendarName)”: \(error.localizedDescription) (delete it in Calendar)")
        }
        demoCalendar = nil
    }

    // MARK: Stage and the real app parts

    private func setUp() -> Bool {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let visible = screen.visibleFrame
        guard visible.width >= Self.size.width, visible.height >= Self.size.height, screen.backingScaleFactor >= 2 else {
            note("STOP the demo needs a 2× (Retina) screen with at least 800×500 pt free; this one is \(Int(visible.width))×\(Int(visible.height)) at \(screen.backingScaleFactor)×")
            return false
        }
        let frame = NSRect(x: visible.midX - Self.size.width / 2, y: visible.midY - Self.size.height / 2,
                           width: Self.size.width, height: Self.size.height).integral
        stage = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        stage.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)  // over other apps, under Speedate's popups
        stage.isOpaque = true
        stage.hasShadow = false
        stage.contentView = stageView
        stage.isReleasedWhenClosed = false
        NSApp.activate(ignoringOtherApps: true)
        stage.orderFrontRegardless()

        // The drag box and pointer, above the stage but under Speedate's popups and menu.
        let over = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        over.isOpaque = false
        over.backgroundColor = .clear
        over.hasShadow = false
        over.level = stage.level
        over.ignoresMouseEvents = true
        over.contentView = overlayView
        over.isReleasedWhenClosed = false
        over.order(.above, relativeTo: stage.windowNumber)
        overlay = over

        let dir = tempFolder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        model = AppModel(automaticRetry: false, outboxURL: dir.appendingPathComponent("outbox.json"), historyURL: nil)
        model.destinationOverride = Destination(provider: .apple, calendarID: Self.calendarName, calendarName: Self.calendarName)
        let parser = QuickAddParser()
        quickAdd = QuickAddController(parser: parser, calendarName: model.destinationName) { [weak self] draft, text in
            self?.model.submit(draft, sourceText: text)
        }
        quickAdd.clock = { Demo.now }
        checklist = ChecklistController(model: model, quickAdd: quickAdd)
        capture = CaptureController(quickAdd: quickAdd, bubble: model.bubble)
        capture.checklist = checklist
        capture.clock = { Demo.now }
        // The stage stands in for the screen: popups place themselves in it by their usual rules,
        // and the bubble shows under the stage's menu bar icon, as it does under the real one.
        var usable = frame  // like the screen's visible area: not over the menu bar
        usable.size.height -= StageView.menuBarHeight
        quickAdd.placementBounds = usable
        checklist.placementBounds = usable
        model.bubble.panel.hasShadow = false  // its shadow edge records as stray lines
        model.bubble.anchor = { [weak self] in
            guard let self else { return nil }
            let icon = StageView.menuIcon
            let top = self.screenPoint(NSPoint(x: icon.minX, y: icon.maxY))
            return NSRect(x: top.x, y: top.y, width: icon.width, height: 0)
        }
        return true
    }

    /// A point in the stage (top-left origin) on screen (bottom-left origin), and a stage rect for screencapture -R.
    private func screenPoint(_ p: NSPoint) -> NSPoint { NSPoint(x: stage.frame.minX + p.x, y: stage.frame.maxY - p.y) }
    private func captureRect(_ r: NSRect) -> CGRect {
        let main = NSScreen.screens[0].frame  // screencapture counts from the top left of the main display
        return CGRect(x: stage.frame.minX + r.minX, y: main.maxY - stage.frame.maxY + r.minY, width: r.width, height: r.height)
    }

    // MARK: Scene 1: syllabus → calendar

    private func sceneSyllabus() async {
        stageView.scene = .syllabus
        await stageView.titleCard("Syllabus → calendar in 3 seconds", hold: 1.5)
        await wait(0.5)

        stageView.caption("⇧⌘E")
        mark("scene1", "⇧⌘E")
        let box = StageView.dragArea
        await animateDrag(box)
        overlayView.box = .zero
        capture.captureRegion(captureRect(box), dragEnd: screenPoint(NSPoint(x: box.maxX, y: box.maxY)))
        let shown = await waitUntil(4) { self.checklist.isShown }
        stageView.caption(nil)
        await wait(0.15)
        mark("scene1", "checklist")
        expect(shown, "Scene 1: the checklist appears after the drag")
        let rows = checklist.rows
        let wanted: [(String, String, String, Bool)] = [
            ("Midterm 1", "Fri Oct 23, 11:00–11:50 AM", "Pine Hall 120", false),
            ("Midterm 2", "Fri Nov 20, 11:00–11:50 AM", "Pine Hall 120", false),
            ("Project", "Fri Dec 4, 11:59 PM", "", true),
            ("Final exam", "Mon Dec 7, 11:30 AM–2:30 PM", "Pine Hall 120", false),
        ]
        note("Scene 1 rows: " + rows.map { "\($0.ticked ? "☑" : "☐") \($0.draft.title) · \(Self.when($0.draft)) · \($0.draft.location)\($0.draft.isDeadline ? " · deadline" : "")" }.joined(separator: " | "))
        expect(rows.count == 4, "Scene 1: 4 rows (got \(rows.count))")
        for (row, w) in zip(rows, wanted) {
            expect(row.draft.title == w.0 && Self.when(row.draft) == w.1 && row.draft.location == w.2 && row.draft.isDeadline == w.3 && row.ticked,
                   "Scene 1: \(w.0) · \(w.1)\(w.2.isEmpty ? "" : " · " + w.2)\(w.3 ? " · deadline" : "") · ticked")
        }
        expect(stage.frame.contains(checklist.panelFrame), "Scene 1: the checklist is fully inside the recording")
        expect(checklist.panelFrame.maxY <= screenPoint(NSPoint(x: 0, y: box.maxY)).y, "Scene 1: the checklist opens below the table, leaving it visible")
        await wait(1.6)

        stageView.caption("Enter")
        mark("scene1", "Enter")
        checklist.pressKey(36, "\r")
        let added = await waitUntil(5) { self.model.lastBatchSummary != nil }
        await wait(0.15)
        mark("scene1", "bubble")
        expect(added && model.lastBatchSummary == "Added 4 events", "Scene 1: bubble “Added 4 events” (got “\(model.lastBatchSummary ?? "none")”)")
        await wait(0.6)
        stageView.caption(nil)
        await wait(0.7)

        let saved = readBack()
        note("Scene 1 read back from “\(Self.calendarName)”: " + saved.map { "\($0.title ?? "") · \(Self.when($0))" }.joined(separator: " | "))
        expect(saved.count == 4, "Scene 1: 4 events saved in “\(Self.calendarName)” (found \(saved.count))")

        // Ending: the real menu, opened from the stage's menu bar icon, lists the 4 new events.
        model.bubble.hide()
        let icon = StageView.menuIcon
        await movePointer(to: NSPoint(x: icon.midX + 2, y: icon.midY + 3), from: NSPoint(x: 470, y: 300))
        let menu = NSMenu()
        StatusMenu.fill(menu, model: model, menuActions())
        let lines = Self.recentLines(menu)
        note("Scene 1 menu, Recently added: " + lines.joined(separator: " | ").replacingOccurrences(of: "\t", with: " · "))
        expect(lines == ["Final exam\tMon Dec 7, 11:30 AM", "Project\tdue Fri Dec 4, 11:59 PM",
                         "Midterm 2\tFri Nov 20, 11:00 AM", "Midterm 1\tFri Oct 23, 11:00 AM"],
               "Scene 1: the menu's Recently added lists the 4 new events, newest first")
        stageView.menuOpen = true
        let width = menu.size.width
        let at = screenPoint(NSPoint(x: min(icon.minX - 6, Self.size.width - width - 6), y: StageView.menuBarHeight + 1))
        // Opened from the run loop rather than the main queue, so the script keeps going while it's open;
        // timers that also run while a menu is open look at it and close it.
        var menuFrame: NSRect?
        var closed = false
        RunLoop.main.perform(inModes: [.default]) {
            menu.popUp(positioning: nil, at: at, in: nil)  // returns when the menu closes
            closed = true
        }
        let look = Timer(timeInterval: 0.4, repeats: false) { _ in
            menuFrame = NSApp.windows.first { $0.isVisible && $0.className.contains("Menu") }?.frame
        }
        let close = Timer(timeInterval: 3.0, repeats: false) { _ in menu.cancelTracking() }
        RunLoop.main.add(look, forMode: .common)
        RunLoop.main.add(close, forMode: .common)
        mark("scene1", "menu", offset: 0.5)
        _ = await waitUntil(6) { closed }
        expect(menuFrame != nil, "Scene 1: the menu opens")
        if let menuFrame { expect(stage.frame.contains(menuFrame), "Scene 1: the menu is fully inside the recording") }
        stageView.menuOpen = false
        overlayView.pointer = nil
        await wait(0.1)
    }

    private func menuActions() -> StatusMenu.Actions {
        var a = StatusMenu.Actions()
        let keys = Shortcuts()  // reads your shortcut settings; registers nothing
        a.quickAddKey = keys.combo(.quickAdd)?.display
        a.captureKey = keys.combo(.capture)?.display
        return a
    }

    static func recentLines(_ menu: NSMenu) -> [String] {
        guard let header = menu.items.firstIndex(where: { $0.title == "Recently added" }) else { return [] }
        return menu.items[(header + 1)...].prefix { !$0.isSeparatorItem }.map { $0.attributedTitle?.string ?? $0.title }
    }

    private func readBack() -> [EKEvent] {
        guard let calendar = demoCalendar else { return [] }
        let reader = EKEventStore()  // a fresh look at what's really in the calendar
        guard let cal = reader.calendar(withIdentifier: calendar.calendarIdentifier) else { return [] }
        let range = reader.predicateForEvents(withStart: Self.now, end: Self.now.addingTimeInterval(86_400 * 100), calendars: [cal])
        return reader.events(matching: range).sorted { $0.startDate < $1.startDate }
    }

    private func animateDrag(_ box: NSRect) async {
        let steps = 24
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2  // ease in-out
            overlayView.box = NSRect(x: box.minX, y: box.minY, width: box.width * e, height: box.height * e)
            await wait(0.75 / Double(steps))
        }
        await wait(0.2)
    }

    private func movePointer(to end: NSPoint, from start: NSPoint) async {
        let steps = 18
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let e = 1 - pow(1 - t, 3)  // ease out
            overlayView.pointer = NSPoint(x: start.x + (end.x - start.x) * e, y: start.y + (end.y - start.y) * e)
            await wait(0.55 / Double(steps))
        }
        await wait(0.15)
    }

    // MARK: Scene 2: quick-add

    private func sceneQuickAdd() async {
        stageView.scene = .chat
        await stageView.titleCard("Quick-add from anywhere", hold: 1.1)
        await wait(0.2)
        stageView.caption("⇧⌘D")
        mark("scene2", "⇧⌘D")
        quickAdd.show()
        await wait(0.45)
        stageView.caption(nil)
        for ch in "dinner with sam tmr 7" {
            quickAdd.typeInTopBoxKey(String(ch))
            await wait(ch == " " ? 0.11 : Double.random(in: 0.055...0.095))
        }
        mark("scene2", "typed")
        await wait(0.25)
        note("Scene 2 popup: “\(quickAdd.shownTitle)” · “\(quickAdd.shownWhen)”")
        expect(quickAdd.shownTitle == "Dinner with sam" && quickAdd.shownWhen == "Wed Oct 7, 7:00–8:00 PM",
               "Scene 2: fields fill in as Dinner with sam · Wed Oct 7, 7:00–8:00 PM")
        expect(stage.frame.contains(quickAdd.panelFrame), "Scene 2: the popup is fully inside the recording")
        await wait(0.6)
        stageView.caption("Enter")
        mark("scene2", "Enter")
        quickAdd.pressEnter()
        let added = await waitUntil(4) { self.model.bubble.panel.isVisible && self.model.bubble.shownTitle.hasPrefix("Added") }
        await wait(0.15)
        mark("scene2", "bubble")
        expect(added && model.bubble.shownTitle == "Added “Dinner with sam”", "Scene 2: bubble “Added “Dinner with sam”” (got “\(model.bubble.shownTitle)”)")
        await wait(0.6)
        stageView.caption(nil)
        await wait(0.8)
        model.bubble.hide()
    }

    // MARK: Helpers

    private var sceneStart = Date()
    private func mark(_ scene: String, _ what: String, offset: Double = 0) {
        marks[scene, default: []].append((what, Date().timeIntervalSince(sceneStart) + offset))
    }

    private func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private func waitUntil(_ timeout: Double, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { return false }
            await wait(0.02)
        }
        return true
    }

    static func when(_ d: EventDraft) -> String {
        guard let s = d.start, let e = d.end else { return "none" }
        return when(start: s, end: e, deadline: d.isDeadline)
    }
    static func when(_ e: EKEvent) -> String { when(start: e.startDate, end: e.endDate, deadline: false) }
    static func when(start: Date, end: Date, deadline: Bool) -> String {
        let day = DateFormatter(), time = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); time.locale = day.locale
        day.dateFormat = "EEE MMM d"
        time.dateFormat = "h:mm a"
        if deadline { return "\(day.string(from: end)), \(time.string(from: end))" }
        let a = time.string(from: start), b = time.string(from: end)
        let sameHalf = a.suffix(2) == b.suffix(2)
        return "\(day.string(from: start)), \(sameHalf ? String(a.dropLast(3)) : a)–\(b)"
    }

    // MARK: Recording (ScreenCaptureKit at 2× → Lanczos to 1280×800 → H.264), joining, GIF, stills

    private func recordScene(to url: URL, name: String, _ body: () async -> Void) async throws {
        try? FileManager.default.removeItem(at: url)
        let recorder = try await Recorder(window: stage, output: Self.videoSize, url: url)
        try await recorder.start()
        sceneStart = Date()
        await wait(0.15)
        await body()
        try await recorder.stop()
        note("Recorded \(url.lastPathComponent) (\(recorder.sourceSize) px → \(Int(Self.videoSize.width))×\(Int(Self.videoSize.height)), \(recorder.frames) frames)")
    }

    static func join(_ parts: [URL], into url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return }
        var at = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let duration = try await asset.load(.duration)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: at)
            at = at + duration
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { return }
        try await export.export(to: url, as: .mp4)
    }

    private static let ci = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

    /// Shrinks with a Lanczos filter (sharp text, no jagged edges).
    static func scaled(_ image: CGImage, width: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let s = width / input.extent.width
        let out = input.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1])
        return ci.createCGImage(out, from: CGRect(x: 0, y: 0, width: (input.extent.width * s).rounded(), height: (input.extent.height * s).rounded()))
    }

    /// An animated GIF that loops, 640×400 (the README's width); unchanged frames are merged.
    static func makeGIF(from video: URL, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        for (fps, width) in [(10.0, 640.0), (8.0, 640.0), (6.0, 640.0), (6.0, 560.0)] {
            let asset = AVURLAsset(url: video)
            let duration = try await asset.load(.duration).seconds
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            var frames: [(CGImage, Double)] = []
            var lastData: Data?
            var t = 0.0
            while t < duration - 0.01 {
                let full = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
                guard let image = scaled(full, width: width) else { break }
                let data = image.dataProvider?.data as Data?
                if let data, data == lastData, !frames.isEmpty { frames[frames.count - 1].1 += 1 / fps } else { frames.append((image, 1 / fps)) }
                lastData = data
                t += 1 / fps
            }
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return }
            CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            for (image, delay) in frames {
                CGImageDestinationAddImage(dest, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay,
                                                                                         kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
            }
            CGImageDestinationFinalize(dest)
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            if bytes <= 5_000_000 { return }
        }
    }

    /// Full-size (1280×800) stills at each step, plus half-size ones to check the text still reads.
    private func saveStills(_ video: URL, name: String) async throws {
        let folder = out.appendingPathComponent("frames")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let times = [("title", 0.8)] + (marks[name] ?? []).map { ($0.0, $0.1 + 0.4) }
        for (i, (what, t)) in times.enumerated() {
            guard let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image else { continue }
            let base = "\(name)-\(i + 1)-\(what.filter(\.isLetter).lowercased())"
            Self.writePNG(image, folder.appendingPathComponent(base + ".png"))
            if let half = Self.scaled(image, width: image.width == 0 ? 640 : CGFloat(image.width) / 2) {
                Self.writePNG(half, folder.appendingPathComponent("half-" + base + ".png"))
            }
        }
    }

    private static func writePNG(_ image: CGImage, _ url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}

/// Records the stage's area at the screen's full (2×) resolution, showing only Speedate's own windows (no other apps,
/// no pointer), and shrinks each frame to the video size with a Lanczos filter before encoding.
private final class Recorder: NSObject, SCStreamOutput, @unchecked Sendable {
    private let stream: SCStream
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let queue = DispatchQueue(label: "speedate.demo.recorder")
    private let ci = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private let output: CGSize
    private var started = false
    private(set) var frames = 0
    let sourceSize: String

    @MainActor
    init(window: NSWindow, output: NSSize, url: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screen = window.screen ?? NSScreen.main!
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == displayID }),
              let me = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) else {
            throw NSError(domain: "Demo", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't find the display or Speedate's windows to record"])
        }
        let filter = SCContentFilter(display: display, including: [me], exceptingWindows: [])
        let config = SCStreamConfiguration()
        let f = window.frame, s = screen.frame
        let scale = screen.backingScaleFactor
        config.sourceRect = CGRect(x: f.minX - s.minX, y: s.maxY - f.maxY, width: f.width, height: f.height)
        config.width = Int(f.width * scale)  // every screen pixel: 1600×1000 for the 800×500 stage
        config.height = Int(f.height * scale)
        config.showsCursor = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 6
        config.backgroundColor = .black
        sourceSize = "\(config.width)×\(config.height)"
        self.output = output
        stream = SCStream(filter: filter, configuration: config, delegate: nil)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(output.width),
            AVVideoHeightKey: Int(output.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_400_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 90,
                AVVideoExpectedSourceFrameRateKey: 30,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(output.width),
            kCVPixelBufferHeightKey as String: Int(output.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ])
        writer.add(input)
        super.init()
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    }

    func start() async throws {
        writer.startWriting()
        try await stream.startCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let source = CMSampleBufferGetImageBuffer(buffer), let pool = adaptor.pixelBufferPool else { return }
        let time = buffer.presentationTimeStamp
        if !started {
            writer.startSession(atSourceTime: time)
            started = true
        }
        guard input.isReadyForMoreMediaData else { return }
        var target: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target)
        guard let target else { return }
        let image = CIImage(cvPixelBuffer: source)
        let s = output.width / image.extent.width
        let small = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1])
        ci.render(small, to: target, bounds: CGRect(origin: .zero, size: output), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        if adaptor.append(target, withPresentationTime: time) { frames += 1 }
    }

    func stop() async throws {
        try await stream.stopCapture()
        let end = CMClockGetTime(CMClockGetHostTimeClock())  // keep the last still moment in the video
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                if self.started { self.writer.endSession(atSourceTime: end) }
                self.input.markAsFinished()
                self.writer.finishWriting { done.resume() }
            }
        }
        if writer.status == .failed { throw writer.error ?? NSError(domain: "Demo", code: 2) }
    }
}

/// The animated selection rectangle (like the system's drag-to-capture) and a pointer for the menu bar click.
private final class OverlayView: NSView {
    override var isFlipped: Bool { true }
    var box: NSRect = .zero { didSet { needsDisplay = true } }
    var pointer: NSPoint? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        if box.width > 1 {
            NSColor(white: 0, alpha: 0.18).setFill()
            let outside = NSBezierPath(rect: bounds)
            outside.append(NSBezierPath(rect: box).reversed)
            outside.fill()
            NSColor(calibratedRed: 0.2, green: 0.5, blue: 1, alpha: 0.10).setFill()
            box.fill()
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: box.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 1
            border.setLineDash([5, 3], count: 2, phase: 0)
            border.stroke()
            // crosshair at the drag point
            let p = NSPoint(x: box.maxX, y: box.maxY)
            NSColor.black.setStroke()
            for (a, b) in [(NSPoint(x: p.x - 9, y: p.y), NSPoint(x: p.x + 9, y: p.y)), (NSPoint(x: p.x, y: p.y - 9), NSPoint(x: p.x, y: p.y + 9))] {
                let l = NSBezierPath(); l.move(to: a); l.line(to: b); l.lineWidth = 1.5; l.stroke()
            }
        }
        if let pointer {
            let arrow = NSCursor.arrow
            let image = arrow.image
            image.draw(in: NSRect(x: pointer.x - arrow.hotSpot.x, y: pointer.y - arrow.hotSpot.y, width: image.size.width, height: image.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

/// Everything drawn behind Speedate's own windows: a stand-in menu bar, a made-up syllabus PDF, a made-up chat,
/// title cards and key captions. Sized for an 800×500 stage that becomes a 1280×800 video.
@MainActor
final class StageView: NSView {
    enum Scene { case syllabus, chat }

    override var isFlipped: Bool { true }
    var scene: Scene = .syllabus { didSet { needsDisplay = true } }
    var menuOpen = false { didSet { needsDisplay = true } }
    private let titleLabel = NSTextField(labelWithString: "")
    private let titleCardView = NSView()
    private let captionLabel = NSTextField(labelWithString: "")
    private let captionView = NSView()

    static let menuBarHeight: CGFloat = 24
    /// Speedate's icon in the stand-in menu bar (stage coordinates, top left).
    static let menuIcon = NSRect(x: 524, y: 0, width: 30, height: 24)
    /// The drag covers the "Exams and deadlines" heading and table.
    static let dragArea = NSRect(x: 96, y: 88, width: 500, height: 128)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        titleCardView.wantsLayer = true
        titleCardView.layer?.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 0.97).cgColor
        titleCardView.frame = bounds
        titleCardView.alphaValue = 0
        titleLabel.font = .systemFont(ofSize: 34, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.alignment = .center
        titleLabel.frame = NSRect(x: 0, y: bounds.midY - 26, width: bounds.width, height: 48)
        titleCardView.addSubview(titleLabel)
        addSubview(titleCardView)

        captionView.wantsLayer = true
        captionView.layer?.backgroundColor = NSColor(calibratedWhite: 0.1, alpha: 0.88).cgColor
        captionView.layer?.cornerRadius = 10
        captionView.alphaValue = 0
        captionLabel.font = .systemFont(ofSize: 24, weight: .medium)
        captionLabel.textColor = .white
        captionLabel.alignment = .center
        captionView.addSubview(captionLabel)
        addSubview(captionView)
    }
    required init?(coder: NSCoder) { nil }

    func titleCard(_ text: String, hold: Double) async {
        titleLabel.stringValue = text
        titleCardView.alphaValue = 1
        try? await Task.sleep(nanoseconds: UInt64(hold * 1e9))
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.35; self.titleCardView.animator().alphaValue = 0 }, completionHandler: nil)
        try? await Task.sleep(nanoseconds: 350_000_000)
    }

    /// Key captions sit at the bottom left, clear of the popups.
    func caption(_ text: String?) {
        guard let text else {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; self.captionView.animator().alphaValue = 0 }, completionHandler: nil)
            return
        }
        captionLabel.stringValue = text
        captionLabel.sizeToFit()
        let w = max(92, captionLabel.frame.width + 36), h: CGFloat = 46
        captionView.frame = NSRect(x: 18, y: bounds.height - h - 16, width: w, height: h)
        captionLabel.frame = NSRect(x: 0, y: (h - captionLabel.frame.height) / 2, width: w, height: captionLabel.frame.height)
        captionView.alphaValue = 1
    }

    override func draw(_ dirtyRect: NSRect) {
        switch scene {
        case .syllabus: drawSyllabus()
        case .chat: drawChat()
        }
        drawMenuBar()
    }

    private func text(_ s: String, _ p: NSPoint, size: CGFloat, weight: NSFont.Weight = .regular, serif: Bool = false,
                      color: NSColor = .black, width: CGFloat? = nil) {
        let font: NSFont = serif ? (NSFont(name: weight == .regular ? "Times New Roman" : "Times New Roman Bold", size: size) ?? .systemFont(ofSize: size))
                                 : .systemFont(ofSize: size, weight: weight)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let width {
            (s as NSString).draw(with: NSRect(x: p.x, y: p.y, width: width, height: 400), options: [.usesLineFragmentOrigin], attributes: attrs)
        } else {
            (s as NSString).draw(at: p, withAttributes: attrs)
        }
    }

    // A plain menu bar: Speedate's icon among a few status icons, and the demo's fixed date and time.
    private func drawMenuBar() {
        let bar = NSRect(x: 0, y: 0, width: bounds.width, height: Self.menuBarHeight)
        NSColor(calibratedWhite: 0.94, alpha: 1).setFill()
        bar.fill()
        NSColor(calibratedWhite: 0.8, alpha: 1).setFill()
        NSRect(x: 0, y: bar.maxY - 0.5, width: bounds.width, height: 0.5).fill()
        if menuOpen {
            NSColor(calibratedWhite: 0, alpha: 0.14).setFill()
            NSBezierPath(roundedRect: Self.menuIcon.insetBy(dx: 0, dy: 3), xRadius: 5, yRadius: 5).fill()
        }
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        func symbol(_ name: String, at x: CGFloat) {
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
            let tinted = NSImage(size: image.size, flipped: false) { r in
                image.draw(in: r)
                NSColor(calibratedWhite: 0.1, alpha: 1).set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: x - image.size.width / 2, y: (Self.menuBarHeight - image.size.height) / 2,
                                   width: image.size.width, height: image.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        symbol("calendar.badge.plus", at: Self.menuIcon.midX)
        symbol("wifi", at: 580)
        symbol("battery.75percent", at: 614)
        let clock = "Tue Oct 6  6:00 PM"
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor(calibratedWhite: 0.1, alpha: 1)]
        let w = (clock as NSString).size(withAttributes: attrs).width
        (clock as NSString).draw(at: NSPoint(x: bounds.width - w - 14, y: 4), withAttributes: attrs)
    }

    // A PDF open in a viewer, zoomed in on the exams table.
    private func drawSyllabus() {
        NSColor(calibratedRed: 0.32, green: 0.34, blue: 0.35, alpha: 1).setFill()
        bounds.fill()
        let page = NSRect(x: 62, y: 14, width: 676, height: 600)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 10
        shadow.shadowColor = NSColor(white: 0, alpha: 0.45)
        shadow.set()
        NSColor.white.setFill()
        page.fill()
        NSGraphicsContext.restoreGraphicsState()

        let x: CGFloat = 108, w: CGFloat = 584
        text("CS 101 · Intro to Programming · Fall 2026", NSPoint(x: x, y: 38), size: 21, weight: .bold, serif: true)
        text("Python from the ground up: two midterms, a final project and a final exam.", NSPoint(x: x, y: 66), size: 14.5, serif: true, width: w)

        text("Exams and deadlines", NSPoint(x: x, y: 96), size: 16.5, weight: .bold, serif: true)
        let rows: [[String]] = [
            ["Midterm 1", "Fri Oct 23", "11:00–11:50 AM", "Pine Hall 120"],
            ["Midterm 2", "Fri Nov 20", "11:00–11:50 AM", "Pine Hall 120"],
            ["Project", "Due Fri Dec 4, 11:59 PM", "", ""],
            ["Final exam", "Mon Dec 7", "11:30 AM–2:30 PM", "Pine Hall 120"],
        ]
        let cols: [CGFloat] = [0, 104, 214, 362]
        NSColor(white: 0.8, alpha: 1).setFill()
        for (i, row) in rows.enumerated() {
            let y = 125 + CGFloat(i) * 23
            NSRect(x: x, y: y - 3, width: 470, height: 0.7).fill()
            for (c, cell) in row.enumerated() where !cell.isEmpty {
                text(cell, NSPoint(x: x + cols[c], y: y), size: 15, serif: true)
            }
        }
        NSRect(x: x, y: 125 + 4 * 23 - 3, width: 470, height: 0.7).fill()

        text("Late projects lose 10% per day. Grading: homework 30%, project 20%, midterms 30%, final exam 20%.",
             NSPoint(x: x, y: 232), size: 14.5, serif: true, width: w)
        text("Academic integrity", NSPoint(x: x, y: 286), size: 16.5, weight: .bold, serif: true)
        text("You may discuss ideas with classmates, but all code you submit must be your own. Cite any outside sources in your comments.",
             NSPoint(x: x, y: 312), size: 14.5, serif: true, width: w)
    }

    // A made-up chat app.
    private func drawChat() {
        NSColor(calibratedRed: 0.86, green: 0.88, blue: 0.9, alpha: 1).setFill()
        bounds.fill()
        let window = NSRect(x: 40, y: 48, width: 720, height: 430)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 16
        shadow.shadowColor = NSColor(white: 0, alpha: 0.25)
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: window, xRadius: 12, yRadius: 12).fill()
        NSGraphicsContext.restoreGraphicsState()
        // sidebar
        let side: CGFloat = 210
        NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: window.minX, y: window.minY, width: side, height: window.height), xRadius: 12, yRadius: 12).fill()
        NSRect(x: window.minX + side - 12, y: window.minY, width: 12, height: window.height).fill()
        for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            c.setFill(); NSBezierPath(ovalIn: NSRect(x: window.minX + 16 + CGFloat(i) * 19, y: window.minY + 14, width: 12, height: 12)).fill()
        }
        let chats = [("Sam", "yes! what time?"), ("Study group", "notes are up"), ("Alex", "see you at the gym")]
        for (i, chat) in chats.enumerated() {
            let y = window.minY + 46 + CGFloat(i) * 58
            if i == 0 { NSColor(calibratedRed: 0.2, green: 0.5, blue: 1, alpha: 1).setFill(); NSBezierPath(roundedRect: NSRect(x: window.minX + 8, y: y - 6, width: side - 16, height: 52), xRadius: 8, yRadius: 8).fill() }
            let fg: NSColor = i == 0 ? .white : .black
            NSColor(calibratedWhite: i == 0 ? 1 : 0.8, alpha: i == 0 ? 0.3 : 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: window.minX + 16, y: y, width: 36, height: 36)).fill()
            text(chat.0, NSPoint(x: window.minX + 62, y: y), size: 15, weight: .semibold, color: fg)
            text(chat.1, NSPoint(x: window.minX + 62, y: y + 19), size: 13.5, color: i == 0 ? .white : .gray)
        }
        // conversation
        text("Sam", NSPoint(x: window.minX + side + 20, y: window.minY + 14), size: 16, weight: .semibold)
        NSColor(white: 0.9, alpha: 1).setFill()
        NSRect(x: window.minX + side, y: window.minY + 46, width: window.width - side, height: 1).fill()
        let messages: [(String, Bool)] = [("are we still doing dinner this week?", false),
                                          ("yes!! tomorrow works for me", true),
                                          ("perfect. what time?", false),
                                          ("7? I'll add it to my calendar", true)]
        var y = window.minY + 66
        for (m, mine) in messages {
            let font = NSFont.systemFont(ofSize: 15.5)
            let size = (m as NSString).size(withAttributes: [.font: font])
            let bubble = NSRect(x: mine ? window.maxX - size.width - 48 : window.minX + side + 18, y: y, width: size.width + 28, height: 36)
            (mine ? NSColor(calibratedRed: 0.2, green: 0.5, blue: 1, alpha: 1) : NSColor(calibratedWhite: 0.92, alpha: 1)).setFill()
            NSBezierPath(roundedRect: bubble, xRadius: 18, yRadius: 18).fill()
            text(m, NSPoint(x: bubble.minX + 14, y: bubble.minY + 8), size: 15.5, color: mine ? .white : .black)
            y += 48
        }
        NSColor(white: 0.85, alpha: 1).setStroke()
        let field = NSBezierPath(roundedRect: NSRect(x: window.minX + side + 18, y: window.maxY - 52, width: window.width - side - 36, height: 36), xRadius: 18, yRadius: 18)
        field.stroke()
        text("Message", NSPoint(x: window.minX + side + 36, y: window.maxY - 43), size: 15, color: .lightGray)
    }
}
