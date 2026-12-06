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
    private var historyWindow: HistoryWindowController!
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
        if let i = CommandLine.arguments.firstIndex(of: "--calendar-report") {  // one-off: which Google calendars /move searches
            let out = URL(fileURLWithPath: CommandLine.arguments.indices.contains(i + 1) ? CommandLine.arguments[i + 1] : "calendar-report.txt")
            let model = AppModel(automaticRetry: false)
            Task { @MainActor in
                var text: String
                do { text = try await model.google.calendarReport().joined(separator: "\n") } catch { text = "Couldn't read your calendars: \(error.localizedDescription)" }
                try? (text + "\n").write(to: out, atomically: true, encoding: .utf8)
                exit(0)
            }
            return
        }
        if GoogleRepeatCheck.isRequested {  // repeating saves on the throwaway demo account; never in normal use
            GoogleRepeatCheck.run()
            return
        }
        if AppleCheck.isRequested {  // scripts/apple-check.sh; never in normal use
            AppleCheck.run()
            return
        }
        if DemoSignIn.isRequested {  // scripts/demo-sign-in.sh; never in normal use
            DemoSignIn.run()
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
        historyWindow = HistoryWindowController(model: model)

        quickAdd = QuickAddController(parser: parser, calendarName: model.destinationName) { [weak self] draft, sourceText, calendar in
            self?.model.submit(draft, sourceText: sourceText, to: calendar)
        }
        quickAdd.defaultCalendar = { [weak self] in self?.model.destination }
        quickAdd.calendarChoices = { [weak self] in self?.model.pickerChoices ?? [] }
        quickAdd.refreshCalendars = { [weak self] in await self?.model.refreshCalendarChoices() }
        quickAdd.calendarColor = { [weak self] in self?.model.color(of: $0) }
        model.onEdit = { [weak self] text, draft, calendar in self?.quickAdd.show(prefill: text, draft: draft, calendar: calendar) }
        quickAdd.onCancel = { [weak self] in self?.model.cancelEdit() }
        // "/move" and "/delete": searches your calendar only while you type a command.
        quickAdd.slash = model.makeSlashSession()
        quickAdd.onCommand = { [weak self] request in self?.model.perform(request) }
        quickAdd.onCommandClosed = { [weak self] in self?.model.forgetSearch() }
        model.onSaved = { [weak self] in self?.flashStatusIcon() }
        model.onChange = { [weak self] in
            guard let self else { return }
            self.quickAdd.setCalendarName(self.model.destinationName)
            self.historyWindow.reload()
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
        var actions = StatusMenu.Actions()
        if let combo = shortcuts.combo(.quickAdd), shortcuts.status[.quickAdd] == .active { actions.quickAddKey = combo.display }
        if let combo = shortcuts.combo(.capture), shortcuts.status[.capture] == .active { actions.captureKey = combo.display }
        for action in Shortcuts.Action.allCases {
            if case .problem(let message) = shortcuts.status[action] {
                // Failures are visible: also shown next to the recorder in Settings.
                actions.problems.append("⚠︎ \(action.name) shortcut not working: \(message)")
            }
        }
        actions.quickAdd = { [weak self] in self?.openQuickAdd() }
        actions.capture = { [weak self] in self?.startCapture() }
        actions.retry = { [weak self] in self?.retryNow() }
        actions.signIn = { [weak self] in self?.signIn() }
        actions.settings = { [weak self] in self?.openSettings() }
        actions.history = { [weak self] in self?.historyWindow.show() }
        StatusMenu.fill(menu, model: model, actions)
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
