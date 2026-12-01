import XCTest
@testable import SpeedateCore

final class KeyComboTests: XCTestCase {
    func testDefaults() {
        XCTAssertEqual(KeyCombo.quickAddDefault.display, "⇧⌘D")
        XCTAssertEqual(KeyCombo.captureDefault.display, "⌃⌥⌘E")
        XCTAssertFalse(KeyCombo.quickAddDefault.sameKeys(as: .captureDefault))
    }

    func testDisplayUsesAppleOrder() {
        let all = KeyCombo(keyCode: 0, modifiers: [.command, .shift, .option, .control], keyLabel: "A")
        XCTAssertEqual(all.display, "⌃⌥⇧⌘A")
    }

    func testNeedsARealModifier() {
        let shiftOnly = KeyCombo(keyCode: 2, modifiers: [.shift], keyLabel: "D")
        XCTAssertNotNil(ShortcutRules.problem(with: shiftOnly, otherShortcuts: [:], systemShortcuts: []))
        let none = KeyCombo(keyCode: 2, modifiers: [], keyLabel: "D")
        XCTAssertNotNil(ShortcutRules.problem(with: none, otherShortcuts: [:], systemShortcuts: []))
        XCTAssertNil(ShortcutRules.problem(with: .quickAddDefault, otherShortcuts: [:], systemShortcuts: []))
    }

    func testCantReuseSpeedatesOtherShortcut() {
        let problem = ShortcutRules.problem(with: KeyCombo(keyCode: 2, modifiers: [.command, .shift], keyLabel: "D"),
                                            otherShortcuts: ["Quick Add": .quickAddDefault], systemShortcuts: [])
        XCTAssertEqual(problem, "⇧⌘D is already Speedate's Quick Add shortcut.")
    }

    func testMacOSShortcutsAreDetected() {
        // ⇧⌘3 (screenshot), as macOS stores it: keyCode 20, flags shift+command; plus a disabled one.
        let stored: [String: Any] = [
            "28": ["enabled": true, "value": ["parameters": [51, 20, 1_179_648], "type": "standard"]],
            "64": ["enabled": false, "value": ["parameters": [32, 49, 1_048_576], "type": "standard"]],
            "99": ["enabled": true, "value": ["parameters": [65535, 65535, 0], "type": "standard"]],
        ]
        let system = SystemShortcut.parse(stored)
        XCTAssertEqual(system, [SystemShortcut(keyCode: 20, modifiers: [.shift, .command])])
        let screenshot = KeyCombo(keyCode: 20, modifiers: [.command, .shift], keyLabel: "3")
        XCTAssertEqual(ShortcutRules.problem(with: screenshot, otherShortcuts: [:], systemShortcuts: system),
                       "⇧⌘3 is already a macOS shortcut (System Settings › Keyboard › Keyboard Shortcuts).")
    }

    func testCocoaFlagConversion() {
        // NSEvent: command 1<<20, shift 1<<17, option 1<<19, control 1<<18
        XCTAssertEqual(KeyCombo.Modifiers(cocoaFlags: (1 << 20) | (1 << 17)), [.command, .shift])
        XCTAssertEqual(KeyCombo.Modifiers(cocoaFlags: (1 << 18) | (1 << 19)), [.control, .option])
    }

    func testSavedAndLoaded() throws {
        let data = try JSONEncoder().encode(KeyCombo.quickAddDefault)
        XCTAssertEqual(try JSONDecoder().decode(KeyCombo.self, from: data), .quickAddDefault)
    }
}
