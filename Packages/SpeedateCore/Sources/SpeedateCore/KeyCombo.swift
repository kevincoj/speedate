import Foundation

/// A keyboard shortcut: one key plus modifiers. Modifier bits are the Carbon values the hotkey API uses.
public struct KeyCombo: Codable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1 << 8)   // cmdKey
        public static let shift = Modifiers(rawValue: 1 << 9)     // shiftKey
        public static let option = Modifiers(rawValue: 1 << 11)   // optionKey
        public static let control = Modifiers(rawValue: 1 << 12)  // controlKey

        /// From AppKit's NSEvent.ModifierFlags raw value (also what macOS stores for its own shortcuts).
        public init(cocoaFlags: UInt) {
            var m: Modifiers = []
            if cocoaFlags & (1 << 20) != 0 { m.insert(.command) }
            if cocoaFlags & (1 << 17) != 0 { m.insert(.shift) }
            if cocoaFlags & (1 << 19) != 0 { m.insert(.option) }
            if cocoaFlags & (1 << 18) != 0 { m.insert(.control) }
            self = m
        }
    }

    public var keyCode: UInt32
    public var modifiers: Modifiers
    /// What the key shows as ("D", "Space", "F5").
    public var keyLabel: String

    public init(keyCode: UInt32, modifiers: Modifiers, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    /// Apple's order: ⌃⌥⇧⌘ then the key, e.g. "⇧⌘D".
    public var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + keyLabel
    }

    /// Same key and modifiers (the label doesn't matter).
    public func sameKeys(as other: KeyCombo) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    // Defaults
    public static let quickAddDefault = KeyCombo(keyCode: 2, modifiers: [.command, .shift], keyLabel: "D")       // ⇧⌘D
    public static let captureDefault = KeyCombo(keyCode: 14, modifiers: [.control, .option, .command], keyLabel: "E")  // ⌃⌥⌘E
}

/// Why a shortcut can't be used, checked before trying to register it.
public enum ShortcutRules {
    /// A shortcut that works everywhere needs ⌘, ⌃ or ⌥ (⇧ alone would type capital letters).
    public static func problem(with combo: KeyCombo, otherShortcuts: [String: KeyCombo], systemShortcuts: Set<SystemShortcut>) -> String? {
        if combo.modifiers.intersection([.command, .control, .option]).isEmpty {
            return "Add ⌘, ⌃ or ⌥ so it doesn't get in the way of typing."
        }
        if let (name, _) = otherShortcuts.first(where: { $0.value.sameKeys(as: combo) }) {
            return "\(combo.display) is already Speedate's \(name) shortcut."
        }
        if systemShortcuts.contains(SystemShortcut(keyCode: combo.keyCode, modifiers: combo.modifiers)) {
            return "\(combo.display) is already a macOS shortcut (System Settings › Keyboard › Keyboard Shortcuts)."
        }
        return nil
    }
}

public struct SystemShortcut: Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: KeyCombo.Modifiers

    public init(keyCode: UInt32, modifiers: KeyCombo.Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// The enabled shortcuts from macOS's own list (the `com.apple.symbolichotkeys` preferences:
    /// AppleSymbolicHotKeys → id → {enabled, value: {parameters: [character, keyCode, modifierFlags]}}).
    public static func parse(_ symbolicHotKeys: [String: Any]) -> Set<SystemShortcut> {
        var result: Set<SystemShortcut> = []
        for case let entry as [String: Any] in symbolicHotKeys.values {
            let enabled = (entry["enabled"] as? Bool) ?? ((entry["enabled"] as? Int) == 1)
            guard enabled, let value = entry["value"] as? [String: Any],
                  let params = value["parameters"] as? [Any], params.count >= 3,
                  let keyCode = (params[1] as? NSNumber)?.uint32Value, keyCode != 65535,
                  let flags = (params[2] as? NSNumber)?.uintValue
            else { continue }
            result.insert(SystemShortcut(keyCode: keyCode, modifiers: KeyCombo.Modifiers(cocoaFlags: flags)))
        }
        return result
    }
}
