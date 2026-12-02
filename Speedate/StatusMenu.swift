import AppKit
import SpeedateCore

/// The menu bar menu, rebuilt each time it opens. Shared by the app, the self-check and the demo.
@MainActor
enum StatusMenu {
    struct Actions {
        var quickAddKey: String?
        var captureKey: String?
        var problems: [String] = []
        var quickAdd: () -> Void = {}
        var capture: () -> Void = {}
        var retry: () -> Void = {}
        var signIn: () -> Void = {}
        var settings: () -> Void = {}
    }

    static func fill(_ menu: NSMenu, model: AppModel, _ a: Actions) {
        menu.removeAllItems()
        // For 10 minutes after a /delete: a second chance besides the bubble's 4-second Undo.
        if let undo = model.undoDeleteMenuTitle {
            menu.addItem(item(undo) { [weak model] in model?.undoLastDelete() })
            menu.addItem(.separator())
        }
        menu.addItem(item(a.quickAddKey.map { "Quick Add…    \($0)" } ?? "Quick Add…", a.quickAdd))
        menu.addItem(item(a.captureKey.map { "Capture…    \($0)" } ?? "Capture…", a.capture))
        for problem in a.problems { menu.addItem(disabled(problem)) }

        if model.waitingCount > 0 {
            menu.addItem(.separator())
            let n = model.waitingCount
            menu.addItem(disabled("\(n) event\(n == 1 ? "" : "s") waiting to be sent"))
            menu.addItem(item("Retry now", a.retry))
        }

        addRecent(to: menu, model: model)

        menu.addItem(.separator())
        menu.addItem(disabled("Saving to: \(model.destinationName)"))
        if model.provider == .google && !model.googleSignedIn && model.destinationOverride == nil {
            menu.addItem(item("Sign in to Google…", a.signIn))
        }
        let settings = item("Settings…", a.settings)
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Speedate", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    /// "Recently added": the last 5 saved, newest first; a click opens the event. Hidden until something is added.
    private static func addRecent(to menu: NSMenu, model: AppModel) {
        let recent = model.recent
        guard !recent.items.isEmpty else { return }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Recently added"))
        let lines = recent.items.map { recent.line(for: $0) }
        let font = NSFont.menuFont(ofSize: 0)
        let titleWidth = lines.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .left, location: ceil(titleWidth) + 18)]
        for (event, line) in zip(recent.items, lines) {
            let entry = item(line.title) { [weak model] in open(event, model: model) }
            let text = NSMutableAttributedString(string: line.title, attributes: [.font: font, .paragraphStyle: style])
            text.append(NSAttributedString(string: "\t" + line.detail, attributes: [
                .font: font, .paragraphStyle: style, .foregroundColor: NSColor.secondaryLabelColor]))
            entry.attributedTitle = text
            entry.toolTip = event.destination.provider == .google ? "Open in Google Calendar" : "Open in Calendar"
            menu.addItem(entry)
        }
    }

    private static func open(_ event: RecentlyAdded.Event, model: AppModel?) {
        if let url = RecentlyAdded.link(for: event), NSWorkspace.shared.open(url) { return }
        model?.bubble.show(.failure, "Couldn't open “\(event.title)”",
                           detail: "It's in \(event.destination.calendarName); open it from your calendar.", actions: [])
    }

    // MARK: Items that run a closure

    private final class Handler: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    private static func item(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let handler = Handler(run)
        let item = NSMenuItem(title: title, action: #selector(Handler.fire), keyEquivalent: "")
        item.target = handler
        item.representedObject = handler  // the menu item keeps its handler alive
        return item
    }

    private static func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}
