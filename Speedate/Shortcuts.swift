import AppKit
import SpeedateCore

/// Speedate's global shortcuts: remembered, registered with macOS, and checked for clashes.
@MainActor
final class Shortcuts: ObservableObject {
    enum Action: String, CaseIterable, Identifiable {
        case quickAdd, capture
        var id: String { rawValue }

        var name: String {
            switch self {
            case .quickAdd: return "Quick Add"
            case .capture: return "Capture"
            }
        }

        var defaultCombo: KeyCombo {
            switch self {
            case .quickAdd: return .quickAddDefault
            case .capture: return .captureDefault
            }
        }

        /// Capture arrives in milestone 3; its shortcut can be set now but isn't switched on yet.
        var isAvailable: Bool { self == .quickAdd }
    }

    enum Status: Equatable {
        case active
        case off  // no shortcut set
        case notYetAvailable
        case problem(String)
    }

    @Published private(set) var combos: [Action: KeyCombo?] = [:]
    @Published private(set) var status: [Action: Status] = [:]

    private var hotKeys: [Action: HotKey] = [:]
    private var handlers: [Action: () -> Void] = [:]
    private let defaults = UserDefaults.standard
    /// Set when the menu should refresh (a shortcut changed or failed).
    var onChange: (() -> Void)?

    init() {
        for action in Action.allCases {
            let key = "shortcut.\(action.rawValue)"
            if let data = defaults.data(forKey: key) {
                // An empty value means "turned off".
                combos[action] = data.isEmpty ? .some(nil) : (try? JSONDecoder().decode(KeyCombo.self, from: data)) ?? action.defaultCombo
            } else {
                combos[action] = action.defaultCombo
            }
        }
    }

    func combo(_ action: Action) -> KeyCombo? { combos[action] ?? nil }

    /// Registers every shortcut. Call once at launch with what each one does.
    func activate(_ handlers: [Action: () -> Void]) {
        self.handlers = handlers
        for action in Action.allCases { register(action) }
    }

    /// While recording, the current shortcuts are switched off so pressing them is recorded instead of run.
    func pauseAll() { hotKeys.removeAll() }
    func resumeAll() { for action in Action.allCases { register(action) } }

    /// Saves and applies a new shortcut. Returns the problem if it can't be used (the old one stays).
    @discardableResult
    func set(_ action: Action, to combo: KeyCombo?) -> String? {
        if let combo {
            let others = Dictionary(uniqueKeysWithValues: Action.allCases.filter { $0 != action }.compactMap { a in
                self.combo(a).map { (a.name, $0) }
            })
            if let problem = ShortcutRules.problem(with: combo, otherShortcuts: others, systemShortcuts: Self.systemShortcuts()) {
                status[action] = .problem(problem)
                resumeAll()
                onChange?()
                return problem
            }
        }
        combos[action] = .some(combo)
        defaults.set(combo.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: "shortcut.\(action.rawValue)")
        resumeAll()
        onChange?()
        if case .problem(let p) = status[action] { return p }
        return nil
    }

    func resetToDefault(_ action: Action) { set(action, to: action.defaultCombo) }

    private func register(_ action: Action) {
        hotKeys[action] = nil
        guard let combo = combo(action) else {
            status[action] = .off
            return
        }
        guard action.isAvailable else {
            status[action] = .notYetAvailable
            return
        }
        if let problem = ShortcutRules.problem(with: combo, otherShortcuts: [:], systemShortcuts: Self.systemShortcuts()) {
            status[action] = .problem(problem)
            return
        }
        let handler = handlers[action] ?? {}
        if let hotKey = HotKey(keyCode: combo.keyCode, modifiers: combo.modifiers.rawValue, action: handler) {
            hotKeys[action] = hotKey
            status[action] = .active
        } else {
            status[action] = .problem("\(combo.display) is taken by another app. Pick a different shortcut.")
        }
    }

    /// macOS's own enabled shortcuts (Screenshots, Spotlight, Mission Control…).
    static func systemShortcuts() -> Set<SystemShortcut> {
        guard let prefs = UserDefaults(suiteName: "com.apple.symbolichotkeys"),
              let list = prefs.dictionary(forKey: "AppleSymbolicHotKeys") else { return [] }
        return SystemShortcut.parse(list)
    }
}

// MARK: - Recorder

/// Click it, then press the new shortcut. Esc cancels; Delete turns the shortcut off.
final class ShortcutRecorderField: NSView {
    var combo: KeyCombo? { didSet { needsDisplay = true } }
    var onRecord: ((KeyCombo?) -> Void)?
    var onStartStop: ((Bool) -> Void)?
    private(set) var isRecording = false { didSet { needsDisplay = true; onStartStop?(isRecording) } }

    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 24) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        isRecording = true
    }

    override func resignFirstResponder() -> Bool {
        if isRecording { isRecording = false }
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            if event.keyCode == 49 || event.keyCode == 36 { isRecording = true; return }  // Space/Return start recording
            super.keyDown(with: event)
            return
        }
        handle(event)
    }

    // ⌘-shortcuts arrive here before keyDown.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        handle(event)
        return true
    }

    private func handle(_ event: NSEvent) {
        let mods = KeyCombo.Modifiers(cocoaFlags: event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue)
        switch event.keyCode {
        case 53 where mods.isEmpty:  // Esc
            isRecording = false
        case 51 where mods.isEmpty, 117 where mods.isEmpty:  // Delete
            isRecording = false
            onRecord?(nil)
        default:
            let combo = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods, keyLabel: Self.label(for: event))
            isRecording = false
            onRecord?(combo)
        }
    }

    static func label(for event: NSEvent) -> String {
        switch event.keyCode {
        case 49: return "Space"
        case 36: return "↩"
        case 48: return "⇥"
        case 122: return "F1"; case 120: return "F2"; case 99: return "F3"; case 118: return "F4"
        case 96: return "F5"; case 97: return "F6"; case 98: return "F7"; case 100: return "F8"
        case 101: return "F9"; case 109: return "F10"; case 103: return "F11"; case 111: return "F12"
        case 123: return "←"; case 124: return "→"; case 125: return "↓"; case 126: return "↑"
        default:
            return (event.charactersIgnoringModifiers ?? "?").uppercased()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        (isRecording ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.controlBackgroundColor).setFill()
        path.fill()
        (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.stroke()

        let text = isRecording ? "Press a shortcut…" : (combo?.display ?? "Click to set")
        let color: NSColor = isRecording || combo == nil ? .secondaryLabelColor : .labelColor
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: color]
        let size = text.size(withAttributes: attrs)
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }
}
