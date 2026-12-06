import AppKit
import SpeedateCore

/// A floating panel that takes keyboard focus without pulling other apps out of the foreground.
final class QuickAddPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onCommandK: (() -> Bool)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 40, event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           onCommandK?() == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// The Spotlight-style quick-add box: type an event, see the parsed fields live, Enter to add.
@MainActor
final class QuickAddController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private enum Field { case title, when, location }

    private let parser: QuickAddParser
    /// The event, the top box's text, and the calendar chosen in the popup.
    private let onSubmit: (EventDraft, String, Destination?) -> Void

    private let panel: QuickAddPanel
    private let query = NSTextField()
    private let titleField = NSTextField()
    private let whenField = NSTextField()
    private let locationField = NSTextField()
    private let calendarLabel = NSTextField(labelWithString: "")
    /// "Mon, Wed, Fri · until Wed Feb 10": shown only for a repeating event; italic when the end is a guess.
    private let repeatsLabel = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: QuickAddController.normalHint)
    private let message = NSTextField(labelWithString: "")
    /// For captures: "Read as of Sat Nov 28, 9:41 PM · 2 more dates found".
    private let info = NSTextField(labelWithString: "")
    /// A capture's notes (the captured text) stay as they are even if you type in the top box.
    private var keepNotes = false

    // "/move" and "/delete": a list in place of the fields while a command is typed.
    /// Set by the app; nil means no commands (e.g. in tests of other parts).
    var slash: SlashSession? {
        didSet { slash?.onChange = { [weak self] in self?.renderCommand() } }
    }
    /// A confirmed command (the popup is already gone).
    var onCommand: ((SlashRequest) -> Void)?
    /// The popup closed while a command was typed: the search results are forgotten.
    var onCommandClosed: (() -> Void)?
    private var grid: NSGridView!
    private let commandStack = NSStackView()
    private let commandRows: [NSTextField] = (0..<7).map { _ in NSTextField(labelWithString: "") }
    private let commandMessage = NSTextField(labelWithString: "")
    private var inCommandMode = false
    private var refreshTimer: Timer?
    private static let normalHint = "Tab to edit · Esc to cancel · ⏎ to add"

    private var draft = EventDraft()
    /// Fields the user has typed into; live parsing no longer overwrites them.
    private var edited: Set<Field> = []
    private var shownAt: CFAbsoluteTime = 0

    // The calendar (⌘K): set by the app.
    /// The calendar events go to unless you pick another (the last one used).
    var defaultCalendar: () -> Destination? = { nil }
    /// Your calendars, for the picker.
    var calendarChoices: () -> [CalendarChoice] = { [] }
    /// Fetches the list again (in the background, each time the popup opens).
    var refreshCalendars: (() async -> Void)?
    var calendarColor: (Destination?) -> String? = { _ in nil }
    /// Where Enter will save this event.
    private(set) var chosenCalendar: Destination?
    private let pickerView = CalendarPickerView()

    init(parser: QuickAddParser, calendarName: String, onSubmit: @escaping (EventDraft, String, Destination?) -> Void) {
        self.parser = parser
        self.onSubmit = onSubmit
        panel = QuickAddPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 10),
                              styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init()
        calendarLabel.stringValue = calendarName
        buildPanel()
    }

    // MARK: Showing and hiding

    /// Where Enter will save, shown in the Calendar row.
    func setCalendarName(_ name: String) {
        if !panel.isVisible { chosenCalendar = defaultCalendar() }
        renderCalendar(fallback: name)
    }

    /// "● Classes  ⌘K", the dot in the calendar's colour.
    private func renderCalendar(fallback: String? = nil) {
        guard let d = chosenCalendar else { calendarLabel.stringValue = fallback ?? calendarLabel.stringValue; return }
        let size = NSFont.systemFontSize + 1
        let line = NSMutableAttributedString(attributedString: CalendarPickerView.line(CalendarChoice(destination: d, colorHex: calendarColor(d)), size: size))  // full strength: grey vanishes on the dark background
        line.append(NSAttributedString(string: "  \(d.provider == .google ? "Google" : "Apple Calendar")  ⌘K",
                                       attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.tertiaryLabelColor]))
        calendarLabel.attributedStringValue = line
    }

    // MARK: ⌘K: the calendar

    private func openPicker() -> Bool {
        guard panel.isVisible, !inCommandMode else { return false }
        if !pickerView.isHidden { closePicker(); return true }  // ⌘K again closes it
        keepingTop { pickerView.open(choices: calendarChoices(), current: chosenCalendar) }
        hint.stringValue = editDone != nil ? "Choose this event's calendar (the list's other rows keep theirs)" : "Choose the calendar for this event"
        return true
    }

    private func closePicker() {
        guard !pickerView.isHidden else { return }
        keepingTop { pickerView.close() }
        hint.stringValue = Self.normalHint
        panel.makeFirstResponder(query)
        query.currentEditor()?.selectedRange = NSRange(location: (query.stringValue as NSString).length, length: 0)
    }

    private func keepingTop(_ change: () -> Void) {
        let top = panel.frame.maxY
        change()
        panel.layoutIfNeeded()
        if let content = panel.contentView { panel.setContentSize(content.fittingSize) }
        if panel.isVisible { panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: top - panel.frame.height)) }
    }

    private func refreshCalendarList() {
        guard let refreshCalendars else { return }
        Task { [weak self] in
            await refreshCalendars()
            guard let self else { return }
            self.pickerView.update(choices: self.calendarChoices())
            self.renderCalendar()
        }
    }

    /// Self-check and demo.
    var pickerIsOpen: Bool { !pickerView.isHidden }
    var picker: CalendarPickerView { pickerView }
    func pressCommandK() { _ = openPicker() }
    var shownCalendar: String { calendarLabel.stringValue }

    func show(prefill: String? = nil, draft restored: EventDraft? = nil, calendar: Destination? = nil) {
        if !fillingCapture {
            onOpenedByHand?()  // ⇧⌘D while a capture is being read: quick-add takes over; the capture's result isn't shown
        }
        if let done = editDone {  // reopened for something else: the checklist row edit is dropped with the list
            editDone = nil
            done(nil, nil, true)
        }
        shownAt = CFAbsoluteTimeGetCurrent()
        pickerView.close()
        hint.stringValue = Self.normalHint
        chosenCalendar = calendar ?? defaultCalendar()
        renderCalendar()
        refreshCalendarList()
        query.stringValue = prefill ?? ""
        edited = []
        message.stringValue = ""
        needsTime = false
        info.stringValue = ""
        // Captured text is never replaced, also when a captured event is reopened with Edit.
        keepNotes = restored?.notes.contains(CaptureExtractor.capturedMarker) ?? false
        if let restored {
            draft = restored
            edited = [.title, .when, .location]
            render(force: true)
        } else {
            reparse()
        }

        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let visible = placementBounds ?? screen?.visibleFrame {
            panel.layoutIfNeeded()
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + visible.height * 0.68 - size.height / 2))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(query)
        query.currentEditor()?.selectedRange = NSRange(location: query.stringValue.utf16.count, length: 0)

        DispatchQueue.main.async { [shownAt] in
            log.debug("Quick-add visible in \(Int((CFAbsoluteTimeGetCurrent() - shownAt) * 1000)) ms")
        }
    }

    /// "Now" for reading typed dates (the demo fixes it; otherwise the real clock).
    var clock: () -> Date = Date.init
    /// The demo's stage stands in for the screen when placing the popup (nil: the screen, as always).
    var placementBounds: NSRect?
    /// Where it is on screen (the demo checks it's inside the recording).
    var panelFrame: NSRect { panel.frame }

    /// Demo and self-check: types one character into the top box, through its text editor, as a key press would.
    func typeInTopBoxKey(_ character: String) {
        panel.makeFirstResponder(query)
        guard let editor = query.currentEditor() else { return }
        editor.selectedRange = NSRange(location: (query.stringValue as NSString).length, length: 0)
        editor.insertText(character)
    }
    /// Demo: a real Enter key press sent through the popup's window.
    func pressEnter() {
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                    isARepeat: false, keyCode: 36) {
            panel.sendEvent(e)
        }
    }

    /// Called when the popup closes without saving (Esc, or clicking elsewhere).
    var onCancel: (() -> Void)?

    /// The capture's own result is filling the popup (not a different use of it, like ⇧⌘D).
    private var fillingCapture = false
    /// Quick-add opened for something other than a capture's result.
    var onOpenedByHand: (() -> Void)?
    private var submitting = false
    /// Set while a checklist row is open here (⌘E): Enter hands the edited event back (nil = Esc), nothing is saved.
    private var editDone: ((EventDraft?, Destination?, _ clickedAway: Bool) -> Void)?
    private var clickedAway = false

    /// Opens a checklist row for editing. Enter returns the edited event to the list; Esc returns nil.
    /// `calendar`: where the row goes now; picking another (⌘K) gives the row its own.
    func showForEditing(_ row: EventDraft, calendar: Destination?, summary: String, near point: NSPoint,
                        done: @escaping (EventDraft?, Destination?, _ clickedAway: Bool) -> Void) {
        showCaptured(row, summary: summary, info: "Editing one event from the list · ⏎ back to the list · Esc to discard changes", near: point,
                     calendar: calendar)
        editDone = done
        editingOriginal = row
        editingCalendar = calendar
        needsTime = false  // a checklist row goes back to the list; its row stays unticked until you tick it
        message.stringValue = ""
        panel.makeFirstResponder(titleField)
    }

    /// A captured event: the fields filled from the screenshot, placed next to `point` (screen coordinates),
    /// with the cursor in the first field that needs checking (a guess or an empty one).
    func showCaptured(_ captured: EventDraft, summary: String, info infoText: String, near point: NSPoint, calendar: Destination? = nil) {
        fillingCapture = true
        show(prefill: summary, draft: captured, calendar: calendar)
        fillingCapture = false
        keepNotes = true
        info.stringValue = infoText

        // Next to where the selection ended, kept on screen.
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = panel.frame.size
            var origin = NSPoint(x: point.x + 16, y: point.y - size.height - 16)
            if origin.y < visible.minY + 8 { origin.y = point.y + 16 }  // no room below: go above
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
            panel.setFrameOrigin(origin)
        }
        let fields: [(NSTextField, Confidence)] = [(titleField, draft.titleConfidence),
                                                  (whenField, draft.dateConfidence),
                                                  (locationField, draft.locationConfidence)]
        // No date found: straight to When. Otherwise the first field that needs checking.
        if draft.start == nil {
            panel.makeFirstResponder(whenField)
        } else if let target = fields.first(where: { $0.1 != .confident })?.0 {
            panel.makeFirstResponder(target)
        }
        // A captured schedule with days but no time ("Lectures meet Mon/Wed/Fri"): the time is left for you to type,
        // and Enter waits for it (or "all day"), like the unticked no-time rows in the checklist.
        needsTime = captured.repeats != nil && captured.isAllDay
        if needsTime, let start = captured.start {
            whenField.stringValue = WhenFormatter.string(for: When(start: start, end: start, isAllDay: true, isDeadline: false, confidence: .guess))
                .replacingOccurrences(of: ", all day", with: ", ")
            whenField.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
            message.stringValue = Self.noTimeMessage
            panel.makeFirstResponder(whenField)
            if let editor = whenField.currentEditor() {
                editor.selectedRange = NSRange(location: (whenField.stringValue as NSString).length, length: 0)
            }
        }
    }
    static let noTimeMessage = "No time: type one (or “all day”)"
    /// A captured no-time schedule is waiting for a time.
    private(set) var needsTime = false

    /// What the self-check reads back.
    var shownTitle: String { titleField.stringValue }
    var shownWhen: String { whenField.stringValue }
    var shownLocation: String { locationField.stringValue }
    var shownInfo: String { info.stringValue }
    var isShown: Bool { panel.isVisible }
    var shownNotes: String { draft.notes }
    /// Which field has the cursor ("Title", "When", "Location" or "Top").
    var focusedField: String {
        let editor = panel.firstResponder as? NSText
        let field = (editor?.delegate as? NSTextField) ?? (panel.firstResponder as? NSTextField)
        switch field {
        case titleField: return "Title"
        case whenField: return "When"
        case locationField: return "Location"
        default: return "Top"
        }
    }
    /// Self-check: as if you typed this in the top box.
    func typeInTopBox(_ text: String) {
        query.stringValue = text
        if !handleSlash() { reparse() }
    }
    /// Self-check: a real key press sent through the popup's window (↑ 126, ↓ 125, Enter 36, Tab 48, Esc 53).
    func pressKey(_ keyCode: UInt16, _ characters: String) {
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: panel.windowNumber, context: nil, characters: characters,
                                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) {
            panel.sendEvent(e)
        }
    }
    /// Self-check: the command list's lines and the line under it.
    var shownCommandLines: [String] { commandStack.isHidden ? [] : commandRows.filter { !$0.isHidden }.map(\.stringValue) }
    var shownCommandMessage: String { commandMessage.isHidden ? "" : commandMessage.stringValue }
    var shownHint: String { hint.stringValue }
    var shownQuery: String { query.stringValue }
    /// Self-check: the Repeats line as shown, nil when its row is hidden.
    var shownRepeats: String? { grid.row(at: 2).isHidden ? nil : repeatsLabel.attributedStringValue.string }
    func close() { hide() }
    /// Self-check: the message line, and typing in the When field.
    var shownMessage: String { message.stringValue }
    func typeInWhen(_ text: String) {
        whenField.stringValue = text
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: whenField))
    }
    /// Self-check: as if you typed this in the Title field.
    func typeInTitle(_ text: String) {
        titleField.stringValue = text
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: titleField))
    }

    /// Demo input through the focused native field editor.
    func selectEditingFieldText() { (panel.firstResponder as? NSText)?.selectAll(nil) }
    func typeInEditingField(_ text: String) {
        guard let editor = panel.firstResponder as? NSTextView else { return }
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    /// A checklist row is open here (⌘E).
    var isEditingRow: Bool { panel.isVisible && editDone != nil }
    /// Something was changed in the open row (a field or the top box).
    var rowHasEdits: Bool {
        guard isEditingRow, let original = editingOriginal else { return false }
        return draft.title != original.title || draft.location != original.location
            || draft.start != original.start || draft.end != original.end
            || draft.isAllDay != original.isAllDay || draft.isDeadline != original.isDeadline
            || chosenCalendar != editingCalendar
    }
    private var editingOriginal: EventDraft?
    private var editingCalendar: Destination?

    /// Hands the open row back to the list as if Enter were pressed (Esc if it can't be saved as it stands).
    func returnRowToList() {
        guard isEditingRow else { return }
        if draft.canSave { submit() } else { hide() }
    }

    private func hide() {
        let wasVisible = panel.isVisible
        pickerView.close()
        panel.orderOut(nil)
        if let slash {  // whatever a "/" search found is forgotten whenever the popup closes
            slash.reset()
            setCommandMode(false)
            onCommandClosed?()
        }
        if wasVisible && !submitting {
            if let done = editDone {
                editDone = nil
                done(nil, nil, clickedAway)
            } else {
                onCancel?()
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking elsewhere cancels, like Spotlight. Nothing is added.
        clickedAway = true
        hide()
        clickedAway = false
    }

    // MARK: Parsing and display

    private func reparse() {
        let parsed = parser.parse(query.stringValue, now: clock())
        if !edited.contains(.title) {
            draft.title = parsed.title
            draft.titleConfidence = parsed.titleConfidence
        }
        if !edited.contains(.when) {
            draft.apply(parsed.when)
        }
        if !edited.contains(.location) {
            draft.location = parsed.location
            draft.locationConfidence = parsed.locationConfidence
        }
        draft.repeats = parsed.repeats
        if !keepNotes { draft.notes = parsed.notes }
        render(force: false)
    }

    private func render(force: Bool) {
        if force || !edited.contains(.title) {
            show(draft.title, confidence: draft.titleConfidence, in: titleField)
        }
        if force || !edited.contains(.when) {
            show(WhenFormatter.string(for: draft.when), confidence: draft.dateConfidence, in: whenField)
        }
        if force || !edited.contains(.location) {
            show(draft.location, confidence: draft.locationConfidence, in: locationField)
        }
        showRepeats()
    }

    private func showRepeats() {
        let row = grid.row(at: 2)
        guard let r = draft.repeats else {
            if !row.isHidden { row.isHidden = true; fitKeepingTop() }
            return
        }
        repeatsLabel.attributedStringValue = Self.repeatsLine(r, first: draft.start, now: clock())
        if row.isHidden { row.isHidden = false; fitKeepingTop() }
    }

    /// "Mon, Wed, Fri · until Wed Feb 10", "every Friday · no end date";
    /// captured: "Tue, Thu · from Thu Dec 3 (guess) · until Tue Feb 9 (guess)".
    static func repeatsText(_ r: Repeat, first: Date? = nil, now: Date) -> String {
        r.pieces(first: first, now: now).map(\.text).joined(separator: " · ")
    }
    /// The same, with guessed parts in italics.
    static func repeatsLine(_ r: Repeat, first: Date?, now: Date, size: CGFloat = NSFont.systemFontSize + 1) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let italic = NSFontManager.shared.convert(.systemFont(ofSize: size), toHaveTrait: .italicFontMask)
        // Typed (quick-add): the whole line is italic when the end is a guess, as before; captured: each guessed part.
        let typedGuess = r.startConfidence == nil && r.until != nil && r.endConfidence == .guess
        for (i, var piece) in r.pieces(first: first, now: now).enumerated() {
            if typedGuess { piece.isGuess = true }
            if i > 0 { out.append(NSAttributedString(string: " · ", attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor])) }
            out.append(NSAttributedString(string: piece.text, attributes: [.font: piece.isGuess ? italic : .systemFont(ofSize: size), .foregroundColor: NSColor.labelColor]))
        }
        return out
    }

    /// Confident = normal text, guess = italic (and selected when you Tab to it), unknown = empty with a placeholder.
    private func show(_ text: String, confidence: Confidence, in field: NSTextField) {
        field.stringValue = text
        let size = NSFont.systemFontSize + 1
        field.font = confidence == .guess
            ? NSFontManager.shared.convert(.systemFont(ofSize: size), toHaveTrait: .italicFontMask)
            : .systemFont(ofSize: size)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        message.stringValue = ""
        switch field {
        case query:
            if !handleSlash() { reparse() }
        case titleField:
            edited.insert(.title)
            draft.title = titleField.stringValue
            draft.titleConfidence = draft.title.isEmpty ? .unknown : .confident
        case whenField:
            edited.insert(.when)
            draft.apply(parser.parseWhen(whenField.stringValue, now: clock()))
            if needsTime, draft.start != nil,
               !draft.isAllDay || whenField.stringValue.range(of: #"(?i)\ball[\s-]*day\b"#, options: .regularExpression) != nil {
                needsTime = false
                message.stringValue = ""
            }
        case locationField:
            edited.insert(.location)
            draft.location = locationField.stringValue
            draft.locationConfidence = draft.location.isEmpty ? .unknown : .confident
        default:
            break
        }
    }

    // MARK: Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if inCommandMode, control === query, let slash {
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                slash.up(); renderCommand(); return true
            case #selector(NSResponder.moveDown(_:)):
                slash.down(); renderCommand(); return true
            case #selector(NSResponder.insertNewline(_:)):
                run(slash.enter()); return true
            case #selector(NSResponder.insertTab(_:)):
                run(slash.tab()); return true
            case #selector(NSResponder.cancelOperation(_:)):
                hide(); return true
            default:
                return false
            }
        }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            submit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide()
            return true
        case #selector(NSResponder.insertTab(_:)) where control === locationField:
            return openPicker()  // Tab from Location: the calendar
        case #selector(NSResponder.insertTab(_:)) where control === query:
            // From the typing box, jump to the first field that needs checking: a guess or an empty one.
            let fields: [(NSTextField, Confidence)] = [(titleField, draft.titleConfidence),
                                                      (whenField, draft.dateConfidence),
                                                      (locationField, draft.locationConfidence)]
            let target = fields.first { $0.1 != .confident }?.0 ?? titleField
            panel.makeFirstResponder(target)  // selects all its text, so typing replaces a guess
            return true
        default:
            return false
        }
    }

    private func submit() {
        if needsTime {
            message.stringValue = Self.noTimeMessage
            panel.makeFirstResponder(whenField)
            return
        }
        guard draft.canSave else {
            message.stringValue = edited.contains(.when) && !whenField.stringValue.isEmpty
                ? "Couldn't read that date. Try “fri 3pm” or “Dec 4”."
                : "Add a date to save, e.g. “fri 3pm”."
            panel.makeFirstResponder(edited.contains(.when) ? whenField : query)
            return
        }
        let text = query.stringValue
        submitting = true
        hide()
        submitting = false
        if let done = editDone {
            editDone = nil
            done(draft, chosenCalendar, false)  // back to the checklist; nothing is saved yet
            return
        }
        onSubmit(draft, text, chosenCalendar)  // saving happens in the background; the box is already gone
    }

    // MARK: "/move" and "/delete"

    /// Hands the top box to the command session when it starts with "/". Returns true while a command is shown.
    private func handleSlash() -> Bool {
        guard let slash, editDone == nil, !keepNotes else { return false }
        slash.textChanged(query.stringValue)
        let active = slash.state != .inactive
        setCommandMode(active)
        if active { renderCommand() }
        return active
    }

    private func run(_ action: SlashSession.Action?) {
        switch action {
        case .setText(let text)?:
            query.stringValue = text
            query.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            slash?.textChanged(text)
            renderCommand()
        case .perform(let request)?:
            submitting = true
            hide()
            submitting = false
            onCommand?(request)
        case nil:
            renderCommand()  // e.g. "Type the new day or time…"
        }
    }

    private func setCommandMode(_ on: Bool) {
        guard on != inCommandMode else { return }
        inCommandMode = on
        grid.isHidden = on
        commandStack.isHidden = !on
        message.stringValue = ""
        if on {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.slash?.refreshIfStale() }
        } else {
            refreshTimer?.invalidate()
            refreshTimer = nil
            hint.stringValue = Self.normalHint
        }
        fitKeepingTop()
    }

    /// The popup grows or shrinks downward, its top edge staying put.
    private func fitKeepingTop() {
        guard panel.isVisible else { panel.layoutIfNeeded(); return }
        let top = panel.frame.maxY
        panel.layoutIfNeeded()
        let size = panel.contentView?.fittingSize ?? panel.frame.size
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - size.height, width: panel.frame.width, height: size.height), display: true)
    }

    private func renderCommand() {
        guard inCommandMode, let slash else { return }
        var lines: [NSAttributedString] = []
        var selected: Int?
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize + 1)]
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize + 1, weight: .semibold)]
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize + 1), .foregroundColor: NSColor.secondaryLabelColor]
        let warn: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize + 1), .foregroundColor: NSColor.systemOrange]
        func line(_ parts: [(String, [NSAttributedString.Key: Any])]) -> NSAttributedString {
            let s = NSMutableAttributedString()
            for (text, attrs) in parts { s.append(NSAttributedString(string: text, attributes: attrs)) }
            return s
        }
        let now = clock()
        switch slash.state {
        case .inactive:
            break
        case .commands(let options, let index, _):
            lines = options.map { line([($0.label, bold), ("    " + $0.command.summary, dim)]) }
            selected = options.isEmpty ? nil : index
            hint.stringValue = "↑↓ choose · ⏎ or Tab to pick · Esc to cancel"
        case .searching:
            lines = [line([("Searching…", dim)])]
            hint.stringValue = "Esc to cancel"
        case .results(_, let events, let index, _):
            lines = events.map { e in
                line([(e.title, base), ("    " + e.whenText(now: now), dim), ("    " + e.destination.calendarName, dim)])
            }
            selected = events.isEmpty ? nil : index
            hint.stringValue = "↑↓ choose · ⏎ to pick · Esc to cancel"
        case .move(let event, _, let notes, let blocked):
            let service = event.destination.provider == .google ? "Google" : "Apple Calendar"
            lines = [line([(event.title, bold)]),
                     line([(slash.oldToNew ?? "\(event.whenText(now: now))  →  type a new day or time", base)]),
                     line([("Calendar   ", dim), ("\(service) · \(event.destination.calendarName)", base)])]
            lines += notes.map { line([($0, warn)]) }
            hint.stringValue = blocked == nil ? "⏎ to move · Esc to cancel" : "Esc to cancel"
        case .delete(let event, let notes, let blocked):
            lines = [line([(slash.confirmText ?? event.title, bold)])]
            lines += notes.map { line([($0, warn)]) }
            hint.stringValue = blocked == nil ? "⏎ to delete · Esc to cancel" : "Esc to cancel"
        }
        for (i, row) in commandRows.enumerated() {
            row.isHidden = i >= lines.count
            row.attributedStringValue = i < lines.count ? lines[i] : NSAttributedString()
            row.layer?.backgroundColor = i == selected ? NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor : nil
        }
        let note = slash.message ?? ""
        commandMessage.stringValue = note
        commandMessage.isHidden = note.isEmpty
        let isProblem: Bool
        switch slash.state {
        case .move(_, _, _, _?), .delete(_, _, _?): isProblem = true
        default: isProblem = note.hasPrefix("Couldn't") || note.hasPrefix("No command") || note.hasPrefix("Couldn't read")
        }
        commandMessage.textColor = isProblem ? .systemRed : .secondaryLabelColor
        fitKeepingTop()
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

        query.font = .systemFont(ofSize: 22)
        query.placeholderString = "Type an event, or / for commands"
        query.isBordered = false
        query.drawsBackground = false
        query.focusRingType = .none
        query.delegate = self
        query.cell?.isScrollable = true
        query.cell?.wraps = false

        let divider = NSBox()
        divider.boxType = .separator

        for (field, placeholder) in [(titleField, "No title"), (whenField, "No date yet, e.g. “fri 3pm”"), (locationField, "No location")] {
            field.placeholderString = placeholder
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .default
            field.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
            field.delegate = self
            field.cell?.isScrollable = true
            field.cell?.wraps = false
        }
        calendarLabel.textColor = .secondaryLabelColor
        calendarLabel.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
        repeatsLabel.font = .systemFont(ofSize: NSFont.systemFontSize + 1)

        func label(_ s: String) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.textColor = .secondaryLabelColor
            l.alignment = .right
            return l
        }
        grid = NSGridView(views: [
            [label("Title"), titleField],
            [label("When"), whenField],
            [label("Repeats"), repeatsLabel],
            [label("Location"), locationField],
            [label("Calendar"), calendarLabel],
        ])
        grid.row(at: 2).isHidden = true  // the Repeats row, only for repeating events
        grid.rowSpacing = 8
        grid.columnSpacing = 12
        grid.column(at: 0).width = 64

        message.textColor = .systemRed
        hint.textColor = .tertiaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        info.textColor = .secondaryLabelColor
        info.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        info.lineBreakMode = .byTruncatingTail
        let footer = NSStackView(views: [message, info, NSView(), hint])
        footer.orientation = .horizontal

        commandStack.orientation = .vertical
        commandStack.alignment = .leading
        commandStack.spacing = 6
        for row in commandRows {
            row.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
            row.lineBreakMode = .byTruncatingTail
            row.wantsLayer = true
            row.layer?.cornerRadius = 5
            commandStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: commandStack.widthAnchor).isActive = true
        }
        commandMessage.font = .systemFont(ofSize: NSFont.systemFontSize)
        commandMessage.lineBreakMode = .byWordWrapping
        commandMessage.maximumNumberOfLines = 4
        commandStack.addArrangedSubview(commandMessage)
        commandMessage.widthAnchor.constraint(equalTo: commandStack.widthAnchor).isActive = true
        commandStack.isHidden = true

        pickerView.onPick = { [weak self] choice in
            guard let self else { return }
            self.chosenCalendar = choice.destination
            self.renderCalendar()
            self.closePicker()
        }
        pickerView.onClose = { [weak self] in self?.closePicker() }
        panel.onCommandK = { [weak self] in self?.openPicker() ?? false }
        let stack = NSStackView(views: [query, divider, grid, pickerView, commandStack, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 14, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            background.widthAnchor.constraint(equalToConstant: 640),
            query.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            divider.widthAnchor.constraint(equalTo: query.widthAnchor),
            grid.widthAnchor.constraint(equalTo: query.widthAnchor),
            commandStack.widthAnchor.constraint(equalTo: query.widthAnchor),
            pickerView.widthAnchor.constraint(equalTo: query.widthAnchor),
            footer.widthAnchor.constraint(equalTo: query.widthAnchor),
        ])

        // Tab order: typing box → title → when → location → back to the typing box.
        query.nextKeyView = titleField
        titleField.nextKeyView = whenField
        whenField.nextKeyView = locationField
        locationField.nextKeyView = query
    }
}
