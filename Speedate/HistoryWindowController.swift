import AppKit
import SpeedateCore

/// History (menu bar → History…, accuracy step 4): every batch of adds, moves and deletes for 60 days, newest first.
///
///   Added 4 events · Classes                                   [Undo this batch]
///   Sat Dec 5, 4:12 PM · from “CS 101 · Winter 2027”
///
/// "Undo this batch" works days later; if some events were changed since, it asks first
/// (Undo anyway / Skip changed / Cancel). Kept only on this Mac.
@MainActor
final class HistoryWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private let model: AppModel
    private let rows = FlippedStack()
    private let empty = NSTextField(wrappingLabelWithString:
        "Nothing yet. What you add, move or delete with Speedate shows up here for 60 days, each with “Undo this batch”.")
    /// Self-check: answers the “changed since” question instead of showing it.
    var answerChanged: ((BatchUndo.Check) -> AppModel.UndoChoice)?
    /// Self-check: the last “changed since” question's text.
    private(set) var lastQuestion: String?

    init(model: AppModel) {
        self.model = model
    }

    func show() {
        if window == nil { build() }
        reload()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    func close() { window?.close() }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 440), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Speedate History"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 480, height: 240)
        w.delegate = self
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = rows
        let note = NSTextField(labelWithString: "Kept on this Mac for 60 days. Nothing here is sent anywhere.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.translatesAutoresizingMaskIntoConstraints = false
        empty.textColor = .secondaryLabelColor
        empty.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        for v in [scroll, note, empty] { content.addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: note.topAnchor, constant: -8),
            note.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            note.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            rows.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            rows.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            rows.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            empty.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            empty.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            empty.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
        ])
        w.contentView = content
        w.center()
        window = w
    }

    /// Re-reads the list (on show, and when the model changes).
    func reload() {
        guard window != nil else { return }
        model.batchHistory.prune()
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let entries = model.batchHistory.entries
        empty.isHidden = !entries.isEmpty
        for (i, entry) in entries.enumerated() {
            let row = Self.row(entry, shaded: i % 2 == 1) { [weak self] in self?.undo(entry.id) }
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
    }

    private static let when: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d, h:mm a"
        return f
    }()

    private static func row(_ entry: HistoryEntry, shaded: Bool, undo: @escaping () -> Void) -> NSView {
        let first = NSTextField(labelWithString: "")
        let line = NSMutableAttributedString(string: entry.summary, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)])
        line.append(NSAttributedString(string: " · " + entry.calendars, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.secondaryLabelColor]))
        first.attributedStringValue = line
        first.lineBreakMode = .byTruncatingTail
        var detail = when.string(from: entry.date)
        if entry.kind == .added || entry.source != entry.items.first?.event.title { detail += " · from “\(entry.source)”" }
        if entry.items.count > 1 { detail += " · " + entry.items.prefix(3).map(\.event.title).joined(separator: ", ") + (entry.items.count > 3 ? "…" : "") }
        let second = NSTextField(labelWithString: detail)
        second.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        second.textColor = .secondaryLabelColor
        second.lineBreakMode = .byTruncatingTail
        for t in [first, second] { t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let text = NSStackView(views: [first, second])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let action: NSView
        if let undone = entry.undoneAt {
            let label = NSTextField(labelWithString: "Undone " + when.string(from: undone))
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            action = label
        } else {
            action = ClosureButton(title: "Undo this batch", run: undo)
        }
        action.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [text, action])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.wantsLayer = true
        if shaded { row.layer?.backgroundColor = NSColor.alternatingContentBackgroundColors.last?.cgColor }
        row.identifier = NSUserInterfaceItemIdentifier(entry.id.uuidString)
        row.setAccessibilityLabel("\(entry.summary) · \(entry.calendars) · \(detail) · \(entry.undoneAt == nil ? "Undo this batch" : "Undone")")
        return row
    }

    func undo(_ id: UUID) {
        model.undoBatch(id) { [weak self] check in
            guard let self else { return .cancel }
            let n = check.changed.count
            let question = "\(n == 1 ? "1 event was" : "\(n) events were") changed since: \(check.changed.prefix(3).map(\.event.title).joined(separator: ", "))"
            self.lastQuestion = question
            if let answerChanged = self.answerChanged { return answerChanged(check) }
            let alert = NSAlert()
            alert.messageText = question
            alert.informativeText = "Undo anyway puts back what Speedate did, over your changes. Skip changed undoes only the others."
            alert.addButton(withTitle: "Undo anyway")
            alert.addButton(withTitle: "Skip changed")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            switch alert.runModal() {
            case .alertFirstButtonReturn: return .all
            case .alertSecondButtonReturn: return .skipChanged
            default: return .cancel
            }
        }
    }

    // MARK: Self-check

    /// Each row's text as shown, top to bottom.
    var shownRows: [String] { rows.arrangedSubviews.map { $0.accessibilityLabel() ?? "" } }
    var isEmptyShown: Bool { !empty.isHidden }
}

/// A push button that runs a closure.
final class ClosureButton: NSButton {
    private var run: () -> Void = {}
    convenience init(title: String, run: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        controlSize = .small
        self.run = run
        target = self
        action = #selector(fire)
    }
    @objc private func fire() { run() }
}
