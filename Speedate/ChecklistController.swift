import AppKit
import SpeedateCore

/// A panel that handles the checklist's keys itself when no title is being edited.
final class ChecklistPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘Enter, ⌘E, ⌘A and ⌘K, also while a row is being edited (or the calendar picker is open).
        if event.modifierFlags.contains(.command), [36, 76, 14, 0, 40].contains(event.keyCode), onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// The checklist for a capture with 2 or more events. Logic (ticks, keys, editing) is `Checklist` in SpeedateCore;
/// this draws it and connects it to saving.
@MainActor
final class ChecklistController: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    private let model: AppModel
    private let quickAdd: QuickAddController
    private let panel: ChecklistPanel

    private var list = Checklist(events: [])
    private var sourceText = ""
    private var point = NSPoint.zero
    private var capturedAt = Date()
    /// Hidden on purpose (⌘E opened the full popup): don't treat it as a cancel.
    private var handingOff = false
    /// ⇧⌘E with no changes while a row was open in the full popup: closing it doesn't bring the list back.
    private var discardingForCapture = false

    private let header = NSTextField(labelWithString: "")
    private let info = NSTextField(labelWithString: "")
    private let rowsStack = FlippedStack()
    private let scroll = NSScrollView()
    private var scrollHeight: NSLayoutConstraint!
    private let calendarLabel = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let guessReview = NSTextField(labelWithString: "")
    private let message = NSTextField(labelWithString: "")
    /// "Show details ⌘I" / "Hide details ⌘I", in the footer; each new list starts compact.
    private let detailsButton = NSButton(title: "Show details ⌘I", target: nil, action: nil)
    private var rowViews: [RowView] = []
    /// The page's questions ("Week 1 starts: …", "Which year?"), above the rows.
    private let questionsStack = NSStackView()
    private var questionViews: [QuestionView] = []
    /// ⌘K: the calendar for the whole list (between the rows and the footer).
    private let pickerView = CalendarPickerView()
    /// Counts Esc warnings, so an old timer doesn't clear a newer one.
    private var escapeWarning = 0
    private static let parser = QuickAddParser()

    static let rowHeight: CGFloat = 32
    static let visibleRows = 8

    init(model: AppModel, quickAdd: QuickAddController) {
        self.model = model
        self.quickAdd = quickAdd
        panel = ChecklistPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 10),
                               styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        buildPanel()
        panel.onKey = { [weak self] event in self?.key(event) ?? false }
    }

    // MARK: Showing

    func show(_ result: CaptureResult, summary: String, info infoText: String, near point: NSPoint, now: Date = Date()) {
        list = Checklist(events: result.events, start: result.bestIndex, now: now, parser: Self.parser,
                         destination: model.destination, alreadyAddedIn: { [model] in model.isAlreadyAdded($0, in: $1) },
                         questions: result.questions, suggestions: result.suggestions)
        pickerView.close()
        sourceText = summary
        capturedAt = now
        self.point = point
        header.stringValue = "\(result.events.count) events found"
        info.stringValue = infoText
        message.stringValue = ""
        rebuildQuestions()
        rebuildRows()
        render()
        place(near: point)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(nil)  // keys come to the panel until a title is edited
        focusQuestionField()
        refreshCalendars()
    }

    /// The calendar list (for the picker and the colours) is fetched again in the background each time.
    private func refreshCalendars() {
        Task { [weak self] in
            guard let self else { return }
            await self.model.refreshCalendarChoices()
            self.pickerView.update(choices: self.model.pickerChoices)
            self.render()
        }
    }

    // MARK: ⌘K: the list's calendar

    private func openPicker() {
        finishEditingIfNeeded()
        keepingTop { pickerView.open(choices: model.pickerChoices, current: list.batchCalendar) }
        render()
    }

    private func closePicker() {
        keepingTop { pickerView.close() }
        panel.makeFirstResponder(nil)
        render()
    }

    /// The list grows or shrinks downwards: its top stays where it is, unless that would push it off the bottom of the
    /// screen (then it moves up just enough).
    private func keepingTop(_ change: () -> Void) {
        let top = panel.frame.maxY
        change()
        panel.layoutIfNeeded()
        if let content = panel.contentView { panel.setContentSize(content.fittingSize) }  // shrinks back when the picker closes
        guard panel.isVisible else { return }
        var y = top - panel.frame.height
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        if let visible = placementBounds ?? screen?.visibleFrame { y = max(y, visible.minY + 8) }
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: y))
    }

    var pickerIsOpen: Bool { !pickerView.isHidden }
    var picker: CalendarPickerView { pickerView }

    /// The demo's stage stands in for the screen when placing the list (nil: the screen, as always).
    var placementBounds: NSRect?
    /// Where it is on screen (the demo checks it's inside the recording).
    var panelFrame: NSRect { panel.frame }

    private func place(near point: NSPoint) {
        panel.layoutIfNeeded()
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        guard let visible = placementBounds ?? screen?.visibleFrame else { return }
        let size = panel.frame.size
        var origin = NSPoint(x: point.x + 16, y: point.y - size.height - 16)
        if origin.y < visible.minY + 8 { origin.y = point.y + 16 }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        panel.setFrameOrigin(origin)
    }

    private func hide() {
        pickerView.close()
        keptAfterClickAway = false
        newCaptureAsked = false
        panel.orderOut(nil)
    }

    /// Clicked elsewhere while the list had changes: it stays open, waiting.
    private var keptAfterClickAway = false
    /// ⇧⌘E was pressed while this list had changes: the next ⇧⌘E discards it.
    private var newCaptureAsked = false

    /// ⇧⌘E (a new capture) while a list with changes is open: the first time, bring the list back and say how to go on
    /// (true: don't capture yet); the second time, close it and let the capture start (false). No changes: false.
    func holdForNewCapture() -> Bool {
        if quickAdd.isEditingRow {
            // A row is open in the full popup (⌘E), so the list is hidden behind it: with changes in either,
            // the row goes back to the list (keeping the popup's edits) and the list comes back first.
            guard !list.closesOnClickAway || quickAdd.rowHasEdits else {
                // Nothing to lose: both close and the capture starts.
                discardingForCapture = true
                quickAdd.close()
                discardingForCapture = false
                hide()
                return false
            }
            quickAdd.returnRowToList()
            newCaptureAsked = true
            keptAfterClickAway = false
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            render()
            return true
        }
        guard panel.isVisible, !list.closesOnClickAway else { return false }
        if newCaptureAsked {
            hide()
            return false
        }
        newCaptureAsked = true
        keptAfterClickAway = false
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        render()
        return true
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !handingOff else { return }
        // Clicking elsewhere cancels, like the popup (nothing is added), unless that would lose your changes:
        // then the list stays open until you come back to it or press Esc twice.
        if list.closesOnClickAway { hide(); return }
        keptAfterClickAway = true
        render()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard keptAfterClickAway else { return }
        keptAfterClickAway = false
        render()
    }

    // MARK: Keys

    private func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        if pickerIsOpen && !(event.keyCode == 40 && flags == .command) { return false }  // the picker's search box has the keys
        let key: Checklist.Key
        switch event.keyCode {
        case 126: key = .up
        case 125: key = .down
        case 49 where flags.isEmpty: key = .space
        case 36, 76: key = flags.contains(.command) ? .commandEnter : .enter
        case 48: key = event.modifierFlags.contains(.shift) ? .backTab : .tab
        case 53: key = .escape
        case 14 where flags == .command: key = .commandE
        case 0 where flags == .command: key = .commandA
        case 34 where flags == .command: key = .commandI
        case 40 where flags == .command:
            if pickerIsOpen { closePicker(); return true }  // ⌘K again closes it
            key = .commandK
        default:
            // ←/→, Home/End, Page Up/Down, F-keys, fn-Delete aren't typing (they'd replace the title).
            guard flags.isEmpty, ![123, 124].contains(event.keyCode), let c = event.characters, Checklist.isTyping(c)
            else { return false }
            key = .character(c)
        }
        press(key)
        return true
    }

    /// Runs one key through the checklist and acts on the outcome (also used by the self-check).
    func press(_ key: Checklist.Key) {
        let wasEditing = list.editing
        if key == .commandA, wasEditing != nil || questionHasKeys {
            (panel.firstResponder as? NSText)?.selectAll(nil)  // ⌘A in the box selects what's typed
            return
        }
        newCaptureAsked = false
        let detailsBefore = list.showDetails
        let outcome = list.handle(key)
        if wasEditing != nil && list.editing == nil { rowEditFinished() }
        message.stringValue = ""
        switch outcome {
        case .confirmDiscard:
            escapeWarning += 1
            let warning = escapeWarning
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.escapeWarning == warning, self.list.escapeArmed else { return }
                self.list.disarmEscape()
                self.render()
            }
        case .none:
            if key == .enter && wasEditing == nil && list.tickedCount == 0 {
                message.stringValue = "Nothing is ticked. Space ticks a row; ⌘⏎ adds all."
            } else if key == .commandEnter && wasEditing == nil {
                message.stringValue = "All of these were already added. Space ticks one to add it again."
            }
        case .add(let drafts):
            let rows = list.lastAddedRows
            hide()
            model.submitBatch(drafts, sourceText: sourceText, to: list.batchCalendar, rowCalendars: rows.map { list.rows[$0].calendar })
            return
        case .pickCalendar:
            openPicker()
            return
        case .waiting:
            message.stringValue = "This row's date isn't known yet: answer the question above, or type a date on it."
        case .cancel:
            hide()
            return
        case .edit(let row):
            openInPopup(row)
            return
        }
        let questionsBefore = questionViews.map(\.answeredShown)
        render()
        // A question folded or opened again, or details shown/hidden: the panel fits again (it shrinks too).
        if questionViews.map(\.answeredShown) != questionsBefore || list.showDetails != detailsBefore { keepingTop {} }
        if list.editing != nil && wasEditing != list.editing { startEditingField() }  // a new box (typing, or Tab to the next row)
        focusQuestionField()
    }

    // MARK: Page questions: a box at the top, asked once

    private func rebuildQuestions() {
        questionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        questionViews = list.questions.indices.map { i in
            let v = QuestionView()
            v.field.delegate = self
            v.onClick = { [weak self] in
                guard let self else { return }
                self.finishEditingIfNeeded()
                self.list.focusQuestion(i)
                self.render()
                self.keepingTop {}
                self.focusQuestionField()
            }
            questionsStack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: questionsStack.widthAnchor).isActive = true
            return v
        }
        questionsStack.isHidden = list.questions.isEmpty
    }

    /// The focused question's box has the keys (its text cursor at the end); otherwise the list does.
    private func focusQuestionField() {
        guard let q = list.focusedQuestion, questionViews.indices.contains(q) else {
            if let editor = panel.firstResponder as? NSText, questionViews.contains(where: { $0.field.currentEditor() === editor }) {
                panel.makeFirstResponder(nil)
            }
            return
        }
        let field = questionViews[q].field
        if field.currentEditor() == nil {
            panel.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
    }

    private func waitingCount(for kind: PageQuestion) -> Int {
        list.rows.filter { $0.draft.pending?.question == kind }.count
    }

    /// A click elsewhere in the list while a row is being edited: keep the edit, give the keys back to the list.
    private func finishEditingIfNeeded() {
        guard list.editing != nil else { return }
        list.finishEditing()
        rowEditFinished()
    }

    private func rowEditFinished() {
        panel.makeFirstResponder(nil)
        render()
    }

    // MARK: Editing a row: a box under it, read like quick-add as you type

    private func startEditingField() {
        guard let row = list.editing, rowViews.indices.contains(row) else { return }
        let field = rowViews[row].editBox
        field.stringValue = list.editText
        panel.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)  // after what's typed
        }
    }

    private func beginEditing(_ row: Int) {
        if list.editing == row { return }
        finishEditingIfNeeded()
        list.beginEditing(at: row)
        render()
        startEditingField()
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSTextField, let q = questionViews.firstIndex(where: { $0.field === field }) {
            list.setAnswerText(q, field.stringValue)
            render()
            return
        }
        guard let field = obj.object as? NSTextField, let row = list.editing, rowViews[row].editBox === field else { return }
        newCaptureAsked = false  // carrying on with the list: the next ⇧⌘E asks again
        list.setEditingText(field.stringValue)
        render()
        settleLater()
    }

    /// A partial date word ("f" for "fri") waits on the row; after a short pause without typing it's read as it stands.
    private var settleWork: DispatchWorkItem?
    private func settleLater() {
        settleWork?.cancel()
        guard list.isHoldingWord else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.list.isHoldingWord else { return }
            self.list.settleEditing()
            self.render()
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let key: Checklist.Key
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): key = .enter
        case #selector(NSResponder.insertTab(_:)): key = .tab
        case #selector(NSResponder.insertBacktab(_:)): key = .backTab
        case #selector(NSResponder.cancelOperation(_:)): key = .escape
        case #selector(NSResponder.moveUp(_:)): key = .up
        case #selector(NSResponder.moveDown(_:)): key = .down
        default: return false
        }
        press(key)
        return true
    }

    // MARK: ⌘E: the full popup for one row

    /// The full popup's top box: the row's own captured text (each listed event's notes hold only its own part).
    func popupSummary(row: Int) -> String {
        list.rows.indices.contains(row) ? CaptureController.summary(list.rows[row].draft) : sourceText
    }

    private func openInPopup(_ row: Int) {
        guard list.rows.indices.contains(row) else { return }
        handingOff = true
        hide()
        handingOff = false
        // A waiting row opens with When empty: the popup saves it back only once a date is typed.
        var draft = list.rows[row].draft
        if draft.pending != nil { draft.start = nil; draft.end = nil; draft.pending = nil; draft.dateConfidence = .unknown }
        quickAdd.showForEditing(draft, calendar: list.destination(ofRow: row), summary: popupSummary(row: row), near: point) { [weak self] edited, chosen, clickedAway in
            guard let self, !self.discardingForCapture else { return }
            if clickedAway {
                // Clicked into another app: the list goes too, like clicking away from it, unless it has changes.
                guard !self.list.closesOnClickAway else { return }
                self.keptAfterClickAway = true
                self.render()
                self.panel.orderFront(nil)
                return
            }
            if let edited {
                // A calendar picked in the popup is this row's own (the footer's stays as it is).
                if let chosen, chosen != self.list.destination(ofRow: row) { self.list.setCalendar(chosen, forRow: row) }
                self.list.replace(row, with: edited, isPast: Checklist.isPast(edited, now: Date()),
                                  alreadyAdded: self.model.isAlreadyAdded(edited, in: self.list.destination(ofRow: row)))
            }
            self.rebuildRows()
            self.render()
            self.panel.makeKeyAndOrderFront(nil)
            self.panel.makeFirstResponder(nil)
        }
    }

    // MARK: Drawing

    private func rebuildRows() {
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rowViews = list.rows.indices.map { i in
            let v = RowView()
            v.editBox.delegate = self
            v.onToggle = { [weak self] in
                guard let self else { return }
                self.newCaptureAsked = false
                self.finishEditingIfNeeded()
                self.list.setTicked(i, !self.list.rows[i].ticked)
                self.render()
            }
            v.onClick = { [weak self] onTitle in
                guard let self else { return }
                self.newCaptureAsked = false
                if self.list.editing == i { return }  // a click in the row being edited
                if onTitle && self.list.cursor == i { self.beginEditing(i); return }  // a click in the highlighted row's title
                self.finishEditingIfNeeded()
                self.list.moveCursor(to: i)
                self.render()
            }
            v.onDoubleClickTitle = { [weak self] in self?.beginEditing(i) }
            rowsStack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            return v
        }
        scrollHeight.constant = listHeight
    }

    /// The rows' height: a Repeats line and (with "Show details") a details line add to a row.
    private var listHeight: CGFloat {
        list.rows.prefix(Self.visibleRows).reduce(CGFloat(0)) {
            $0 + Self.rowHeight + ($1.draft.repeats == nil ? 0 : RowView.repeatsHeight) + (list.showDetails ? RowView.detailsHeight : 0)
        }
    }

    private func render() {
        for (i, row) in list.rows.enumerated() where rowViews.indices.contains(i) {
            let own = list.ownCalendar(ofRow: i).map { d in CalendarChoice(destination: d, colorHex: model.color(of: d)) }
            // "Show details": the full place, the guesses and the calendar this row goes to.
            let goesTo = (row.calendar ?? list.batchCalendar).map { d in CalendarChoice(destination: d, colorHex: model.color(of: d)) }
            rowViews[i].show(row, isCursor: i == list.cursor, isEditing: i == list.editing, calendar: own,
                             details: list.showDetails ? (list.details(ofRow: i), goesTo) : nil,
                             isGuessReview: i == list.guessReviewRow)
        }
        guessReview.stringValue = list.guessReviewFooter ?? ""
        guessReview.isHidden = list.guessReviewFooter == nil
        renderCalendar()
        detailsButton.title = list.showDetails ? "Hide details ⌘I" : "Show details ⌘I"
        for (i, q) in list.questions.enumerated() where questionViews.indices.contains(i) {
            questionViews[i].show(q, waiting: waitingCount(for: q.kind), focused: list.focusedQuestion == i)
        }
        if let r = list.editing, rowViews.indices.contains(r), rowViews[r].editBox.stringValue != list.editText {
            rowViews[r].editBox.stringValue = list.editText  // keys that came through the list (not the box itself)
        }
        // The row being edited is taller (its box sits under it); the list grows downwards, its top stays put.
        let height = listHeight + (list.editing != nil ? RowView.boxHeight : 0)
        if scrollHeight.constant != height {
            let top = panel.frame.maxY
            scrollHeight.constant = height
            panel.layoutIfNeeded()
            if panel.isVisible { panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: top - panel.frame.height)) }
        }
        if rowViews.indices.contains(list.cursor) {
            rowViews[list.cursor].scrollToVisible(rowViews[list.cursor].bounds)
        }
        focusQuestionField()
        hint.textColor = .tertiaryLabelColor
        hint.isHidden = false
        if newCaptureAsked {
            hint.stringValue = "⇧⌘E again for a new capture"
            hint.textColor = .labelColor
        } else if keptAfterClickAway {
            hint.stringValue = "Changes kept · click the list to go on · Esc twice discards"
            hint.textColor = .labelColor
        } else if pickerIsOpen {
            hint.stringValue = "Choose the calendar for every row (a row changed with ⌘E keeps its own)"
        } else if list.editing != nil {
            hint.stringValue = "Type a date, time, place or title · ⏎ done · Tab next row · Esc undo"
        } else if list.escapeArmed {
            hint.stringValue = "Esc again to discard changes"
            hint.textColor = .labelColor
        } else if let q = list.focusedQuestion, list.questions.indices.contains(q) {
            let n = waitingCount(for: list.questions[q].kind)
            hint.stringValue = "⏎ \(list.questions[q].answered ? "change" : "fill in") \(n == 1 ? "1 row" : "\(n) rows") · Tab to the rows · ⌘⏎ add the others · Esc cancel"
        } else if let keys = list.guessReviewKeys {
            hint.stringValue = keys
        } else if list.guessReviewFooter != nil {
            hint.stringValue = ""
            hint.isHidden = true  // the count or done line already gives Enter's action
        } else {
            let all = list.addAllRows.filter { !$0.isWaiting }.count
            let waiting = list.waitingCount
            hint.stringValue = "type to edit · Tab next · Space tick · ⏎ add \(list.tickedCount) · ⌘⏎ add all \(all)"
                + (waiting > 0 ? " · \(waiting) waiting" : "") + " · ⌘A tick all · ⌘E full edit · Esc cancel"
        }
    }

    /// The footer: "Calendar: ● Classes  ⌘K", the dot in the calendar's colour.
    private func renderCalendar() {
        guard let d = list.batchCalendar else { calendarLabel.stringValue = ""; return }
        let size = NSFont.systemFontSize
        // Full-strength colour: the grey shades vanish against the list's dark see-through background (owner 2026-12-06).
        let line = NSMutableAttributedString(string: "Calendar: ", attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor])
        line.append(CalendarPickerView.line(CalendarChoice(destination: d, colorHex: model.color(of: d)), size: size))
        line.append(NSAttributedString(string: "  ⌘K", attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.tertiaryLabelColor]))
        calendarLabel.attributedStringValue = line
    }

    @objc private func toggleDetails() { press(.commandI) }

    // MARK: Self-check

    var showsDetails: Bool { list.showDetails }
    var detailsButtonTitle: String { detailsButton.title }
    func rowDetailsText(_ i: Int) -> String? { rowViews.indices.contains(i) && !rowViews[i].detailsLabel.isHidden ? rowViews[i].detailsLabel.stringValue : nil }

    var calendarText: String { calendarLabel.stringValue }
    var batchCalendar: Destination? { list.batchCalendar }
    /// As if the calendar was picked in the footer's picker.
    func pickCalendarForList(_ d: Destination) { list.setCalendar(d); closePicker() }

    var isShown: Bool { panel.isVisible }
    var hintText: String { hint.stringValue }
    var guessReviewText: String { guessReview.stringValue }
    /// The footer's keys fit without being cut off.
    var hintFits: Bool {
        panel.layoutIfNeeded()
        return hint.attributedStringValue.size().width <= panel.frame.width - 32
    }
    var messageText: String { message.stringValue }
    var rows: [Checklist.Row] { list.rows }
    var cursor: Int { list.cursor }
    /// What each row shows on screen: "☑ Tue Dec 8, 3:00–6:00 PM · Final exam · <tag>".
    var shownRows: [String] { rowViews.map(\.summary) }
    /// The question boxes as shown: "⚠ Which year? [2026] · 4 rows wait …" or "✓ Year: 2026".
    var shownQuestions: [String] { questionViews.map(\.summary) }
    /// A question's answer box has the keys.
    var questionHasKeys: Bool {
        guard let editor = panel.firstResponder as? NSText else { return false }
        return questionViews.contains { $0.field.currentEditor() === editor }
    }
    /// Self-check: where each row's date column starts (the same on every row; a long Repeats line can't push it).
    var whenColumnX: [CGFloat] { panel.layoutIfNeeded(); return rowViews.map { $0.when.convert(NSPoint.zero, to: nil).x } }
    /// The editing row is drawn differently (a box under it with the cursor in it, an "editing" tag).
    var editingRowLooksEdited: Bool {
        guard let row = list.editing, rowViews.indices.contains(row) else { return false }
        let v = rowViews[row]
        let field = (panel.firstResponder as? NSText)?.delegate as? NSTextField
        return !v.editBox.isHidden && v.tagLabel.stringValue == "editing" && field === v.editBox
    }
    /// How many characters are selected in the box.
    var boxSelection: Int { (panel.firstResponder as? NSTextView)?.selectedRange().length ?? -1 }
    /// What's in the editing row's box.
    var editBoxText: String { list.editing.map { rowViews[$0].editBox.stringValue } ?? "" }
    /// Types into the editing row's box like the keyboard would (the text box's own typing, not the list's keys).
    func typeInBox(_ text: String) {
        guard let editor = panel.firstResponder as? NSTextView else { return }
        editor.insertText(text, replacementRange: editor.selectedRange())
    }
    /// A real ⌘A or Esc key press sent through the window.
    func pressKey(_ keyCode: UInt16, _ characters: String, command: Bool = false, shift: Bool = false) {
        var flags: NSEvent.ModifierFlags = []
        if command { flags.insert(.command) }
        if shift { flags.insert(.shift) }
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) {
            if command, panel.performKeyEquivalent(with: e) { return }
            panel.sendEvent(e)
        }
    }
    var panelSize: NSSize { panel.frame.size }
    /// Keys go to the list (not to a title box): no text editor has the keyboard.
    var keysGoToList: Bool { !(panel.firstResponder is NSText) }
    /// A real mouse click (down and up) on a row's tick box, sent through the window like the trackpad would.
    func clickTickBox(row: Int) {
        guard rowViews.indices.contains(row) else { return }
        let box = rowViews[row].box
        let p = box.convert(NSPoint(x: box.bounds.midX, y: box.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                panel.sendEvent(e)
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))  // let a double-click wait time pass
    }
    /// A real Space key press sent through the window (no title being edited).
    func pressSpaceKey() {
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: panel.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                    isARepeat: false, keyCode: 49) {
            panel.sendEvent(e)
        }
    }

    /// As if the row was clicked.
    func click(row: Int) { if rowViews.indices.contains(row) { rowViews[row].onClick?(false) } }
    /// As if the row's title was clicked.
    func clickTitle(row: Int) { if rowViews.indices.contains(row) { rowViews[row].onClick?(true) } }
    func close() { hide() }
    /// As if you clicked into another app: the list stops being the window you type in.
    func clickAway() {
        panel.resignKey()
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
    }
    /// As if you clicked back on the list.
    func clickBack() {
        panel.makeKeyAndOrderFront(nil)
        windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: panel))
    }

    // MARK: Layout

    private func buildPanel() {
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.blendingMode = .behindWindow
        panel.contentView = background

        header.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        info.textColor = .secondaryLabelColor
        info.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        info.lineBreakMode = .byTruncatingTail
        let top = NSStackView(views: [header, info])
        top.orientation = .horizontal
        top.alignment = .firstBaseline
        top.spacing = 10

        rowsStack.orientation = .vertical
        rowsStack.spacing = 0
        rowsStack.alignment = .leading
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = rowsStack
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scrollHeight = scroll.heightAnchor.constraint(equalToConstant: Self.rowHeight * 3)
        NSLayoutConstraint.activate([
            scrollHeight,
            rowsStack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            rowsStack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        ])

        let d1 = NSBox(); d1.boxType = .separator
        let d2 = NSBox(); d2.boxType = .separator

        calendarLabel.textColor = .secondaryLabelColor
        message.textColor = .systemRed
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .tertiaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        guessReview.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        guessReview.textColor = .labelColor
        guessReview.lineBreakMode = .byTruncatingTail
        guessReview.isHidden = true
        detailsButton.bezelStyle = .inline
        detailsButton.controlSize = .small
        detailsButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detailsButton.refusesFirstResponder = true
        detailsButton.target = self
        detailsButton.action = #selector(toggleDetails)
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let status = NSStackView(views: [calendarLabel, message, spacer, detailsButton])
        status.orientation = .horizontal
        hint.lineBreakMode = .byTruncatingTail
        let footer = NSStackView(views: [status, guessReview, hint])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 4

        pickerView.onPick = { [weak self] choice in
            guard let self else { return }
            self.list.setCalendar(choice.destination)
            self.closePicker()
        }
        pickerView.onClose = { [weak self] in self?.closePicker() }
        questionsStack.orientation = .vertical
        questionsStack.alignment = .leading
        questionsStack.spacing = 6
        questionsStack.isHidden = true
        let stack = NSStackView(views: [top, questionsStack, d1, scroll, pickerView, d2, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            background.widthAnchor.constraint(equalToConstant: 640),
            top.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            d1.widthAnchor.constraint(equalTo: top.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: top.widthAnchor),
            rowsStack.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            d2.widthAnchor.constraint(equalTo: top.widthAnchor),
            footer.widthAnchor.constraint(equalTo: top.widthAnchor),
            pickerView.widthAnchor.constraint(equalTo: top.widthAnchor),
            questionsStack.widthAnchor.constraint(equalTo: top.widthAnchor),
        ])
    }
}

/// One page question: "⚠ This page counts weeks. Week 1 starts: [Tue Jan 5 2027]" with "3 rows wait for it" under it;
/// once answered, one quiet line: "✓ Week 1: Mon Jan 4 – Sun Jan 10 · ⇧Tab to change".
final class QuestionView: NSView {
    let prompt = NSTextField(labelWithString: "")
    let field = NSTextField(string: "")
    let detail = NSTextField(labelWithString: "")
    var onClick: (() -> Void)?
    private(set) var answeredShown = false
    private(set) var summary = ""

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        prompt.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
        field.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.textColor = .secondaryLabelColor
        let line = NSStackView(views: [prompt, field])
        line.orientation = .horizontal
        line.spacing = 8
        line.alignment = .firstBaseline
        let stack = NSStackView(views: [line, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            field.widthAnchor.constraint(equalToConstant: 190),
        ])
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func clicked() { onClick?() }

    func show(_ q: Checklist.Question, waiting: Int, focused: Bool) {
        let folded = q.answered && !focused
        answeredShown = folded
        field.isHidden = folded
        if field.stringValue != q.text, field.currentEditor() == nil || !focused { field.stringValue = q.text }
        field.placeholderString = q.kind == .year ? "e.g. 2027" : "e.g. Mon Jan 4"
        detail.isHidden = folded
        if folded {
            prompt.stringValue = "✓ \(q.summary)"
            prompt.textColor = .secondaryLabelColor
            layer?.backgroundColor = nil
        } else {
            prompt.stringValue = "⚠ \(q.prompt)"
            prompt.textColor = .labelColor
            let rows = waiting == 1 ? "1 row waits" : "\(waiting) rows wait"
            let suggestion = q.kind == .from ? "today" : "suggested from the page"
            detail.stringValue = q.problem ?? (q.answered ? "Change it and press ⏎ to move those rows"
                : q.text.isEmpty ? "\(rows) for this · type a date, then ⏎" : "\(rows) for this · \(suggestion): check it, then ⏎")
            detail.textColor = q.problem == nil ? .secondaryLabelColor : .systemRed
            layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(focused ? 0.16 : 0.09).cgColor
        }
        let change = NSAttributedString(string: "   ⇧Tab or click to change", attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.tertiaryLabelColor])
        if folded {
            let line = NSMutableAttributedString(string: prompt.stringValue, attributes: [.font: prompt.font!, .foregroundColor: NSColor.secondaryLabelColor])
            line.append(change)
            prompt.attributedStringValue = line
        }
        summary = folded ? "✓ \(q.summary)" : "\(prompt.stringValue) [\(q.text)] · \(detail.stringValue)"
    }
}

/// Rows read top to bottom inside the scroll view.
final class FlippedStack: NSStackView {
    override var isFlipped: Bool { true }
}

/// One checklist row: tick box · date and time · title · tag ("past", "already added", "editing"),
/// and, while editing, a box under it for what's typed.
final class RowView: NSView, NSGestureRecognizerDelegate {
    let box = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let when = NSTextField(labelWithString: "")
    let title = NSTextField(labelWithString: "")
    let tagLabel = NSTextField(labelWithString: "")
    /// "Repeats: Tue, Thu · from Thu Dec 3 (guess) · until Tue Feb 9 (guess)", under a repeating row.
    let repeatsLabel = NSTextField(labelWithString: "")
    /// "Show details": "Where: Pine Hall 120 · Guesses: date · Calendar: ● Classes", under the row (and its Repeats line).
    let detailsLabel = NSTextField(labelWithString: "")
    private var detailsTop: NSLayoutConstraint!
    let editBox = NSTextField(string: "")
    var onToggle: (() -> Void)?
    /// A click on the row; true when it landed on the title.
    var onClick: ((Bool) -> Void)?
    var onDoubleClickTitle: (() -> Void)?
    private var height: NSLayoutConstraint!
    static let boxHeight: CGFloat = 30
    static let repeatsHeight: CGFloat = 20
    static let detailsHeight: CGFloat = 20
    private var editTop: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        box.target = self
        box.action = #selector(toggled)
        box.refusesFirstResponder = true
        when.lineBreakMode = .byTruncatingTail
        title.lineBreakMode = .byTruncatingTail
        tagLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        tagLabel.alignment = .right
        editBox.placeholderString = "fri 3pm · in Royce 190 · a new title"
        editBox.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
        editBox.cell?.isScrollable = true
        editBox.cell?.wraps = false
        editBox.isHidden = true
        editBox.translatesAutoresizingMaskIntoConstraints = false
        let row = NSStackView(views: [box, when, title, tagLabel])
        row.orientation = .horizontal
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        repeatsLabel.lineBreakMode = .byTruncatingTail
        // A long Repeats line is cut short; it never pushes the row's date and title aside.
        repeatsLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        repeatsLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        editBox.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        editBox.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        repeatsLabel.isHidden = true
        repeatsLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        addSubview(repeatsLabel)
        addSubview(detailsLabel)
        addSubview(editBox)
        detailsLabel.isHidden = true
        detailsLabel.lineBreakMode = .byTruncatingTail
        detailsLabel.translatesAutoresizingMaskIntoConstraints = false
        detailsLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        detailsLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        detailsTop = detailsLabel.topAnchor.constraint(equalTo: row.bottomAnchor, constant: -6)
        editTop = editBox.topAnchor.constraint(equalTo: row.bottomAnchor)
        height = heightAnchor.constraint(equalToConstant: ChecklistController.rowHeight)
        NSLayoutConstraint.activate([
            height,
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.heightAnchor.constraint(equalToConstant: ChecklistController.rowHeight),
            when.widthAnchor.constraint(equalToConstant: 220),
            tagLabel.widthAnchor.constraint(equalToConstant: 96),
            editBox.leadingAnchor.constraint(equalTo: when.leadingAnchor),
            editBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            editTop,
            repeatsLabel.leadingAnchor.constraint(equalTo: when.leadingAnchor),
            repeatsLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            repeatsLabel.topAnchor.constraint(equalTo: row.bottomAnchor, constant: -6),
            detailsTop,
            detailsLabel.leadingAnchor.constraint(equalTo: when.leadingAnchor),
            detailsLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        // The title takes the spare width, so the date column sits right after the tick box on every row.
        row.distribution = .fill
        title.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        let double = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked(_:)))
        double.numberOfClicksRequired = 2
        for g in [click, double] {
            g.delegate = self
            addGestureRecognizer(g)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Clicks in the edit box go to the box (placing the text cursor), not to the row.
    func gestureRecognizer(_ g: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        editBox.isHidden || !editBox.frame.contains(convert(event.locationInWindow, from: nil))
    }

    @objc private func toggled() { onToggle?() }
    private func onBox(_ p: NSPoint) -> Bool { box.frame.insetBy(dx: -6, dy: -6).contains(convert(p, to: box.superview)) }
    private func onTitle(_ p: NSPoint) -> Bool { title.frame.contains(convert(p, to: title.superview)) }
    /// The row's click handler gets the click before the tick box does, so a click on the box toggles it here.
    @objc private func clicked(_ g: NSClickGestureRecognizer) {
        let p = g.location(in: self)
        if onBox(p) { onToggle?() } else { onClick?(onTitle(p)) }
    }
    @objc private func doubleClicked(_ g: NSClickGestureRecognizer) {
        let p = g.location(in: self)
        if onBox(p) {
            onToggle?()  // a quick second click on the box toggles it back
        } else if onTitle(p) {
            onDoubleClickTitle?()
        } else {
            onClick?(false)
        }
    }

    private(set) var summary = ""

    func show(_ row: Checklist.Row, isCursor: Bool, isEditing: Bool, calendar: CalendarChoice? = nil,
              details: (lines: [String], calendar: CalendarChoice?)? = nil, isGuessReview: Bool = false) {
        let d = row.draft
        let size = NSFont.systemFontSize + 1
        let italic = NSFontManager.shared.convert(.systemFont(ofSize: size), toHaveTrait: .italicFontMask)
        box.state = row.ticked ? .on : .off
        box.alphaValue = row.isWaiting ? 0.35 : 1
        when.stringValue = d.pending.map { "? " + $0.label } ?? WhenFormatter.string(for: d.when)
        if d.pending == nil, let written = d.writtenTime { when.stringValue += " (\(written))" }  // "8:59 PM (11:59 PM ET)"
        if d.repeats != nil, d.isAllDay {
            // "Lectures meet Mon/Wed/Fri": no time was given, so the row says so (and starts unticked).
            when.stringValue = when.stringValue.replacingOccurrences(of: ", all day", with: ", no time")
        }
        if isGuessReview { when.stringValue = "▸ " + when.stringValue }
        when.font = d.dateConfidence == .guess || (d.repeats != nil && d.isAllDay) ? italic : .systemFont(ofSize: size)
        title.stringValue = d.location.isEmpty ? d.title : "\(d.title) · \(d.location)"
        title.placeholderString = "No title"
        title.font = d.titleConfidence == .guess && !isEditing ? italic : .systemFont(ofSize: size)

        editBox.isHidden = !isEditing
        let small = NSFont.systemFontSize - 1
        if let r = d.repeats {
            let line = NSMutableAttributedString(string: "Repeats: ", attributes: [.font: NSFont.systemFont(ofSize: small), .foregroundColor: NSColor.secondaryLabelColor])
            if d.pending != nil {
                // Waiting for "Classes start": only the days; its first and last day aren't known yet.
                line.append(NSAttributedString(string: r.pieces(first: nil)[0].text, attributes: [.font: NSFont.systemFont(ofSize: small), .foregroundColor: NSColor.labelColor]))
            } else {
                line.append(QuickAddController.repeatsLine(r, first: d.start, now: Date(), size: small))
            }
            repeatsLabel.attributedStringValue = line
        }
        repeatsLabel.isHidden = d.repeats == nil
        if let details {
            let line = NSMutableAttributedString(string: details.lines.joined(separator: " · "),
                                                 attributes: [.font: NSFont.systemFont(ofSize: small), .foregroundColor: NSColor.labelColor])
            if let c = details.calendar {
                line.append(NSAttributedString(string: " · Calendar: ", attributes: [.font: NSFont.systemFont(ofSize: small), .foregroundColor: NSColor.labelColor]))
                line.append(CalendarPickerView.line(c, size: small))
            }
            detailsLabel.attributedStringValue = line
        }
        detailsLabel.isHidden = details == nil
        detailsTop.constant = (d.repeats == nil ? 0 : Self.repeatsHeight) - 6
        let extra = (d.repeats == nil ? 0 : Self.repeatsHeight) + (details == nil ? 0 : Self.detailsHeight)
        editTop.constant = extra
        height.constant = ChecklistController.rowHeight + extra + (isEditing ? Self.boxHeight : 0)

        let dim = (row.isPast || row.alreadyAdded) && !isEditing
        when.textColor = row.isWaiting ? .systemOrange : dim ? .tertiaryLabelColor : .labelColor
        title.textColor = dim ? .secondaryLabelColor : .labelColor
        if let calendar {
            // A row going to its own calendar (chosen with ⌘E) says which, after the title: "Final exam  ● Personal".
            let line = NSMutableAttributedString(string: title.stringValue, attributes: [.font: title.font!, .foregroundColor: title.textColor ?? NSColor.labelColor])
            line.append(NSAttributedString(string: "  "))
            line.append(CalendarPickerView.line(calendar, size: NSFont.systemFontSize - 1, color: .secondaryLabelColor))
            title.attributedStringValue = line
        }
        if isEditing {
            tagLabel.stringValue = "editing"
            tagLabel.textColor = .controlAccentColor
        } else if row.isWaiting {
            tagLabel.stringValue = "waiting"
            tagLabel.textColor = .systemOrange
        } else if row.alreadyAdded {
            tagLabel.stringValue = "already added"
            tagLabel.textColor = .secondaryLabelColor
        } else if row.isPast {
            tagLabel.stringValue = "past"
            tagLabel.textColor = .secondaryLabelColor
        } else {
            tagLabel.stringValue = ""
        }
        layer?.backgroundColor = isCursor ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.22).cgColor : nil
        summary = "\(row.ticked ? "☑" : "☐") \(when.stringValue) · \(title.stringValue)\(tagLabel.stringValue.isEmpty ? "" : " · " + tagLabel.stringValue)"
            + (repeatsLabel.isHidden ? "" : " · " + repeatsLabel.stringValue)
            + (detailsLabel.isHidden ? "" : " · " + detailsLabel.stringValue)
    }
}
