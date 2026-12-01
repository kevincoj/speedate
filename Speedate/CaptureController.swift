import AppKit
import SpeedateCore

/// Capture: macOS's own drag-to-select → text read on this Mac → the best event in the popup.
/// The image goes to a private temporary file and is deleted as soon as it's read; the clipboard isn't touched.
@MainActor
final class CaptureController {
    private let quickAdd: QuickAddController
    private let bubble: BubbleController
    private let extractor = CaptureExtractor()
    private var capturing = false

    /// Milliseconds from releasing the drag to the popup on screen, for the last capture (shown in the log).
    private(set) var lastTiming: (read: Int, total: Int)?

    init(quickAdd: QuickAddController, bubble: BubbleController) {
        self.quickAdd = quickAdd
        self.bubble = bubble
        warmUp()
    }

    /// Reads a small picture with text at launch so the text reader and word rules are loaded before the first capture.
    /// (A blank picture isn't enough: the reader only loads fully when it sees text.)
    func warmUp() {
        guard let sample = Self.picture(["Warm up", "study group tmr 4pm in Powell Library"]) else { return }
        Task.detached(priority: .utility) {
            _ = CaptureExtractor().extract((try? TextReader.read(sample)) ?? [])  // its own copy: never shared with a capture
        }
    }

    /// Black text on white, like a small screenshot (also used by the self-check).
    nonisolated static func picture(_ lines: [String]) -> CGImage? {
        let size = NSSize(width: 640, height: 160)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            for (i, line) in lines.enumerated() {
                line.draw(at: NSPoint(x: 20, y: 24 + Double(i) * 34),
                          withAttributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.black])
            }
            return true
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: NSAffineTransform(transform: .init(scale: 2))])
    }

    func start() {
        guard !capturing else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()  // asks the first time; afterwards it's in System Settings
            bubble.show(.failure, "Speedate needs Screen Recording permission",
                        detail: "Turn on Speedate in System Settings › Privacy & Security › Screen & System Audio Recording, then quit and reopen Speedate.",
                        actions: [.init("Open Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                        }])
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
        } catch {
            capturing = false
            bubble.show(.failure, "Couldn't start capture", detail: error.localizedDescription, actions: [])
        }
    }

    private func finished(_ file: URL) {
        let released = CFAbsoluteTimeGetCurrent()
        let point = NSEvent.mouseLocation  // where the drag ended
        guard FileManager.default.fileExists(atPath: file.path) else {
            capturing = false  // Esc: nothing captured, nothing shown
            return
        }
        let now = Date()
        // (The controller lives as long as the app, so holding it here is fine.)
        Task.detached(priority: .userInitiated) { [extractor, self] in
            let image = TextReader.load(file)
            try? FileManager.default.removeItem(at: file)  // the image is never kept
            let readStart = CFAbsoluteTimeGetCurrent()
            let lines = image.flatMap { try? TextReader.read($0) } ?? []
            let readTime = CFAbsoluteTimeGetCurrent() - readStart
            let result = extractor.extract(lines, now: now)
            await MainActor.run {
                self.present(result, near: point)
                let total = Int((CFAbsoluteTimeGetCurrent() - released) * 1000)
                self.lastTiming = (Int(readTime * 1000), total)
                log.info("Capture: text read in \(Int(readTime * 1000)) ms; popup after \(total) ms (\(lines.count) lines, \(result.events.count) events)")
                self.capturing = false
            }
        }
    }

    /// Shows what was found: the best event, the popup with an empty date, or "No text found".
    func present(_ result: CaptureResult, near point: NSPoint) {
        guard result.hasText else {
            bubble.show(.failure, "No text found", detail: "Drag over text that has a date in it.", actions: [], autoHide: 3)
            return
        }
        if let best = result.best {
            var notes: [String] = []
            if let ref = best.reference { notes.append("Read as of \(Self.stamp(ref.date, withTime: ref.hasTime))") }
            let more = result.events.count - 1
            if more > 0 { notes.append("\(more) more date\(more == 1 ? "" : "s") found") }
            if best.isPast { notes.append("This date has passed") }
            quickAdd.showCaptured(best.draft, summary: Self.summary(best.draft), info: notes.joined(separator: " · "), near: point)
        } else if let undated = result.undated {
            quickAdd.showCaptured(undated, summary: Self.summary(undated), info: "No date found: type one in When", near: point)
        }
    }

    /// The top box shows the start of the captured text.
    private static func summary(_ draft: EventDraft) -> String {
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
