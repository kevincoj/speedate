import AppKit
import SpeedateCore

/// The calendar picker (⌘K), shown inside the checklist and the popup: a search box over a list of your calendars,
/// each with its colour. Typing filters, ↑/↓ move, Enter (or a click) picks, Esc closes. The keys are `CalendarPicker`.
@MainActor
final class CalendarPickerView: NSView, NSTextFieldDelegate {
    let search = NSTextField()
    private let rowsStack = NSStackView()
    private var rowLabels: [NSTextField] = []
    private let empty = NSTextField(labelWithString: "")
    private(set) var picker = CalendarPicker(choices: [], current: nil)
    var onPick: ((CalendarChoice) -> Void)?
    var onClose: (() -> Void)?
    static let visibleRows = 6

    init() {
        super.init(frame: .zero)
        search.placeholderString = "Search your calendars"
        search.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
        search.delegate = self
        search.focusRingType = .none
        search.cell?.isScrollable = true
        search.cell?.wraps = false
        search.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 2
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        for i in 0..<Self.visibleRows {
            let l = NSTextField(labelWithString: "")
            l.lineBreakMode = .byTruncatingTail
            l.wantsLayer = true
            l.layer?.cornerRadius = 5
            l.translatesAutoresizingMaskIntoConstraints = false
            l.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked(_:))))
            l.tag = i
            rowsStack.addArrangedSubview(l)
            l.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            l.heightAnchor.constraint(equalToConstant: 24).isActive = true
            rowLabels.append(l)
        }
        empty.textColor = .secondaryLabelColor
        empty.font = .systemFont(ofSize: NSFont.systemFontSize)
        rowsStack.addArrangedSubview(empty)
        let hint = NSTextField(labelWithString: "type to search · ↑↓ · ⏎ choose · Esc back")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .tertiaryLabelColor
        let stack = NSStackView(views: [search, rowsStack, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.55).cgColor
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            search.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Opens on the calendar in use, with the cursor in the search box.
    func open(choices: [CalendarChoice], current: Destination?) {
        picker = CalendarPicker(choices: choices, current: current)
        search.stringValue = ""
        isHidden = false
        render()
        window?.makeFirstResponder(search)
    }

    /// The list arrived while open.
    func update(choices: [CalendarChoice]) {
        guard !isHidden else { return }
        picker.setChoices(choices)
        render()
    }

    func close() { isHidden = true }

    /// Self-check and demo: what's listed ("▸ ● Classes" for the highlighted one).
    var shownLines: [String] { rowLabels.filter { !$0.isHidden }.map { ($0.tag == highlightedRow ? "▸ " : "  ") + $0.stringValue } }
    private var highlightedRow: Int { picker.highlighted - firstShown }
    private var firstShown: Int { max(0, min(picker.highlighted - Self.visibleRows + 1, picker.shown.count - Self.visibleRows)) }

    /// Self-check and demo: as if this was typed in the search box.
    func type(_ text: String) {
        search.stringValue = text
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
    }
    /// Self-check and demo: a key, as the search box passes it on.
    func press(_ key: CalendarPicker.Key) { act(picker.handle(key)) }

    func controlTextDidChange(_ obj: Notification) {
        picker.type(search.stringValue)
        render()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): press(.up)
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): press(.down)
        case #selector(NSResponder.insertBacktab(_:)): press(.up)
        case #selector(NSResponder.insertNewline(_:)): press(.enter)
        case #selector(NSResponder.cancelOperation(_:)): press(.escape)
        default: return false
        }
        return true
    }

    @objc private func clicked(_ g: NSClickGestureRecognizer) {
        guard let tag = g.view?.tag else { return }
        act(picker.pick(at: firstShown + tag))
    }

    private func act(_ outcome: CalendarPicker.Outcome) {
        switch outcome {
        case .none: render()
        case .pick(let choice): onPick?(choice)
        case .close: onClose?()
        }
    }

    private func render() {
        let shown = picker.shown
        let first = firstShown
        for (i, label) in rowLabels.enumerated() {
            let index = first + i
            label.isHidden = !shown.indices.contains(index)
            guard shown.indices.contains(index) else { continue }
            label.attributedStringValue = Self.line(shown[index], size: NSFont.systemFontSize + 1)
            label.layer?.backgroundColor = index == picker.highlighted
                ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).cgColor : nil
        }
        empty.isHidden = !shown.isEmpty
        empty.stringValue = picker.choices.isEmpty ? "Loading your calendars…" : "No calendar called “\(picker.query)”"
    }

    /// "● Classes" with the dot in the calendar's colour (grey when unknown).
    static func line(_ c: CalendarChoice, size: CGFloat, color: NSColor = .labelColor) -> NSAttributedString {
        let s = NSMutableAttributedString(string: "● ", attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: Self.color(c.colorHex)])
        s.append(NSAttributedString(string: c.name, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color]))
        return s
    }

    static func color(_ hex: String?) -> NSColor {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let v = Int(hex.dropFirst(), radix: 16) else { return .tertiaryLabelColor }
        return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}
