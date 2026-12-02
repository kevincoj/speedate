import AppKit
import AVFoundation
import EventKit
import ImageIO
import ScreenCaptureKit
import SpeedateCore
import UniformTypeIdentifiers

/// Records the README demo: `Speedate.app --demo <output folder>` (scripts/record-demo.sh). Never active otherwise.
///
/// It's the real app with scripted input: the same popup, checklist, parser, text reader and Apple Calendar saving,
/// with "now" fixed at Tue Oct 6 2026, 6 PM. It draws its own 1280×800 stage (your wallpaper and screen are left
/// alone) and records only Speedate's windows. Events go to a throwaway "Speedate Demo" calendar On My Mac, which is
/// deleted afterwards; your settings, waiting events and Google calendars are never touched. Every scene is checked
/// against what it should show, and report.txt says plainly if something came out differently.
@MainActor
final class Demo {
    static var isRequested: Bool { CommandLine.arguments.contains("--demo") }
    static let calendarName = "Speedate Demo"
    static let size = NSSize(width: 1280, height: 800)
    static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 6, hour: 18))!

    private let out: URL
    private var report: [String] = []
    private var failures: [String] = []
    private var marks: [String: [(String, Double)]] = [:]

    private var stage: NSWindow!
    private let stageView = StageView(frame: NSRect(origin: .zero, size: Demo.size))
    private var dragBox: NSWindow?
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
        defer { removeCalendar() }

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
        let same = store.calendars(for: .event).filter { $0.title == Self.calendarName }
        if same.contains(where: { $0.source.sourceType != .local }) {
            throw Stop("A calendar named “\(Self.calendarName)” already exists (maybe from an interrupted demo run); the demo won't use or change it. Delete or rename it in Calendar, then record again.")
        }
        for leftover in same { try? store.removeCalendar(leftover, commit: true) }  // a local one from an earlier, interrupted run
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
        note("Calendar “\(Self.calendarName)” created \(place) (deleted at the end)")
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
        } catch {
            note("WARN couldn't remove “\(Self.calendarName)”: \(error.localizedDescription) (delete it in Calendar)")
        }
        demoCalendar = nil
    }

    // MARK: Stage and the real app parts

    private func setUp() -> Bool {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let visible = screen.visibleFrame
        guard visible.width >= Self.size.width, visible.height >= Self.size.height else {
            note("STOP the screen's free area is \(Int(visible.width))×\(Int(visible.height)) pt; the demo needs 1280×800")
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

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-demo-\(UUID().uuidString)")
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
        // The bubble shows near the stage's top right corner (as under the menu bar icon) so it's in the video.
        model.bubble.panel.hasShadow = false  // its shadow edge records as stray lines at 1280×800
        model.bubble.anchor = { [stage] in
            guard let f = stage?.frame else { return nil }
            return NSRect(x: f.maxX - 190, y: f.maxY - 14, width: 0, height: 0)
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
        await wait(0.6)

        stageView.caption("⇧⌘E")
        mark("scene1", "⇧⌘E")
        let box = StageView.dragArea
        await animateDrag(box)
        dragBox?.orderOut(nil)
        capture.captureRegion(captureRect(box), dragEnd: screenPoint(NSPoint(x: box.maxX, y: box.maxY)))
        let shown = await waitUntil(4) { self.checklist.isShown }
        stageView.caption(nil)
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
        await wait(1.7)

        stageView.caption("Enter")
        mark("scene1", "Enter")
        checklist.pressKey(36, "\r")
        let added = await waitUntil(5) { self.model.lastBatchSummary != nil }
        mark("scene1", "bubble")
        expect(added && model.lastBatchSummary == "Added 4 events", "Scene 1: bubble “Added 4 events” (got “\(model.lastBatchSummary ?? "none")”)")
        await wait(0.6)
        stageView.caption(nil)
        await wait(0.9)

        // The events read back from the "Speedate Demo" calendar, shown as a month view.
        model.bubble.hide()
        let saved = readBack()
        note("Scene 1 read back from “\(Self.calendarName)”: " + saved.map { "\($0.title ?? "") · \(Self.when($0))" }.joined(separator: " | "))
        expect(saved.count == 4, "Scene 1: 4 events saved in “\(Self.calendarName)” (found \(saved.count))")
        stageView.monthEvents = saved.map { StageView.MonthEvent(title: $0.title ?? "", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay) }
        stageView.scene = .months
        mark("scene1", "calendar")
        await wait(2.4)
    }

    private func readBack() -> [EKEvent] {
        guard let calendar = demoCalendar else { return [] }
        let reader = EKEventStore()  // a fresh look at what's really in the calendar
        guard let cal = reader.calendar(withIdentifier: calendar.calendarIdentifier) else { return [] }
        let range = reader.predicateForEvents(withStart: Self.now, end: Self.now.addingTimeInterval(86_400 * 100), calendars: [cal])
        return reader.events(matching: range).sorted { $0.startDate < $1.startDate }
    }

    private func animateDrag(_ box: NSRect) async {
        let window = NSWindow(contentRect: stage.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .floating
        window.ignoresMouseEvents = true
        let view = DragBoxView(frame: NSRect(origin: .zero, size: Demo.size))
        window.contentView = view
        window.orderFrontRegardless()
        dragBox = window
        let start = NSPoint(x: box.minX, y: box.minY)
        let steps = 24
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2  // ease in-out
            view.box = NSRect(x: start.x, y: start.y, width: box.width * e, height: box.height * e)
            await wait(0.75 / Double(steps))
        }
        await wait(0.2)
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
        await wait(0.6)
        stageView.caption("Enter")
        mark("scene2", "Enter")
        quickAdd.pressEnter()
        let added = await waitUntil(4) { self.model.bubble.panel.isVisible && self.model.bubble.shownTitle.hasPrefix("Added") }
        mark("scene2", "bubble")
        expect(added && model.bubble.shownTitle == "Added “Dinner with sam”", "Scene 2: bubble “Added “Dinner with sam”” (got “\(model.bubble.shownTitle)”)")
        await wait(0.6)
        stageView.caption(nil)
        await wait(0.8)
        model.bubble.hide()
    }

    // MARK: Helpers

    private var sceneStart = Date()
    private func mark(_ scene: String, _ what: String) { marks[scene, default: []].append((what, Date().timeIntervalSince(sceneStart))) }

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

    // MARK: Recording (ScreenCaptureKit → H.264), joining, GIF, stills

    private func recordScene(to url: URL, name: String, _ body: () async -> Void) async throws {
        try? FileManager.default.removeItem(at: url)
        let recorder = try await Recorder(window: stage, size: Self.size, url: url)
        try await recorder.start()
        sceneStart = Date()
        await wait(0.15)
        await body()
        try await recorder.stop()
        note("Recorded \(url.lastPathComponent)")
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

    /// An animated GIF that loops, ~10 frames a second at 640×400; unchanged frames are merged.
    static func makeGIF(from video: URL, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        for (fps, width) in [(10.0, 640.0), (8.0, 560.0), (6.0, 480.0)] {
            let asset = AVURLAsset(url: video)
            let duration = try await asset.load(.duration).seconds
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            generator.maximumSize = CGSize(width: width, height: width * 10 / 16)
            var frames: [(CGImage, Double)] = []
            var lastData: Data?
            var t = 0.0
            while t < duration - 0.01 {
                let image = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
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

    private func saveStills(_ video: URL, name: String) async throws {
        let folder = out.appendingPathComponent("frames")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let times = [("title", 0.8)] + (marks[name] ?? []).map { ($0.0, $0.1 + 0.5) }
        for (i, (what, t)) in times.enumerated() {
            guard let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image,
                  let dest = CGImageDestinationCreateWithURL(folder.appendingPathComponent("\(name)-\(i + 1)-\(what.filter(\.isLetter).lowercased()).png") as CFURL,
                                                             UTType.png.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
        }
    }
}

/// Records the stage's area of the screen, showing only Speedate's own windows (no other apps, no pointer).
private final class Recorder: NSObject, SCStreamOutput, @unchecked Sendable {
    private let stream: SCStream
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let queue = DispatchQueue(label: "speedate.demo.recorder")
    private var started = false

    @MainActor
    init(window: NSWindow, size: NSSize, url: URL) async throws {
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
        config.sourceRect = CGRect(x: f.minX - s.minX, y: s.maxY - f.maxY, width: f.width, height: f.height)
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.showsCursor = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 6
        config.backgroundColor = .black
        stream = SCStream(filter: filter, configuration: config, delegate: nil)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_100_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 60,
            ],
        ])
        input.expectsMediaDataInRealTime = true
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
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        if !started {
            writer.startSession(atSourceTime: buffer.presentationTimeStamp)
            started = true
        }
        if input.isReadyForMoreMediaData { input.append(buffer) }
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

/// The animated selection rectangle, like the system's drag-to-capture.
private final class DragBoxView: NSView {
    override var isFlipped: Bool { true }
    var box: NSRect = .zero { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        guard box.width > 1 else { return }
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
}

/// Everything drawn behind Speedate's own windows: a made-up syllabus PDF, a made-up chat, the month view,
/// title cards and key captions.
@MainActor
final class StageView: NSView {
    enum Scene { case syllabus, chat, months }
    struct MonthEvent { let title: String; let start: Date; let end: Date; let allDay: Bool }

    override var isFlipped: Bool { true }
    var scene: Scene = .syllabus { didSet { needsDisplay = true } }
    var monthEvents: [MonthEvent] = [] { didSet { needsDisplay = true } }
    private let titleLabel = NSTextField(labelWithString: "")
    private let titleCardView = NSView()
    private let captionLabel = NSTextField(labelWithString: "")
    private let captionView = NSView()

    /// The drag covers the "Exams and deadlines" heading and table (stage coordinates, top left).
    static let page = NSRect(x: 70, y: 28, width: 620, height: 860)
    static let dragArea = NSRect(x: 104, y: 252, width: 506, height: 186)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        titleCardView.wantsLayer = true
        titleCardView.layer?.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 0.97).cgColor
        titleCardView.frame = bounds
        titleCardView.alphaValue = 0
        titleLabel.font = .systemFont(ofSize: 46, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.alignment = .center
        titleLabel.frame = NSRect(x: 0, y: bounds.midY - 36, width: bounds.width, height: 64)
        titleCardView.addSubview(titleLabel)
        addSubview(titleCardView)

        captionView.wantsLayer = true
        captionView.layer?.backgroundColor = NSColor(calibratedWhite: 0.1, alpha: 0.85).cgColor
        captionView.layer?.cornerRadius = 12
        captionView.alphaValue = 0
        captionLabel.font = .systemFont(ofSize: 30, weight: .medium)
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

    func caption(_ text: String?) {
        guard let text else {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; self.captionView.animator().alphaValue = 0 }, completionHandler: nil)
            return
        }
        captionLabel.stringValue = text
        captionLabel.sizeToFit()
        let w = max(110, captionLabel.frame.width + 44), h: CGFloat = 60
        captionView.frame = NSRect(x: bounds.midX - w / 2, y: bounds.height - h - 28, width: w, height: h)
        captionLabel.frame = NSRect(x: 0, y: (h - captionLabel.frame.height) / 2, width: w, height: captionLabel.frame.height)
        captionView.alphaValue = 1
    }

    override func draw(_ dirtyRect: NSRect) {
        switch scene {
        case .syllabus: drawSyllabus()
        case .chat: drawChat()
        case .months: drawMonths()
        }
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

    // A PDF open in a viewer: grey surround, a white page with a shadow.
    private func drawSyllabus() {
        NSColor(calibratedRed: 0.32, green: 0.34, blue: 0.35, alpha: 1).setFill()
        bounds.fill()
        // toolbar strip of a PDF viewer
        NSColor(calibratedWhite: 0.2, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 0).fill()
        let page = Self.page
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowColor = NSColor(white: 0, alpha: 0.45)
        shadow.set()
        NSColor.white.setFill()
        page.fill()
        NSGraphicsContext.restoreGraphicsState()

        let x = page.minX + 50, w = page.width - 100
        text("CS 101 · Intro to Programming · Fall 2026", NSPoint(x: x, y: 74), size: 21, weight: .bold, serif: true)
        text("Instructor: Prof. A. Lee · Pine Hall 214 · Office hours posted on the course site", NSPoint(x: x, y: 106), size: 12.5, serif: true, color: .darkGray)
        text("This course introduces programming in Python: variables, control flow, functions, data structures and testing. Lectures meet three times a week, and discussion sections meet weekly. There are two midterms, a final project and a final exam.",
             NSPoint(x: x, y: 140), size: 13.5, serif: true, width: w)

        text("Exams and deadlines", NSPoint(x: x, y: 266), size: 16, weight: .bold, serif: true)
        let rows: [[String]] = [
            ["Midterm 1", "Fri Oct 23", "11:00–11:50 AM", "Pine Hall 120"],
            ["Midterm 2", "Fri Nov 20", "11:00–11:50 AM", "Pine Hall 120"],
            ["Project", "Due Fri Dec 4, 11:59 PM", "", ""],
            ["Final exam", "Mon Dec 7", "11:30 AM–2:30 PM", "Pine Hall 120"],
        ]
        let cols: [CGFloat] = [0, 100, 205, 345]
        NSColor(white: 0.8, alpha: 1).setFill()
        for (i, row) in rows.enumerated() {
            let y = 300 + CGFloat(i) * 32
            NSRect(x: x, y: y - 7, width: 450, height: 0.7).fill()
            for (c, cell) in row.enumerated() where !cell.isEmpty {
                text(cell, NSPoint(x: x + cols[c], y: y), size: 13.5, serif: true)
            }
        }
        NSRect(x: x, y: 300 + 4 * 32 - 7, width: 450, height: 0.7).fill()

        text("Exams are closed-book; bring your student ID. Late projects lose 10% per day. Grading: homework 30%, project 20%, midterms 30%, final exam 20%.",
             NSPoint(x: x, y: 462), size: 13.5, serif: true, width: w)
        text("Academic integrity", NSPoint(x: x, y: 520), size: 16, weight: .bold, serif: true)
        text("You may discuss ideas with classmates, but all code you submit must be your own. Cite any outside sources in your comments. Questions about this policy are always welcome in office hours.",
             NSPoint(x: x, y: 548), size: 13.5, serif: true, width: w)
        text("Page 1 of 4", NSPoint(x: page.midX - 30, y: 760), size: 11, serif: true, color: .gray)

        // the viewer's side panel with page thumbnails, for the look of a PDF app
        NSColor(calibratedWhite: 0.25, alpha: 1).setFill()
        NSRect(x: bounds.width - 300, y: 0, width: 300, height: bounds.height).fill()
        for i in 0..<4 {
            let r = NSRect(x: bounds.width - 210, y: 40 + CGFloat(i) * 175, width: 120, height: 155)
            (i == 0 ? NSColor.white : NSColor(white: 0.92, alpha: 1)).setFill()
            r.fill()
            if i == 0 { NSColor.systemBlue.setStroke(); let b = NSBezierPath(rect: r.insetBy(dx: -3, dy: -3)); b.lineWidth = 2; b.stroke() }
            NSColor(white: 0.75, alpha: 1).setFill()
            for l in 0..<9 { NSRect(x: r.minX + 12, y: r.minY + 16 + CGFloat(l) * 14, width: l % 3 == 2 ? 60 : 96, height: 3).fill() }
        }
    }

    // A made-up chat app.
    private func drawChat() {
        NSColor(calibratedRed: 0.86, green: 0.88, blue: 0.9, alpha: 1).setFill()
        bounds.fill()
        let window = NSRect(x: 150, y: 70, width: 980, height: 660)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 18
        shadow.shadowColor = NSColor(white: 0, alpha: 0.25)
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: window, xRadius: 12, yRadius: 12).fill()
        NSGraphicsContext.restoreGraphicsState()
        // sidebar
        NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: window.minX, y: window.minY, width: 280, height: window.height), xRadius: 12, yRadius: 12).fill()
        NSRect(x: window.minX + 268, y: window.minY, width: 12, height: window.height).fill()
        for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            c.setFill(); NSBezierPath(ovalIn: NSRect(x: window.minX + 18 + CGFloat(i) * 20, y: window.minY + 16, width: 12, height: 12)).fill()
        }
        let chats = [("Sam", "yes! what time?"), ("CS 101 study group", "Jordan: notes are up"), ("Alex", "see you at the gym"), ("Riley", "thanks!")]
        for (i, chat) in chats.enumerated() {
            let y = window.minY + 56 + CGFloat(i) * 64
            if i == 0 { NSColor(calibratedRed: 0.2, green: 0.5, blue: 1, alpha: 1).setFill(); NSBezierPath(roundedRect: NSRect(x: window.minX + 10, y: y - 6, width: 258, height: 56), xRadius: 8, yRadius: 8).fill() }
            let fg: NSColor = i == 0 ? .white : .black
            NSColor(calibratedWhite: i == 0 ? 1 : 0.8, alpha: i == 0 ? 0.3 : 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: window.minX + 20, y: y, width: 38, height: 38)).fill()
            text(chat.0, NSPoint(x: window.minX + 70, y: y + 1), size: 14, weight: .semibold, color: fg)
            text(chat.1, NSPoint(x: window.minX + 70, y: y + 20), size: 12.5, color: i == 0 ? .white : .gray)
        }
        // conversation
        text("Sam", NSPoint(x: window.minX + 300, y: window.minY + 18), size: 15, weight: .semibold)
        NSColor(white: 0.9, alpha: 1).setFill()
        NSRect(x: window.minX + 280, y: window.minY + 50, width: window.width - 280, height: 1).fill()
        let messages: [(String, Bool)] = [("hey! are we still doing dinner this week?", false),
                                          ("yes!! tomorrow works for me", true),
                                          ("perfect. what time?", false),
                                          ("7? I'll add it to my calendar", true)]
        var y = window.minY + 80
        for (m, mine) in messages {
            let font = NSFont.systemFont(ofSize: 14)
            let size = (m as NSString).size(withAttributes: [.font: font])
            let bubble = NSRect(x: mine ? window.maxX - size.width - 52 : window.minX + 300, y: y, width: size.width + 28, height: 34)
            (mine ? NSColor(calibratedRed: 0.2, green: 0.5, blue: 1, alpha: 1) : NSColor(calibratedWhite: 0.92, alpha: 1)).setFill()
            NSBezierPath(roundedRect: bubble, xRadius: 17, yRadius: 17).fill()
            text(m, NSPoint(x: bubble.minX + 14, y: bubble.minY + 8), size: 14, color: mine ? .white : .black)
            y += 48
        }
        NSColor(white: 0.85, alpha: 1).setStroke()
        let field = NSBezierPath(roundedRect: NSRect(x: window.minX + 300, y: window.maxY - 56, width: window.width - 330, height: 36), xRadius: 18, yRadius: 18)
        field.stroke()
        text("Message", NSPoint(x: window.minX + 318, y: window.maxY - 47), size: 14, color: .lightGray)
    }

    // The events read back from the "Speedate Demo" calendar, on October to December 2026.
    private func drawMonths() {
        NSColor(calibratedWhite: 0.97, alpha: 1).setFill()
        bounds.fill()
        text("Speedate Demo", NSPoint(x: 48, y: 30), size: 26, weight: .bold)
        text("Calendar · events added from the syllabus", NSPoint(x: 48, y: 66), size: 14, color: .gray)
        let cal = Calendar.current
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX")
        for (m, month) in [10, 11, 12].enumerated() {
            let first = cal.date(from: DateComponents(year: 2026, month: month, day: 1))!
            let origin = NSPoint(x: 40 + CGFloat(m) * 405, y: 110)
            let cellW: CGFloat = 55, cellH: CGFloat = 92
            df.dateFormat = "MMMM yyyy"
            text(df.string(from: first), NSPoint(x: origin.x + 4, y: origin.y), size: 17, weight: .semibold)
            for (i, d) in ["S", "M", "T", "W", "T", "F", "S"].enumerated() {
                text(d, NSPoint(x: origin.x + CGFloat(i) * cellW + 4, y: origin.y + 30), size: 11, weight: .semibold, color: .gray)
            }
            let offset = cal.component(.weekday, from: first) - 1
            let days = cal.range(of: .day, in: .month, for: first)!.count
            for day in 1...days {
                let index = offset + day - 1
                let cell = NSRect(x: origin.x + CGFloat(index % 7) * cellW, y: origin.y + 50 + CGFloat(index / 7) * cellH, width: cellW, height: cellH)
                NSColor(white: 0.88, alpha: 1).setStroke()
                NSBezierPath(rect: cell).stroke()
                let date = cal.date(from: DateComponents(year: 2026, month: month, day: day))!
                text("\(day)", NSPoint(x: cell.minX + 4, y: cell.minY + 3), size: 11, color: .darkGray)
                for (k, e) in monthEvents.filter({ cal.isDate($0.start, inSameDayAs: date) }).enumerated() {
                    let chip = NSRect(x: cell.minX + 2, y: cell.minY + 20 + CGFloat(k) * 34, width: cellW - 4, height: 32)
                    NSColor(calibratedRed: 0.2, green: 0.5, blue: 1, alpha: 0.18).setFill()
                    NSBezierPath(roundedRect: chip, xRadius: 4, yRadius: 4).fill()
                    df.dateFormat = "h:mm a"
                    let style = NSMutableParagraphStyle()
                    style.lineBreakMode = .byTruncatingTail
                    (e.title as NSString).draw(in: NSRect(x: chip.minX + 3, y: chip.minY + 2, width: cellW - 8, height: 14), withAttributes: [
                        .font: NSFont.systemFont(ofSize: 9.5, weight: .semibold), .paragraphStyle: style,
                        .foregroundColor: NSColor(calibratedRed: 0.1, green: 0.3, blue: 0.7, alpha: 1)])
                    // A deadline is saved as a short slot ending at the due time: show the due time.
                    let isDeadline = e.end.timeIntervalSince(e.start) <= 15 * 60
                    text(isDeadline ? "due \(df.string(from: e.end))" : df.string(from: e.start), NSPoint(x: chip.minX + 3, y: chip.minY + 17), size: 8.5, color: .darkGray)
                }
            }
        }
    }
}
