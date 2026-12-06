import AppKit
import AVFoundation
import CoreImage
import ImageIO
import ScreenCaptureKit
import SpeedateCore
import UniformTypeIdentifiers

/// Records the README demo: `Speedate.app --demo <output folder>` (scripts/record-demo.sh). Never active otherwise.
///
/// It's the real app with scripted input: the same popup, checklist, parser, text reader and Google Calendar saving,
/// with "now" fixed at Tue Oct 6 2026, 6 PM. It draws its own 800×500 stage (your wallpaper and screen are left
/// alone; everything shows 1.6× bigger than at 1280×800, so it reads at half size), records only Speedate's windows
/// at the screen's 2× sharpness and shrinks that to 1280×800 with a high-quality (Lanczos) filter. Events are really
/// saved to the demo's own throwaway Google account (scripts/demo-sign-in.sh; its own Keychain entry, so your normal
/// sign-in, settings, waiting events and calendars are never touched), shown in that account's Google Calendar in a
/// separate demo-only Chrome window (DemoChrome), and deleted afterwards. Every scene is checked against what it should
/// show, and report.txt says plainly if something came out differently.
@MainActor
final class Demo {
    static var isRequested: Bool { CommandLine.arguments.contains("--demo") }
    private var editingOnly: Bool { CommandLine.arguments.contains("--editing-demo") }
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
    private let demoAuth = GoogleAuth(keychainService: GoogleAuth.demoKeychainService)
    private lazy var demoGoogle = GoogleCalendarClient(auth: demoAuth)
    private var demoCalendar: CalendarInfo?
    /// Scene 3's “Classes” calendar in the demo account (made once, like “Speedate”).
    private var classesCalendar: CalendarInfo?
    /// The demo account's calendars that saves may go to.
    private var demoCalendarIDs: [String] { [demoCalendar?.id, classesCalendar?.id].compactMap { $0 } }
    private var chrome: DemoChrome!
    /// The demo's own outbox lives here and is deleted at the end.
    private let tempFolder = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-demo-\(UUID().uuidString)")

    static func run() {
        let folder = CommandLine.arguments.drop { $0 != "--demo" }.dropFirst().first.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("demo")
        let demo = Demo(out: folder)
        // Safety stop: a stuck run ends instead of hanging the script (its Google events are deleted at the next run).
        DispatchQueue.global().asyncAfter(deadline: .now() + 240) {
            if DemoChrome.runningPID > 0 { kill(DemoChrome.runningPID, SIGTERM) }
            let line = "STOP the demo didn't finish within 4 minutes; its events in the demo account are deleted at the next run. Run scripts/record-demo.sh again.\n"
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
        if editingOnly {
            defer { try? FileManager.default.removeItem(at: tempFolder) }
            return await recordEditingDemo()
        }
        chrome = DemoChrome(dataFolder: DemoSignIn.chromeFolder(out))
        var ok = false
        do {
            try await prepareAccount()
            ok = await recordAll()
        } catch {
            note("STOP \(error.localizedDescription)")
        }
        await chrome.quit()
        await deleteDemoEvents()
        try? FileManager.default.removeItem(at: tempFolder)
        return ok
    }

    private func recordAll() async -> Bool {
        guard setUp() else { return false }
        do { try await openCalendarWindow() } catch {
            note("STOP \(error.localizedDescription)")
            return false
        }
        NSApp.activate(ignoringOtherApps: true)
        stage.orderFrontRegardless()
        overlay?.order(.above, relativeTo: stage.windowNumber)
        CaptureController.warmUpNow()
        await wait(1.0)

        do {
            let scene1 = out.appendingPathComponent("speedate-scene1-syllabus.mp4")
            let scene2 = out.appendingPathComponent("speedate-scene2-quickadd.mp4")
            let scene3 = out.appendingPathComponent("speedate-scene3-calendar.mp4")
            // Each scene's title card is up before its first frame (nothing from another scene flashes first).
            stageView.scene = .syllabus
            stageView.showTitle(Self.title1)
            await wait(0.3)
            try await recordScene(to: scene1, name: "scene1") { await self.sceneSyllabus() }
            stageView.scene = .chat
            stageView.showTitle(Self.title2)
            backToStage()
            await wait(0.4)
            try await recordScene(to: scene2, name: "scene2") { await self.sceneQuickAdd() }
            stageView.scene = .week
            stageView.showTitle(Self.title3)
            backToStage()
            await wait(0.4)
            try await recordScene(to: scene3, name: "scene3") { await self.sceneCalendar() }
            stage.orderOut(nil)
            overlay?.orderOut(nil)
            calendarLabel?.orderOut(nil)

            let both = out.appendingPathComponent("speedate-demo.mp4")
            try await Self.join([scene1, scene2, scene3], into: both)
            let gif = out.appendingPathComponent("speedate-demo.gif")
            try await Self.makeGIF(from: both, to: gif)
            try await saveStills(scene1, name: "scene1")
            try await saveStills(scene2, name: "scene2")
            try await saveStills(scene3, name: "scene3")
            // The demo account's address must not be readable anywhere in the videos (the GIF is made from them).
            for (video, title) in [(scene1, Self.title1), (scene2, Self.title2), (scene3, Self.title3)] {
                let frames = await frameTexts(in: video)
                let hits = addressSightings(frames)
                expect(hits.isEmpty, "Recording, \(video.lastPathComponent): the demo account's address never readable (checked every 0.2 s\(hits.isEmpty ? "" : "; seen at " + hits.joined(separator: ", ")))")
                // The first frame is the title card, not a flash of something else.
                let first = frames.first?.text ?? ""
                expect(first.contains(title.lowercased()), "Recording, \(video.lastPathComponent): first frame is the title card “\(title)” (text reader saw: \(first.prefix(80)))")
                // “In Google Calendar” only ever shows over Google Calendar (its “Today” button in view too).
                let caption = Self.calendarCaption.lowercased()
                let early = frames.filter { $0.text.contains(caption) && !$0.text.contains("today") }.map { String(format: "%.1f s", $0.time) }
                let shownOnCalendar = frames.contains { $0.text.contains(caption) && $0.text.contains("today") }
                expect(early.isEmpty && shownOnCalendar, "Recording, \(video.lastPathComponent): “\(Self.calendarCaption)” shows only over Google Calendar\(early.isEmpty ? "" : " (also at " + early.joined(separator: ", ") + ")")")
            }
            // What a viewer can actually read in the recording (the page can hold names it doesn't show).
            for (still, wanted) in [("scene1 Schedule", ["Midterm 1", "Midterm 2", "Project", "Final exam"]), ("scene2 Oct 7", ["Dinner with sam"]),
                                    ("scene3 Week", Self.scene3Saved)] {
                let lines = stills[still].flatMap { try? TextReader.read($0) }?.map(\.text) ?? []
                let all = lines.joined(separator: " ").lowercased()
                expect(wanted.allSatisfy { all.contains($0.lowercased()) },
                       "Recording, \(still): “\(wanted.joined(separator: "”, “"))” readable on screen (text reader saw: \(lines.filter { $0.count > 2 }.prefix(40).joined(separator: " · ")))")
            }
            // Scene 3's ending shows the events in Classes' colour (the colour Google gave that calendar).
            if let still = stills["scene3 Week"], let classes = classesCalendar,
               let hex = ((try? await demoGoogle.ownedChoices()) ?? []).first(where: { $0.destination.calendarID == classes.id })?.colorHex {
                let share = colorShare(still, hex: hex)
                expect(share > 0.01, String(format: "Recording, scene3 Week: the events show in Classes' colour %@ (%.1f%% of the picture)", hex, share * 100))
            } else {
                expect(false, "Recording, scene3 Week: couldn't read Classes' colour or the still")
            }
            for file in [both, scene1, scene2, scene3, gif] {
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

    // MARK: The demo's throwaway Google account

    private struct Stop: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    /// The demo's events, by ID, written as soon as each is saved, so an interrupted run's events are deleted next time.
    private var eventsFile: URL { out.appendingPathComponent(".demo-google-events") }
    private var savedIDs: [String] = []
    private var savedCalendar: [String: String] = [:]
    private var demoEmail = ""
    private var stills: [String: CGImage] = [:]
    /// What the demo looks at in the account: Oct 1 2026 to Jan 1 2027.
    private static let window = DateInterval(start: Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 1))!,
                                             end: Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 1))!)

    /// Checks it's the demo account (never your normal one), deletes events an interrupted run left, and makes sure
    /// the months the demo shows are otherwise empty.
    private func prepareAccount() async throws {
        guard demoAuth.isSignedIn else {
            throw Stop("The demo isn't signed in to its Google account. Run scripts/demo-sign-in.sh first.")
        }
        let (calendars, email) = try await demoGoogle.listCalendars()
        guard let email, let primary = calendars.first(where: { $0.isPrimary }) else {
            throw Stop("Couldn't tell which Google account the demo is signed in to; nothing was saved.")
        }
        let pinned = (try? String(contentsOf: DemoSignIn.accountFile(out), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pinned.isEmpty, pinned.lowercased() == email.lowercased() else {
            throw Stop("The demo's sign-in isn't the demo account set up with scripts/demo-sign-in.sh, so it stopped before saving anything. Run scripts/demo-sign-in.sh again.")
        }
        if let normal = UserDefaults.standard.string(forKey: "googleEmail"), normal.lowercased() == email.lowercased() {
            throw Stop("The demo's sign-in is the account Speedate normally uses, so it stopped before saving anything. Run scripts/demo-sign-in.sh and pick the demo account.")
        }
        demoEmail = email

        // A calendar named “Speedate” in the demo account, so the popups show “Google · Speedate”, not the address.
        // Speedate's Google access can't create calendars, so the first run fills in Google Calendar's own
        // “Create new calendar” form in the demo Chrome window, as you would by hand.
        var speedate = calendars.first { !$0.isPrimary && $0.name == Self.calendarName }
        if speedate == nil {
            speedate = try await createCalendarInDemoChrome(named: Self.calendarName)
            note("Created the calendar “\(Self.calendarName)” in the demo account (Google Calendar's own form, in the demo Chrome window)")
        }
        guard let speedate else { throw Stop("No “\(Self.calendarName)” calendar in the demo account.") }
        demoCalendar = speedate
        // Scene 3 picks “Classes” with ⌘K; made once in the demo account the same way (owner's OK, 2026-12-04).
        var classes = calendars.first { !$0.isPrimary && $0.name == Self.classesName }
        if classes == nil {
            classes = try await createCalendarInDemoChrome(named: Self.classesName)
            note("Created the calendar “\(Self.classesName)” in the demo account (Google Calendar's own form, in the demo Chrome window)")
        }
        guard let classes else { throw Stop("No “\(Self.classesName)” calendar in the demo account.") }
        classesCalendar = classes
        note("Google demo account: \(email) · saving to “\(speedate.name)” (normal sign-in not used)")

        if let old = try? String(contentsOf: eventsFile, encoding: .utf8) {
            let ids = old.split(separator: "\n").map(String.init)
            for id in ids {  // runs before 2026-12-02 (evening) saved to the main calendar
                for calendarID in [speedate.id, classes.id, primary.id] { try await demoGoogle.delete(eventID: id, calendarID: calendarID) }
            }
            try? FileManager.default.removeItem(at: eventsFile)
            note("Deleted \(ids.count) event(s) left in the demo account by an interrupted run")
        }
        // Every calendar the account owns shows in the month view, so all must be empty in those months.
        let existing = try await demoGoogle.upcoming(Self.window)
        guard existing.isEmpty else {
            throw Stop("The demo account already has \(existing.count) event(s) between Oct and Dec 2026 that the demo didn't make; the demo won't delete them. Remove them in that account's Google Calendar, then record again.")
        }
    }

    static let calendarName = "Speedate"
    static let title1 = "Syllabus → calendar in 3 seconds"
    static let title2 = "Quick-add from anywhere"
    static let title3 = "One calendar for the whole batch"
    static let classesName = "Classes"
    /// What scene 3 saves (the office hours are unticked, the review session gets “fri 3pm”).
    static let scene3Saved = ["CS 101 Lab 1", "ART 12 Lecture", "ART 12 Critique", "CS 101 Review"]
    static let calendarCaption = "In Google Calendar"

    /// The window must show the demo account, never your normal one (its page names the signed-in account).
    private func requireDemoAccountOnly(_ window: DemoChrome) async throws {
        let html = ((try? await window.html()) ?? "").lowercased()
        let normal = UserDefaults.standard.string(forKey: "googleEmail")?.lowercased() ?? ""
        guard !demoEmail.isEmpty, html.contains(demoEmail.lowercased()), normal.isEmpty || !html.contains(normal) else {
            throw Stop("The demo Chrome window isn't signed in to the demo account only, so nothing was changed or recorded. Run scripts/demo-sign-in.sh --reset, then sign in with the demo account.")
        }
    }

    private func createCalendarInDemoChrome(named name: String) async throws -> CalendarInfo {
        let window = DemoChrome(dataFolder: DemoSignIn.chromeFolder(out))
        let result: String
        do {
            try await window.start(Self.calendarURL("settings/createcalendar"), frame: CGRect(x: 80, y: 80, width: 900, height: 700))
            guard await window.waitForText(["Create new calendar"], timeout: 20) else {
                throw Stop("Google Calendar's “Create new calendar” page didn't open in the demo Chrome window.")
            }
            _ = await window.dismissPrompts()
            try await requireDemoAccountOnly(window)  // before anything is created
            result = try await window.createCalendar(named: name)
        } catch {
            await window.quit()
            throw error
        }
        for _ in 0..<40 {
            if let c = try await demoGoogle.listCalendars().calendars.first(where: { !$0.isPrimary && $0.name == name }) {
                await window.quit()
                return c
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        await window.quit()
        throw Stop("Couldn't create the “\(name)” calendar in the demo account (\(result)). Create it by hand in the demo Chrome window (scripts/demo-sign-in.sh opens it), then record again.")
    }

    private func recordSaved(_ id: String, in calendarID: String) {
        savedIDs.append(id)
        savedCalendar[id] = calendarID
        try? savedIDs.joined(separator: "\n").write(to: eventsFile, atomically: true, encoding: .utf8)
    }

    /// Deletes exactly the events this run saved, then reads the account back to make sure they're gone.
    private func deleteDemoEvents() async {
        guard let calendar = demoCalendar, !savedIDs.isEmpty else { return }
        var problems: [String] = []
        for id in savedIDs {
            do { try await demoGoogle.delete(eventID: id, calendarID: savedCalendar[id] ?? calendar.id) } catch { problems.append(error.localizedDescription) }
        }
        let left = ((try? await demoGoogle.upcoming(Self.window)) ?? []).filter { savedIDs.contains($0.id) }
        if problems.isEmpty && left.isEmpty {
            note("Deleted the \(savedIDs.count) demo events from the demo account (read back: none left)")
            try? FileManager.default.removeItem(at: eventsFile)
        } else {
            note("WARN \(left.count) demo event(s) still in the demo account\(problems.isEmpty ? "" : " (" + problems.joined(separator: "; ") + ")"); the next run deletes them")
        }
    }

    /// Google Calendar for the demo account, in the demo Chrome window placed exactly over the stage.
    private func openCalendarWindow() async throws {
        let main = NSScreen.screens[0].frame
        let content = CGRect(x: stage.frame.minX, y: main.maxY - stage.frame.maxY, width: Self.size.width, height: Self.size.height)
        // Google Calendar at 75% in the demo profile, so the month view has room for event names.
        guard chrome.setZoom(75, for: "calendar.google.com") else {
            throw Stop("The demo Chrome window has never been signed in. Run scripts/demo-sign-in.sh first.")
        }
        try await chrome.start(Self.calendarURL("month/2026/10/1"), frame: content)
        let placed = try await chrome.place(content: content)
        expect(placed.insetBy(dx: 0, dy: 1).contains(content) && placed.width == content.width,
               "Calendar window: its page fills the recorded area, title bar outside it (page at \(Int(placed.minX)),\(Int(placed.minY)) \(Int(placed.width))×\(Int(placed.height)))")
        let loaded = await chrome.waitForText(["October 2026"], timeout: 20)
        let address = (try? await chrome.address()) ?? ""
        guard loaded, address.hasPrefix("https://calendar.google.com/") else {
            throw Stop("The demo Chrome window didn't show Google Calendar (it's at \(address.isEmpty ? "nothing" : String(address.prefix(60)))). Run scripts/demo-sign-in.sh to sign it in, then record again.")
        }
        try await requireDemoAccountOnly(chrome)
        note("Calendar window: signed in to the demo account only")
        note("Calendar window: " + ((try? await chrome.makeRoom()) ?? "couldn't make room") + " · page zoom \(Int(await chrome.pageZoom()))%")
        try? await Task.sleep(nanoseconds: 3_000_000_000)  // Google's own prompts appear a moment after loading
        let closed = await chrome.dismissPrompts()
        if closed > 0 { note("Calendar window: dismissed \(closed) Google prompt(s)") }
    }

    static func calendarURL(_ view: String) -> URL { URL(string: "https://calendar.google.com/calendar/u/0/r/\(view)")! }

    /// Every 0.2 s of a video: what the text reader reads there (lowercased).
    private func frameTexts(in video: URL) async -> [(time: Double, text: String)] {
        let asset = AVURLAsset(url: video)
        guard let duration = try? await asset.load(.duration).seconds else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var frames: [(time: Double, text: String)] = []
        var t = 0.0
        while t < duration {
            if let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image {
                frames.append((t, ((try? TextReader.read(image)) ?? []).map(\.text).joined(separator: " ").lowercased()))
            } else {
                frames.append((t, "(frame unreadable)"))
            }
            t += 0.2
        }
        return frames
    }

    /// Times where the text reader sees the demo address, its name part, or "gmail".
    private func addressSightings(_ frames: [(time: Double, text: String)]) -> [String] {
        let local = demoEmail.split(separator: "@").first.map { String($0).lowercased() } ?? demoEmail.lowercased()
        let needles = [demoEmail.lowercased(), local, "gmail", "@g"].filter { !$0.isEmpty }
        return frames.filter { f in f.text == "(frame unreadable)" || needles.contains { f.text.contains($0) } }
            .map { String(format: "%.1f s", $0.time) }
    }

    /// Loads a Google Calendar view in the demo window, still hidden behind the stage; true once `wanted` shows.
    private func loadCalendar(_ view: String, waitingFor wanted: [String], scrollTo: String? = nil) async -> Bool {
        do { try await chrome.navigate(Self.calendarURL(view)) } catch { return false }
        let shown = await chrome.waitForText(wanted, timeout: 15)
        _ = await chrome.dismissPrompts()
        if let scrollTo {
            let found = await chrome.scrollIntoView(scrollTo)
            note("Calendar window: scrolled to “\(scrollTo)”: \(found ? "yes" : "not found")")
        }
        return shown
    }

    /// Cross-fades (0.4 s) from the stage to the calendar window, then shows “In Google Calendar” on the calendar.
    private func crossFadeToCalendar(scene: String, what: String) async {
        await chrome.bringToFront()
        await wait(0.25)
        let fading = [stage, overlay].compactMap { $0 }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.4
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            for w in fading { w.animator().alphaValue = 0 }
        }, completionHandler: nil)
        await wait(0.45)
        for w in fading { w.orderOut(nil); w.alphaValue = 1 }
        mark(scene, what)
        calendarLabel?.alphaValue = 0
        calendarLabel?.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            self.calendarLabel?.animator().alphaValue = 1
        }, completionHandler: nil)
        await wait(0.25)
    }

    private func backToStage() {
        calendarLabel?.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        stage.alphaValue = 1
        stage.orderFrontRegardless()
        overlay?.alphaValue = 1
        overlay?.order(.above, relativeTo: stage.windowNumber)
    }

    /// “In Google Calendar”, bottom left, over the calendar window.
    private var calendarLabel: NSWindow?
    private func makeCalendarLabel(in frame: NSRect) {
        let label = NSTextField(labelWithString: Self.calendarCaption)
        label.font = .systemFont(ofSize: 24, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 36, height: 46)
        let window = NSWindow(contentRect: NSRect(x: frame.minX + 18, y: frame.minY + 16, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        window.isReleasedWhenClosed = false
        let pill = NSView(frame: NSRect(origin: .zero, size: size))
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor(calibratedWhite: 0.1, alpha: 0.88).cgColor
        pill.layer?.cornerRadius = 10
        label.frame = NSRect(x: 0, y: (size.height - label.frame.height) / 2, width: size.width, height: label.frame.height)
        pill.addSubview(label)
        window.contentView = pill
        calendarLabel = window
    }

    private func readBack(in calendarID: String? = nil) async -> [CalendarEvent] {
        guard let id = calendarID ?? demoCalendar?.id else { return [] }
        let events = (try? await demoGoogle.upcoming(Self.window)) ?? []  // a fresh look at what's really in the account
        return events.filter { $0.destination.calendarID == id }.sorted { $0.start < $1.start }
    }

    // MARK: Stage and the real app parts

    private func setUp() -> Bool {
        // The screen the pointer is on, or else any sharp (2×) one.
        let pointerScreen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let screen = pointerScreen.backingScaleFactor >= 2 ? pointerScreen : NSScreen.screens.first { $0.backingScaleFactor >= 2 } ?? pointerScreen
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
        if editingOnly {
            model.destinationOverride = Destination(provider: .apple, calendarID: "demo-only", calendarName: "Coursework")
            model.testSend = { _ in .failed("Editing demo never saves") }
        } else {
        guard let calendar = demoCalendar else { return false }
        model.destinationOverride = Destination(provider: .google, calendarID: calendar.id, calendarName: calendar.name)
        // Real saves, through the demo account's own sign-in (never the normal one), each remembered for clean-up.
        model.testSend = { [weak self] item in
            guard let self, self.demoCalendarIDs.contains(item.destination.calendarID) else { return .failed("Not the demo account's calendar") }
            let result = await self.demoGoogle.send(item)
            if case .sent(let id) = result { self.recordSaved(id, in: item.destination.calendarID) }
            return result
        }
        // Undo (never clicked in the recording) would also go through the demo account, never the normal sign-in.
        model.testDelete = { [weak self] item, eventID in
            guard let self, self.demoCalendarIDs.contains(item.destination.calendarID) else { return }
            try await self.demoGoogle.delete(eventID: eventID, calendarID: item.destination.calendarID)
        }
        // The calendar picker (⌘K) lists the demo account's own calendars (owned ones, as always).
        model.testChoices = { [weak self] in (try? await self?.demoGoogle.ownedChoices()) ?? [] }
        }
        let parser = QuickAddParser()
        quickAdd = QuickAddController(parser: parser, calendarName: model.destinationName) { [weak self] draft, text, calendar in
            self?.model.submit(draft, sourceText: text, to: calendar)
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
        makeCalendarLabel(in: frame)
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
        await stageView.fadeTitle(after: 1.5)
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
            ("Midterm 1", "Thu Oct 15, 9:00–9:50 AM", "Pine Hall 120", false),
            ("Midterm 2", "Thu Nov 12, 9:00–9:50 AM", "Pine Hall 120", false),
            ("Project", "Wed Dec 2, 11:59 PM", "", true),
            ("Final exam", "Wed Dec 9, 3:00–6:00 PM", "Pine Hall 120", false),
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

        // The calendar loads behind the stage while the bubble shows.
        let schedule = Task { await self.loadCalendar("agenda/2026/10/1", waitingFor: ["Midterm 1", "Midterm 2", "Project", "Final exam"]) }
        let saved = await readBack()
        note("Scene 1 read back from the demo account: " + saved.map { "\($0.title) · \(Self.when($0))" }.joined(separator: " | "))
        expect(saved.map(\.title) == ["Midterm 1", "Midterm 2", "Due: Project", "Final exam"], "Scene 1: the 4 events are really in the demo account's Google Calendar")

        // Ending: the demo account's Google Calendar, Schedule view: all four (Oct 15 → Dec 9) on one screen.
        let listed = await schedule.value
        model.bubble.hide()
        await wait(0.2)
        await crossFadeToCalendar(scene: "scene1", what: "Schedule")
        expect(listed, "Scene 1: Google Calendar's Schedule view lists all four events")
        await wait(2.5)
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
        await stageView.fadeTitle(after: 1.1)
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
        let oct7 = Task { await self.loadCalendar("day/2026/10/7", waitingFor: ["October 7", "Dinner with sam"], scrollTo: "Dinner with sam") }
        await wait(0.6)
        stageView.caption(nil)
        await wait(0.4)

        // Ending: Wed Oct 7 in the demo account's Google Calendar.
        let saved = await readBack().filter { $0.title == "Dinner with sam" }
        note("Scene 2 read back from the demo account: " + saved.map { "\($0.title) · \(Self.when($0))" }.joined(separator: " | "))
        expect(saved.count == 1 && Self.when(saved[0]) == "Wed Oct 7, 7:00–8:00 PM", "Scene 2: “Dinner with sam” is really in the demo account's Google Calendar, Wed Oct 7, 7–8 PM")
        let day = await oct7.value
        model.bubble.hide()
        await wait(0.2)
        await crossFadeToCalendar(scene: "scene2", what: "Oct 7")
        expect(day, "Scene 2: Google Calendar's Wed Oct 7 shows “Dinner with sam”")
        await wait(2.2)
    }

    // MARK: Scene 3: one calendar for the whole batch

    private func sceneCalendar() async {
        await stageView.fadeTitle(after: 1.3)
        await wait(0.3)
        stageView.caption("⇧⌘E")
        mark("scene3", "⇧⌘E")
        let box = StageView.weekDragArea
        await animateDrag(box)
        overlayView.box = .zero
        capture.captureRegion(captureRect(box), dragEnd: screenPoint(NSPoint(x: box.maxX, y: box.maxY)))
        let shown = await waitUntil(4) { self.checklist.isShown }
        stageView.caption(nil)
        await wait(0.3)
        mark("scene3", "checklist")
        expect(shown, "Scene 3: the checklist appears after the drag")
        let rows = checklist.rows
        note("Scene 3 rows: " + rows.map { "\($0.ticked ? "☑" : "☐") \($0.draft.title) · \($0.draft.isAllDay ? "all day" : Self.when($0.draft)) · \($0.draft.location)" }.joined(separator: " | "))
        let titles = ["CS 101 Lab 1", "ART 12 Lecture", "CS 101 Office hours", "ART 12 Critique", "CS 101 Review"]
        expect(rows.map(\.draft.title) == titles && rows.allSatisfy(\.ticked), "Scene 3: 5 ticked rows, one per session")
        expect(stage.frame.contains(checklist.panelFrame), "Scene 3: the checklist is fully inside the recording")
        expect(checklist.calendarText.hasPrefix("Calendar: ● \(Self.calendarName)"), "Scene 3: the footer starts on the last calendar used (“\(Self.calendarName)”)")
        guard rows.count == 5 else { return }
        await wait(1.2)

        // Untick the office hours.
        stageView.caption("Space")
        while checklist.cursor > 2 { checklist.press(.up); await wait(0.18) }
        while checklist.cursor < 2 { checklist.press(.down); await wait(0.18) }
        await wait(0.3)
        checklist.pressSpaceKey()
        mark("scene3", "untick")
        expect(!checklist.rows[2].ticked, "Scene 3: Space unticks “CS 101 Office hours”")
        await wait(1.0)

        // Fix the review session's time.
        stageView.caption("fri 3pm")
        checklist.press(.down); await wait(0.18)
        checklist.press(.down); await wait(0.3)
        for (i, ch) in "fri 3pm".enumerated() {
            if i == 0 { checklist.press(.character(String(ch))) } else { checklist.typeInBox(String(ch)) }
            await wait(ch == " " ? 0.12 : 0.085)
        }
        await wait(0.6)
        checklist.press(.enter)
        mark("scene3", "time")
        expect(Self.when(checklist.rows[4].draft) == "Fri Oct 16, 3:00–4:00 PM" && checklist.rows[4].draft.title == "CS 101 Review",
               "Scene 3: “fri 3pm” sets the review session to Fri Oct 16, 3:00–4:00 PM (got \(Self.when(checklist.rows[4].draft)))")
        await wait(1.0)

        // ⌘K: Classes.
        stageView.caption("⌘K")
        checklist.pressKey(40, "k", command: true)
        let listed = await waitUntil(5) { self.checklist.picker.shownLines.contains { $0.contains(Self.classesName) } }
        mark("scene3", "picker")
        let captionRight = stage.frame.minX + 18 + 120  // the widest short caption ("fri 3pm") ends about here
        expect(checklist.panelFrame.minX > captionRight, "Scene 3: the key captions sit clear of the checklist")
        note("Scene 3 picker: \(checklist.picker.shownLines)")
        expect(checklist.pickerIsOpen && listed, "Scene 3: ⌘K opens the picker listing the demo account's calendars")
        await wait(0.9)
        for (i, _) in "cla".enumerated() {
            checklist.picker.type(String("cla".prefix(i + 1)))
            await wait(0.14)
        }
        await wait(0.7)
        mark("scene3", "search")
        expect(checklist.picker.shownLines == ["▸ ● \(Self.classesName)"], "Scene 3: typing “cla” leaves only Classes (got \(checklist.picker.shownLines))")
        stageView.caption("Enter")
        checklist.picker.press(.enter)
        await wait(0.25)
        expect(checklist.batchCalendar == classesCalendar.map { Destination(provider: .google, calendarID: $0.id, calendarName: $0.name) }
               && checklist.calendarText.hasPrefix("Calendar: ● \(Self.classesName)"), "Scene 3: Enter picks Classes for the whole list")
        mark("scene3", "classes")
        await wait(1.1)

        stageView.caption("Enter")
        model.lastBatchSummaryReset()
        checklist.pressKey(36, "\r")
        let added = await waitUntil(6) { self.model.lastBatchSummary != nil }
        await wait(0.15)
        mark("scene3", "bubble")
        expect(added && model.lastBatchSummary == "Added 4 events", "Scene 3: bubble “Added 4 events” (got “\(model.lastBatchSummary ?? "none")”)")
        await wait(0.6)
        stageView.caption(nil)

        // Ending: that week in the demo account's Google Calendar, every event in Classes' colour.
        // Google's own prompts show a few seconds after a page loads: wait them out (and close them) before it's shown.
        let week = Task { () -> Bool in
            let shown = await self.loadCalendar("week/2026/10/12", waitingFor: ["Lab 1", "CS 101 Review"], scrollTo: "ART 12 Critique")
            await self.wait(3)
            let closed = await self.chrome.dismissPrompts()
            if closed > 0 { self.note("Calendar window: dismissed \(closed) Google prompt(s)") }
            return shown
        }
        let saved = await readBack(in: classesCalendar?.id)
        note("Scene 3 read back from “\(Self.classesName)”: " + saved.map { "\($0.title) · \(Self.when($0))" }.joined(separator: " | "))
        expect(saved.map(\.title) == Self.scene3Saved && saved.last.map(Self.when) == "Fri Oct 16, 3:00–4:00 PM",
               "Scene 3: the 4 ticked events are really in the demo account's “Classes” calendar (office hours not added; review session Fri 3 PM)")
        let inSpeedate = await readBack().filter { e in ["CS 101", "ART 12"].contains { e.title.hasPrefix($0) } }
        expect(inSpeedate.isEmpty, "Scene 3: nothing from this list went to “\(Self.calendarName)”")
        let shownWeek = await week.value
        model.bubble.hide()
        await wait(0.2)
        await crossFadeToCalendar(scene: "scene3", what: "Week")
        expect(shownWeek, "Scene 3: Google Calendar's week of Oct 12 shows the events")
        for _ in 0..<5 {  // what covers the page, if anything, while it's recorded (into the report)
            await wait(0.55)
            note("Calendar window, scene 3 ending: " + (await chrome.coverReport()))
        }
    }

    /// How much of a still is in a calendar's colour: the same hue and clearly coloured (Google fills each timed event
    /// with a lighter shade of the calendar's colour in the week view, so the exact value isn't on screen).
    private func colorShare(_ image: CGImage, hex: String) -> Double {
        guard hex.count == 7, let v = Int(hex.dropFirst(), radix: 16), let data = image.dataProvider?.data,
              let p = CFDataGetBytePtr(data) else { return 0 }
        func hs(_ r: Int, _ g: Int, _ b: Int) -> (hue: CGFloat, saturation: CGFloat) {
            let c = NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
            return (c.hueComponent * 360, c.saturationComponent)
        }
        let want = hs((v >> 16) & 255, (v >> 8) & 255, v & 255)
        let bpp = image.bitsPerPixel / 8, row = image.bytesPerRow
        let bgr = image.bitmapInfo.contains(.byteOrder32Little)
        var hits = 0, total = 0
        for y in stride(from: 0, to: image.height, by: 3) {
            for x in stride(from: 0, to: image.width, by: 3) {
                let o = y * row + x * bpp
                let (r, g, b) = bgr ? (Int(p[o + 2]), Int(p[o + 1]), Int(p[o])) : (Int(p[o]), Int(p[o + 1]), Int(p[o + 2]))
                let got = hs(r, g, b)
                let d = abs(got.hue - want.hue)
                if got.saturation > 0.2 && min(d, 360 - d) < 12 { hits += 1 }
                total += 1
            }
        }
        return total == 0 ? 0 : Double(hits) / Double(total)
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
    static func when(_ e: CalendarEvent) -> String { when(start: e.start, end: e.end, deadline: false) }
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

    // MARK: Editing-only demo (no sign-in, calendar access or submissions)

    private func recordEditingDemo() async -> Bool {
        guard setUp() else { return false }
        stageView.scene = .editing
        // Start directly on the preview, as agreed; the recorder sees only this app.
        let lines = ["Quiz 1 due Jan 8 2027 11:59 AM", "Study group Jan 12 2027 2–3 PM",
                     "Lab: Mon/Wed/Fri 10–11 AM", "Project review Jan 15 2027 1–2 PM"]
            .enumerated().map { OCRLine(text: $1, x: 20, y: Double($0 * 40), width: 600, height: 16) }
        var result = CaptureExtractor().extract(lines, now: Self.now)
        for i in result.events.indices { result.events[i].draft.notes = lines[i].text }
        checklist.show(result, summary: "Fictional course schedule", info: "Check the dates. Edit anything.",
                       near: screenPoint(NSPoint(x: 80, y: 120)), now: Self.now)
        expect(checklist.rows.count == 4, "Preview contains four fictional events")
        guard checklist.rows.count == 4 else { return false }
        await wait(0.5)
        let preflight = CommandLine.arguments.contains("--recording-preflight")
        let video = out.appendingPathComponent(preflight ? "recording-preflight.mp4" : "speedate-editing-demo.mp4")
        do {
            try await recordScene(to: video, name: "editing") {
                if preflight {
                    self.mark("editing", "preview")
                    await self.wait(2)
                } else {
                    await self.sceneEditing()
                }
            }
            try await saveStills(video, name: "editing")
            let asset = AVURLAsset(url: video)
            let duration = try await asset.load(.duration).seconds
            let track = try await asset.loadTracks(withMediaType: .video).first
            let size = try await track?.load(.naturalSize)
            expect(size == Self.videoSize && duration >= 1.5, "MP4 is 1280×800 with playable duration")
            note(String(format: "FILE %@ · %.1f seconds", video.lastPathComponent, duration))
            for (name, image) in stills where name.hasPrefix("editing") {
                let words = (try? TextReader.read(image))?.map(\.text).joined(separator: " ") ?? ""
                note("FRAME \(name): \(words)")
                expect(words.contains("events found") || words.contains("Editing one event"), "\(name): real editor text readable in recorded frame")
            }
            expect(!FileManager.default.fileExists(atPath: tempFolder.appendingPathComponent("outbox.json").path),
                   "No event submitted or saved")
        } catch { note("STOP \(error.localizedDescription)"); return false }
        stage.orderOut(nil)
        overlay?.orderOut(nil)
        note(failures.isEmpty ? "RESULT every scene came out as written" : "RESULT \(failures.count) difference(s)")
        return failures.isEmpty
    }

    private func inlineEdit(row: Int, phrase: String, caption: String, markName: String) async {
        stageView.caption(caption)
        checklist.click(row: row)
        await wait(0.4)
        for (i, ch) in phrase.enumerated() {
            if i == 0 { checklist.press(.character(String(ch))) }
            else { checklist.typeInBox(String(ch)) }
            await wait(0.085)
        }
        mark("editing", markName + " typed")
        await wait(1.1)
        expect(checklist.editingRowLooksEdited && checklist.isShown, "\(markName): inline editor visible before completion")
        checklist.press(.enter)
        mark("editing", markName)
        await wait(2)
    }

    private func sceneEditing() async {
        stageView.caption("Fix a time in plain words")
        mark("editing", "preview")
        await wait(2)
        await inlineEdit(row: 0, phrase: "11:59pm", caption: "Fix AM → PM", markName: "ampm")
        expect(Self.when(checklist.rows[0].draft).contains("11:59 PM"), "AM/PM correction keeps the deadline")
        await inlineEdit(row: 1, phrase: "fri 3pm", caption: "Change the day and time", markName: "daytime")
        expect(Self.when(checklist.rows[1].draft).contains("Fri") && Self.when(checklist.rows[1].draft).contains("3:00"), "Day and time changed")
        await inlineEdit(row: 2, phrase: "from jan 1 until march 31", caption: "Set the first and last repeat dates", markName: "repeat")
        let lab = checklist.rows[2].draft
        let cal = Calendar.current
        expect(lab.start.map { cal.component(.month, from: $0) == 1 && cal.component(.day, from: $0) == 1 } == true &&
               lab.repeats?.until.map { cal.component(.month, from: $0) == 3 && cal.component(.day, from: $0) == 31 } == true,
               "Repeat runs from Jan 1 through Mar 31 on Mon/Wed/Fri")
        stageView.caption("⌘E · Open the full editor")
        checklist.click(row: 3)
        await wait(0.5)
        checklist.pressKey(14, "e", command: true)
        await wait(1)
        expect(quickAdd.isEditingRow && stage.frame.contains(quickAdd.panelFrame), "Full editor fits in the recording")
        stageView.caption("Edit the title, time and room")
        await typeEditingField("Project presentation")
        quickAdd.pressKey(48, "\t")
        await typeEditingField("jan 22 2027 2-3pm")
        quickAdd.pressKey(48, "\t")
        await typeEditingField("Pine Hall 220")
        mark("editing", "full editor")
        await wait(1.6)
        stageView.caption("Enter · Back to the preview")
        quickAdd.returnRowToList()
        mark("editing", "final preview")
        let edited = checklist.rows[3].draft
        expect(checklist.isShown && edited.title == "Project presentation" && edited.location == "Pine Hall 220" &&
               Self.when(edited).contains("Jan 22"), "Full editor changes return to the preview")
        await wait(1.3)
        stageView.caption("Ready when you are. Nothing added yet.")
        await wait(2.5)
    }

    private func typeEditingField(_ text: String) async {
        quickAdd.selectEditingFieldText()
        for ch in text {
            quickAdd.typeInEditingField(String(ch))
            await wait(0.065)
        }
        await wait(0.35)
    }

    // MARK: Recording (ScreenCaptureKit at 2× → Lanczos to 1280×800 → H.264), joining, GIF, stills

    private func recordScene(to url: URL, name: String, _ body: () async -> Void) async throws {
        try? FileManager.default.removeItem(at: url)
        let recorder = try await Recorder(window: stage, alsoShowing: chrome?.processID, output: Self.videoSize, url: url)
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
            stills["\(name) \(what)"] = image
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

/// Records the stage's area at the screen's full (2×) resolution, showing only Speedate's own windows and the demo Chrome (no other apps,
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
    init(window: NSWindow, alsoShowing otherApp: pid_t?, output: NSSize, url: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screen = window.screen ?? NSScreen.main!
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == displayID }),
              let me = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) else {
            throw NSError(domain: "Demo", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't find the display or Speedate's windows to record"])
        }
        // Plus the demo's own Chrome window (a separate Chrome instance; your everyday Chrome is never included).
        let chrome = content.applications.filter { otherApp != nil && $0.processID == otherApp }
        let filter = SCContentFilter(display: display, including: [me] + chrome, exceptingWindows: [])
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
    enum Scene { case syllabus, chat, editing, week }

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
    /// Scene 3's drag: the page's title and the week's table.
    static let weekDragArea = NSRect(x: 96, y: 30, width: 620, height: 190)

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

    /// The title card, fully up at once (before recording starts).
    func showTitle(_ text: String) {
        titleLabel.stringValue = text
        titleCardView.alphaValue = 1
        display()
    }

    /// Holds the title card, then fades it (0.4 s) into the scene.
    func fadeTitle(after hold: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(hold * 1e9))
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.4; self.titleCardView.animator().alphaValue = 0 }, completionHandler: nil)
        try? await Task.sleep(nanoseconds: 400_000_000)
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
        case .week: drawWeek()
        case .editing:
            NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
            bounds.fill()
            text("Your syllabus. Your edits.", NSPoint(x: 80, y: 47), size: 25, weight: .semibold)
            text("Review every event before adding it.", NSPoint(x: 80, y: 82), size: 15, color: NSColor(calibratedWhite: 0.4, alpha: 1))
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
            ["Midterm 1", "Thu Oct 15", "9:00–9:50 AM", "Pine Hall 120"],
            ["Midterm 2", "Thu Nov 12", "9:00–9:50 AM", "Pine Hall 120"],
            ["Project", "Due Wed Dec 2, 11:59 PM", "", ""],
            ["Final exam", "Wed Dec 9", "3:00–6:00 PM", "Pine Hall 120"],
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

    // A made-up course page: one week of two courses.
    private func drawWeek() {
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
        let x: CGFloat = 108
        text("Fall 2026 · CS 101 and ART 12", NSPoint(x: x, y: 38), size: 21, weight: .bold, serif: true)
        text("This week's sessions", NSPoint(x: x, y: 72), size: 16.5, weight: .bold, serif: true)
        let rows: [[String]] = [
            ["CS 101 Lab 1", "Mon Oct 12", "2:00–3:50 PM", "Pine Hall 120"],
            ["ART 12 Lecture", "Tue Oct 13", "10:00–11:15 AM", "Oak Hall 5"],
            ["CS 101 Office hours", "Wed Oct 14", "4:00–5:00 PM", "Pine Hall 310"],
            ["ART 12 Critique", "Thu Oct 15", "1:00–2:30 PM", "Oak Hall 5"],
            ["CS 101 Review", "Fri Oct 16", "Time TBA", "Pine Hall 120"],
        ]
        let cols: [CGFloat] = [0, 190, 296, 432]
        NSColor(white: 0.8, alpha: 1).setFill()
        for (i, row) in rows.enumerated() {
            let y = 101 + CGFloat(i) * 23
            NSRect(x: x, y: y - 3, width: 560, height: 0.7).fill()
            for (c, cell) in row.enumerated() { text(cell, NSPoint(x: x + cols[c], y: y), size: 15, serif: true) }
        }
        NSRect(x: x, y: 101 + 5 * 23 - 3, width: 560, height: 0.7).fill()
        text("Office hours are optional. The review's time is posted on Thursday.",
             NSPoint(x: x, y: 230), size: 14.5, serif: true, width: 584)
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
