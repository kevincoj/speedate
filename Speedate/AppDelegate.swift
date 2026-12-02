import AppKit
import Carbon.HIToolbox
import SpeedateCore
import os

let log = Logger(subsystem: "com.speedate.app", category: "app")

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var quickAdd: QuickAddController!
    private let shortcuts = Shortcuts()
    private var model: AppModel!
    private var settings: SettingsWindowController!
    private var capture: CaptureController!
    private var checklist: ChecklistController!

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)  // menu bar only, no Dock icon
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if SelfCheck.isRequested {
            SelfCheck.run()
            return
        }
        if Demo.isRequested {  // records the README demo (scripts/record-demo.sh); never in normal use
            Demo.run()
            return
        }
        let parser = QuickAddParser()
        _ = parser.parse("warm up tomorrow 3pm at Room 101")  // first parse loads the detectors; do it now, not on first hotkey

        model = AppModel()
        settings = SettingsWindowController(model: model, shortcuts: shortcuts)

        quickAdd = QuickAddController(parser: parser, calendarName: model.destinationName) { [weak self] draft, sourceText in
            self?.model.submit(draft, sourceText: sourceText)
        }
        model.onEdit = { [weak self] text, draft in self?.quickAdd.show(prefill: text, draft: draft) }
        quickAdd.onCancel = { [weak self] in self?.model.cancelEdit() }
        model.onSaved = { [weak self] in self?.flashStatusIcon() }
        model.onChange = { [weak self] in
            guard let self else { return }
            self.quickAdd.setCalendarName(self.model.destinationName)
        }

        capture = CaptureController(quickAdd: quickAdd, bubble: model.bubble)
        checklist = ChecklistController(model: model, quickAdd: quickAdd)
        capture.checklist = checklist
        shortcuts.activate([
            .quickAdd: { [weak self] in self?.openQuickAdd() },
            .capture: { [weak self] in self?.startCapture() },
        ])
        setUpStatusItem()
        model.bubble.anchor = { [weak self] in
            guard let button = self?.statusItem.button, let window = button.window else { return nil }
            return window.convertToScreen(button.convert(button.bounds, to: nil))
        }
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setStatusIcon("calendar.badge.plus")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// Rebuilt each time it opens, so the waiting count and destination are current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let add = NSMenuItem(title: "Quick Add…", action: #selector(openQuickAdd), keyEquivalent: "")
        add.target = self
        if let combo = shortcuts.combo(.quickAdd), shortcuts.status[.quickAdd] == .active {
            add.title = "Quick Add…    \(combo.display)"
        }
        menu.addItem(add)

        let cap = NSMenuItem(title: "Capture…", action: #selector(startCapture), keyEquivalent: "")
        cap.target = self
        if let combo = shortcuts.combo(.capture), shortcuts.status[.capture] == .active {
            cap.title = "Capture…    \(combo.display)"
        }
        menu.addItem(cap)

        for action in Shortcuts.Action.allCases {
            if case .problem(let message) = shortcuts.status[action] {
                // Failures are visible: also shown next to the recorder in Settings.
                menu.addItem(disabled("⚠︎ \(action.name) shortcut not working: \(message)"))
            }
        }

        if model.waitingCount > 0 {
            menu.addItem(.separator())
            let n = model.waitingCount
            menu.addItem(disabled("\(n) event\(n == 1 ? "" : "s") waiting to be sent"))
            let retry = NSMenuItem(title: "Retry now", action: #selector(retryNow), keyEquivalent: "")
            retry.target = self
            menu.addItem(retry)
        }

        menu.addItem(.separator())
        menu.addItem(disabled("Saving to: \(model.destinationName)"))
        if model.provider == .google && !model.googleSignedIn {
            let signIn = NSMenuItem(title: "Sign in to Google…", action: #selector(signIn), keyEquivalent: "")
            signIn.target = self
            menu.addItem(signIn)
        }
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Speedate", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc private func openQuickAdd() {
        model.cancelEdit()  // a fresh quick-add is never an edit of a queued event
        quickAdd.show()
    }
    @objc private func openSettings() { settings.show() }
    @objc private func startCapture() {
        model.cancelEdit()
        capture.start()
    }
    @objc private func retryNow() { model.retryAll() }
    @objc private func signIn() { settings.show(); model.signIn() }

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
