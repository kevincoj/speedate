import AppKit
import SpeedateCore

/// Capture: macOS's own drag-to-select → text read on this Mac → the best event in the popup.
/// The image goes to a private temporary file and is deleted as soon as it's read; the clipboard isn't touched.
@MainActor
final class CaptureController {
    private let quickAdd: QuickAddController
    private let bubble: BubbleController
    /// For captures with 2 or more events (nil: always the single popup).
    var checklist: ChecklistController?
    private let extractor = CaptureExtractor()
    private var capturing = false

    /// Milliseconds from releasing the drag to the popup on screen, for the last capture (shown in the log).
    private(set) var lastTiming: (read: Int, total: Int)?

    init(quickAdd: QuickAddController, bubble: BubbleController) {
        self.quickAdd = quickAdd
        self.bubble = bubble
        quickAdd.onOpenedByHand = { [weak self] in
            guard let self, self.readingInProgress else { return }
            self.readingCancelled = true
            self.readingWork?.cancel()  // also before the 250 ms are up: the tag must not appear over quick-add
            self.readingTag.hide()
        }
        readingTag.onCancel = { [weak self] in  // Esc while reading: nothing appears when the read finishes
            guard let self, self.readingInProgress else { return }
            self.readingCancelled = true
            self.readingWork?.cancel()  // also before the 250 ms are up: the tag must not appear over quick-add
            self.readingTag.hide()
        }
        warmUp()
    }

    /// Loads the text reader in the background (at launch, and again when ⇧⌘E is pressed: the system lets it cool down
    /// within seconds, and the drag gives it time to warm up again). See `TextReader.warmUp`.
    func warmUp(priority: TaskPriority = .utility) {
        Task.detached(priority: priority) { Self.warmUpNow() }
    }

    nonisolated static func warmUpNow() { TextReader.warmUp() }

    /// Black text on white, like a small screenshot (also used by the self-check).
    /// `fontSize` 13 and a tight width look like a real capture of a PDF or web page on screen.
    nonisolated static func picture(_ lines: [String], fontSize: CGFloat = 20, width: CGFloat = 640) -> CGImage? {
        let lineHeight = fontSize * 1.7
        let size = NSSize(width: width, height: max(160 * fontSize / 20, 24 + CGFloat(lines.count) * lineHeight + 16))
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            for (i, line) in lines.enumerated() {
                line.draw(at: NSPoint(x: 20, y: 24 + Double(i) * lineHeight),
                          withAttributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black])
            }
            return true
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: NSAffineTransform(transform: .init(scale: 2))])
    }

    // MARK: "Reading…" when the read is slow

    /// A read slower than this shows a small "Reading…" tag where the drag ended; the popup or list opens when it's read.
    static let readingDelay: TimeInterval = 0.25
    private var readingWork: DispatchWorkItem?
    private var readingCancelled = false
    private var readingInProgress = false
    private let readingTag = ReadingTag()
    /// Self-check: the tag is on screen.
    var isReadingTagShown: Bool { readingTag.isShown }
    func pressEscOnReadingTag() { readingTag.pressEsc() }

    /// Starts the 250 ms wait after the drag ends.
    func startReading(near point: NSPoint) {
        readingWork?.cancel()
        readingCancelled = false
        readingInProgress = true
        let work = DispatchWorkItem { [weak self] in self?.readingTag.show(near: point) }
        readingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.readingDelay, execute: work)
    }

    /// The read is done: the tag goes and the result shows, unless quick-add was opened meanwhile (⇧⌘D).
    func finishReading(_ show: () -> Void) {
        readingWork?.cancel()
        readingWork = nil
        readingInProgress = false
        readingTag.hide()
        if readingCancelled {
            readingCancelled = false
            return
        }
        show()
    }

    /// "Now" for reading dates in captures (the demo fixes it; otherwise the real clock).
    var clock: () -> Date = Date.init

    /// Demo: captures a fixed area of the screen (top-left origin, points) instead of the interactive drag, then reads it
    /// exactly like a real capture. `dragEnd` is where the drag would have ended (screen coordinates).
    func captureRegion(_ rect: CGRect, dragEnd: NSPoint) {
        guard !capturing else { return }
        capturing = true
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-capture-\(UUID().uuidString).png")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-R", "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))", file.path]
        task.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.finished(file, at: dragEnd) }
        }
        do { try task.run() } catch { capturing = false }
    }

    func start() {
        guard !capturing else { return }
        if checklist?.holdForNewCapture() == true { return }  // a list with changes is waiting: bring it back first
        guard CGPreflightScreenCaptureAccess() else {
            log.info("Capture: permission NO at start")
            CGRequestScreenCaptureAccess()  // asks the first time; afterwards it's in System Settings
            showPermissionBubble()
            return
        }
        capturing = true
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-capture-\(UUID().uuidString).png")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -i: drag to select (Esc cancels) · -x: no sound · -o: no window shadow
        task.arguments = ["-i", "-x", "-o", file.path]
        task.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.finished(file) }
        }
        do {
            try task.run()
            warmUp(priority: .userInitiated)  // while you drag
        } catch {
            capturing = false
            bubble.show(.failure, "Couldn't start capture", detail: error.localizedDescription, actions: [])
        }
    }

    /// Debug mode (off unless Speedate is opened with `--debug-capture <folder>`): the last captured image is
    /// kept there as last-capture.png, replacing the previous one, so you can see what was actually read.
    static let debugFolder: URL? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--debug-capture"), args.indices.contains(i + 1) else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }()

    private func finished(_ file: URL, at dragEnd: NSPoint? = nil) {
        let released = CFAbsoluteTimeGetCurrent()
        let point = dragEnd ?? NSEvent.mouseLocation  // where the drag ended
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 1
        let permitted = CGPreflightScreenCaptureAccess()
        guard FileManager.default.fileExists(atPath: file.path) else {
            capturing = false  // Esc: nothing captured, nothing shown
            log.info("Capture: cancelled (no image) · permission \(permitted ? "yes" : "NO", privacy: .public)")
            return
        }
        let now = clock()
        let debugFolder = Self.debugFolder
        startReading(near: point)
        // (The controller lives as long as the app, so holding it here is fine.)
        Task.detached(priority: .userInitiated) { [extractor, self] in
            if let debugFolder { Self.keepForDebugging(file, in: debugFolder) }
            let image = TextReader.loadAndRemove(file)  // the image is never kept (except in debug mode)
            let readStart = CFAbsoluteTimeGetCurrent()
            let (lines, readError): ([OCRLine], String?) = {
                guard let image else { return ([], nil) }
                do { return (try TextReader.read(image), nil) } catch { return ([], error.localizedDescription) }
            }()
            let readTime = CFAbsoluteTimeGetCurrent() - readStart
            let result = extractor.extract(lines, now: now)
            let size = image.map { "\($0.width)×\($0.height) px = \(Int(Double($0.width) / scale))×\(Int(Double($0.height) / scale)) pt at \(scale)×, \($0.bitsPerComponent)-bit" } ?? "unreadable"
            await MainActor.run {
                log.info("Capture: permission \(permitted ? "yes" : "NO", privacy: .public) · image \(size, privacy: .public) · drag ended at \(Int(point.x)),\(Int(point.y)) pt\(readError.map { " · read failed: \($0)" } ?? "", privacy: .public)")
                self.finishReading {
                    if !permitted {
                        self.showPermissionBubble()
                    } else if image == nil || readError != nil {
                        self.bubble.show(.failure, "Couldn't read the capture",
                                         detail: readError ?? "The captured image couldn't be opened. Try again.", actions: [])
                    } else {
                        self.present(result, near: point, now: now)
                    }
                }
                let total = Int((CFAbsoluteTimeGetCurrent() - released) * 1000)
                self.lastTiming = (Int(readTime * 1000), total)
                log.info("Capture: text read in \(Int(readTime * 1000)) ms; popup after \(total) ms (\(lines.count) lines, \(result.events.count) events)")
                self.capturing = false
            }
        }
    }

    nonisolated private static func keepForDebugging(_ file: URL, in folder: URL) {
        let fm = FileManager.default
        let target = folder.appendingPathComponent("last-capture.png")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.removeItem(at: target)
        do {
            try fm.copyItem(at: file, to: target)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        } catch {
            log.error("Capture debug: couldn't keep the image: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func showPermissionBubble() {
        bubble.show(.failure, "Speedate needs Screen Recording permission",
                    detail: "Turn on Speedate in System Settings › Privacy & Security › Screen & System Audio Recording, then quit and reopen Speedate.",
                    actions: [.init("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }])
    }

    /// Shows what was found: the best event, the popup with an empty date, or "No text found".
    func present(_ result: CaptureResult, near point: NSPoint, now: Date = Date()) {
        guard result.hasText else {
            bubble.show(.failure, "No text found", detail: "Drag over text that has a date in it.", actions: [], autoHide: 3)
            return
        }
        if let best = result.best, result.events.count >= 2, let checklist {
            let read = best.reference.map { "Read as of \(Self.stamp($0.date, withTime: $0.hasTime))" } ?? ""
            checklist.show(result, summary: Self.summary(best.draft), info: read, near: point, now: now)
        } else if let best = result.best {
            var notes: [String] = []
            if let ref = best.reference { notes.append("Read as of \(Self.stamp(ref.date, withTime: ref.hasTime))") }
            let more = result.events.count - 1
            if more > 0 { notes.append("\(more) more date\(more == 1 ? "" : "s") found") }
            if best.isPast { notes.append("This date has passed") }
            var draft = best.draft
            if let p = draft.pending {
                // One event whose date isn't known ("Week 3 Wed"): When starts empty, so Enter waits for a typed date.
                notes.insert("\(p.label.replacingOccurrences(of: " · ", with: ": ")) Type the date in When", at: 0)
                draft.start = nil; draft.end = nil; draft.pending = nil; draft.dateConfidence = .unknown
            }
            quickAdd.showCaptured(draft, summary: Self.summary(best.draft), info: notes.joined(separator: " · "), near: point)
        } else if let undated = result.undated {
            quickAdd.showCaptured(undated, summary: Self.summary(undated), info: "No date found: type one in When", near: point)
        }
    }

    /// The top box shows the start of the captured text.
    static func summary(_ draft: EventDraft) -> String {
        let text = draft.notes.components(separatedBy: "\n\nCaptured with Speedate").first ?? draft.notes
        let line = text.replacingOccurrences(of: "\n", with: " ")
        return line.count > 90 ? String(line.prefix(88)) + "…" : line
    }

    static func stamp(_ date: Date, withTime: Bool = true) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = withTime ? "EEE MMM d, h:mm a" : "EEE MMM d"
        return f.string(from: date)
    }
}

/// The small "Reading…" tag shown while a big capture is read. It takes the keyboard like the popup did, so Esc cancels.
@MainActor
private final class ReadingTag {
    private final class Panel: NSPanel {
        var onEsc: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onEsc?() }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { onEsc?() }  // other keys are ignored quietly (no beep) while it reads
        }
    }
    private let panel: Panel
    /// Esc while it's up.
    var onCancel: (() -> Void)? {
        get { panel.onEsc }
        set { panel.onEsc = newValue }
    }

    init() {
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 112, height: 32),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let background = NSVisualEffectView(frame: panel.contentRect(forFrameRect: panel.frame))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 16
        background.layer?.masksToBounds = true

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let label = NSTextField(labelWithString: "Reading…")
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        let row = NSStackView(views: [spinner, label])
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(row)
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            row.centerYAnchor.constraint(equalTo: background.centerYAnchor),
        ])
        panel.contentView = background
        // A click elsewhere while it reads cancels, like Esc.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                self.panel.onEsc?()
            }
        }
    }

    var isShown: Bool { panel.isVisible }

    /// Just below and right of where the drag ended, kept on screen.
    func show(near point: NSPoint) {
        var origin = NSPoint(x: point.x + 8, y: point.y - 8 - panel.frame.height)
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - panel.frame.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - panel.frame.height - 8)
        }
        panel.setFrameOrigin(origin)
        panel.makeKeyAndOrderFront(nil)  // like the popup: takes Esc without bringing Speedate forward
    }

    /// Self-check: Esc sent through the tag's window as a real key press.
    func pressEsc() {
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
            panel.sendEvent(e)
        }
    }

    func hide() { panel.orderOut(nil) }
}
