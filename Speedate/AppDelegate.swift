import AppKit
import Carbon.HIToolbox
import SpeedateCore
import os

let log = Logger(subsystem: "com.speedate.app", category: "app")

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var quickAdd: QuickAddController!
    private var quickAddHotKey: HotKey?
    private let saver = EventSaver(provider: AppleCalendarProvider(calendarName: "Speedate"))

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)  // menu bar only, no Dock icon
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let parser = QuickAddParser()
        _ = parser.parse("warm up tomorrow 3pm at Room 101")  // first parse loads the detectors; do it now, not on first hotkey

        quickAdd = QuickAddController(parser: parser, calendarName: saver.provider.calendarName) { [weak self] draft, sourceText in
            self?.saver.save(draft, sourceText: sourceText, onEdit: { text, draft in self?.quickAdd.show(prefill: text, draft: draft) })
        }
        saver.onSaved = { [weak self] in self?.flashStatusIcon() }

        quickAddHotKey = HotKey(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | optionKey | cmdKey)) { [weak self] in
            self?.quickAdd.show()
        }
        setUpStatusItem()
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setStatusIcon("calendar.badge.plus")

        let menu = NSMenu()
        let add = NSMenuItem(title: "Quick Add…", action: #selector(openQuickAdd), keyEquivalent: "a")
        add.keyEquivalentModifierMask = [.control, .option, .command]
        add.target = self
        menu.addItem(add)

        if quickAddHotKey == nil {
            // Failures are visible: say so if the shortcut couldn't be claimed.
            let warn = NSMenuItem(title: "⚠︎ ⌃⌥⌘A is taken by another app. Use this menu instead.", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }

        menu.addItem(.separator())
        let cal = NSMenuItem(title: "Saving to: \(saver.provider.calendarName)", action: nil, keyEquivalent: "")
        cal.isEnabled = false
        menu.addItem(cal)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Speedate", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        statusItem.menu = menu
    }

    @objc private func openQuickAdd() { quickAdd.show() }

    private func setStatusIcon(_ symbol: String) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Speedate")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    /// Brief check mark in the menu bar after a successful save.
    private func flashStatusIcon() {
        setStatusIcon("checkmark.circle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.setStatusIcon("calendar.badge.plus")
        }
    }
}
