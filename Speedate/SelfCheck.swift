import AppKit

/// `Speedate --self-check`: opens the real windows, measures them, prints results, and quits.
/// Run by scripts/check.sh. It never sends events and doesn't register shortcuts.
@MainActor
enum SelfCheck {
    static var isRequested: Bool { CommandLine.arguments.contains("--self-check") }

    static func run() {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) {
            print("\(ok ? "PASS" : "FAIL")  \(what)")
            if !ok { failures.append(what) }
        }

        let model = AppModel(automaticRetry: false)
        let settings = SettingsWindowController(model: model, shortcuts: Shortcuts())
        settings.show()
        // Let SwiftUI lay out.
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))

        guard let window = settings.window, let content = window.contentView else {
            check(false, "Settings window exists")
            finish(failures)
            return
        }
        let size = content.frame.size
        print("      Settings content: \(Int(size.width)) × \(Int(size.height)) points")
        check(window.isVisible, "Settings window is visible")
        check(size.width >= 420 && size.height >= 400, "Settings opens at a usable size (not just a title bar)")

        // Everything fits: the form's scrollable content is no taller than the window.
        if let scroll = content.firstSubview(of: NSScrollView.self), let doc = scroll.documentView {
            let needed = doc.frame.height
            print("      Settings controls need: \(Int(needed)) points")
            check(needed <= scroll.contentView.bounds.height + 1, "All Settings controls are visible without scrolling")
        }
        // macOS only hands focus to an app after a real click, which a check can't do; so this is reported, not failed.
        let focused = window.isKeyWindow || NSApp.keyWindow === window
        print("\(focused ? "PASS" : "BY HAND")  Settings window has keyboard focus\(focused ? "" : " (macOS gives focus only after a real click: check by opening Settings from the menu)")")
        check(!window.styleMask.contains(.resizable), "Settings has a fixed size")

        finish(failures)
    }

    private static func finish(_ failures: [String]) {
        print(failures.isEmpty ? "App self-check: all passed" : "App self-check: \(failures.count) failed")
        fflush(stdout)
        exit(failures.isEmpty ? 0 : 1)
    }
}

extension NSView {
    func firstSubview<T: NSView>(of type: T.Type) -> T? {
        for sub in subviews {
            if let match = sub as? T { return match }
            if let match = sub.firstSubview(of: type) { return match }
        }
        return nil
    }
}
