import AppKit
import Foundation

/// The README demo's own Chrome window (scripts/record-demo.sh, scripts/demo-sign-in.sh); never used in normal use.
///
/// A separate Chrome with its own data folder (demo/chrome-profile, git-ignored), so your everyday Chrome, its
/// profiles and windows are never touched or recorded. Speedate starts it, places it over the demo stage, checks the
/// page through Chrome's DevTools connection (on 127.0.0.1, this Mac only) and closes it at the end.
@MainActor
final class DemoChrome {
    static let binary = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    /// Read by the demo's safety stop (another thread) to close a window left by a stuck run.
    nonisolated(unsafe) static var runningPID: pid_t = 0

    let dataFolder: URL
    private var process: Process?
    private var page: CDPSocket?
    private var browser: CDPSocket?
    private var targetID = ""

    var processID: pid_t? { process?.processIdentifier }

    init(dataFolder: URL) { self.dataFolder = dataFolder }

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private static func common(_ dataFolder: URL) -> [String] {
        ["--user-data-dir=\(dataFolder.path)", "--no-first-run", "--no-default-browser-check",
         "--disable-session-crashed-bubble", "--hide-crash-restore-bubble"]
    }

    /// Opens a page in the demo Chrome as an ordinary window, for signing in by hand (no DevTools connection).
    /// If it's already open, Chrome adds a tab to it.
    static func openForSignIn(_ url: URL, dataFolder: URL) throws {
        guard FileManager.default.isExecutableFile(atPath: binary) else { throw Problem("Google Chrome isn't in Applications.") }
        try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = common(dataFolder) + [url.absoluteString]
        try p.run()
    }

    /// Chrome's own page zoom for one site in the demo profile (what ⌘− sets; saved in the profile's Preferences).
    /// Only while the demo Chrome is closed. Returns false if the profile isn't there (not signed in yet).
    func setZoom(_ percent: Double, for host: String) -> Bool {
        let file = dataFolder.appendingPathComponent("Default/Preferences")
        guard let data = try? Data(contentsOf: file),
              var prefs = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        var partition = prefs["partition"] as? [String: Any] ?? [:]
        var levels = partition["per_host_zoom_levels"] as? [String: Any] ?? [:]
        var hosts = levels["x"] as? [String: Any] ?? [:]
        let microsecondsSince1601 = Int64((Date().timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
        hosts[host] = ["last_modified": String(microsecondsSince1601), "zoom_level": Foundation.log(percent / 100) / Foundation.log(1.2)]
        levels["x"] = hosts
        partition["per_host_zoom_levels"] = levels
        prefs["partition"] = partition
        guard let out = try? JSONSerialization.data(withJSONObject: prefs) else { return false }
        return (try? out.write(to: file, options: .atomic)) != nil
    }

    /// Starts the demo Chrome as one bare window (no tabs, address bar or bookmarks) showing `url`.
    func start(_ url: URL, frame: CGRect) async throws {
        guard FileManager.default.isExecutableFile(atPath: Self.binary) else { throw Problem("Google Chrome isn't in Applications.") }
        let portFile = dataFolder.appendingPathComponent("DevToolsActivePort")
        try? FileManager.default.removeItem(at: portFile)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.binary)
        p.arguments = Self.common(dataFolder) + [
            "--remote-debugging-port=0",  // any free port, on 127.0.0.1 only
            "--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding",
            "--window-position=\(Int(frame.minX)),\(Int(frame.minY))", "--window-size=\(Int(frame.width)),\(Int(frame.height))",
            "--app=\(url.absoluteString)",
        ]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        Self.runningPID = p.processIdentifier

        // Chrome writes its DevTools port once it's up.
        var lines: [String] = []
        for _ in 0..<150 {
            if !p.isRunning {
                throw Problem("The demo Chrome window is already open (from signing in?). Close it (⌘Q in that window), then record again.")
            }
            if let text = try? String(contentsOf: portFile, encoding: .utf8) {
                lines = text.split(separator: "\n").map(String.init)
                if lines.count >= 2 { break }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard lines.count >= 2, let port = Int(lines[0]) else { throw Problem("The demo Chrome didn't start its DevTools connection.") }
        browser = CDPSocket(URL(string: "ws://127.0.0.1:\(port)\(lines[1])")!)

        // The window's page.
        var pageURL: URL?
        for _ in 0..<100 {
            if let (data, _) = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/json/list")!),
               let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
               let target = list.first(where: { $0["type"] as? String == "page" }),
               let ws = target["webSocketDebuggerUrl"] as? String, let id = target["id"] as? String {
                pageURL = URL(string: ws)
                targetID = id
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let pageURL else { throw Problem("The demo Chrome window didn't open its page.") }
        page = CDPSocket(pageURL)
    }

    /// Puts the page area over `content` (screen points, top-left origin) with a few points to spare above and below
    /// (Chrome reports a zoomed page's size rounded), the title bar outside it. Returns the page area afterwards.
    func place(content: CGRect) async throws -> CGRect {
        let window = try await browser!.call("Browser.getWindowForTarget", ["targetId": targetID])
        guard let windowID = window["windowId"] as? Int else { throw Problem("Couldn't find the demo Chrome window.") }
        // Page sizes are in the page's own pixels (zoomed); the window's are in screen points.
        func pageArea() async throws -> CGRect {
            let zoom = try await number("window.outerWidth / window.innerWidth")
            let w = try await number("window.innerWidth") * zoom, h = try await number("window.innerHeight") * zoom
            let outerH = try await number("window.outerHeight")
            let x = try await number("window.screenX"), y = try await number("window.screenY")
            return CGRect(x: x, y: y + outerH - h, width: w, height: h)
        }
        // Later passes correct for the title bar's height and wherever Chrome actually put the window.
        let target = content.insetBy(dx: 0, dy: -4)
        var top = target.minY, left = target.minX
        for _ in 0..<4 {
            let now = try await pageArea()
            let titleBar = now.minY - (try await number("window.screenY"))
            if abs(now.minY - target.minY) < 1.5, abs(now.minX - target.minX) < 0.5, abs(now.height - target.height) < 1.5 { break }
            top += target.minY - now.minY
            left += target.minX - now.minX
            _ = try await browser!.call("Browser.setWindowBounds", ["windowId": windowID, "bounds": [
                "left": Int(left.rounded()), "top": Int((top - titleBar).rounded()),
                "width": Int(target.width), "height": Int(target.height + titleBar), "windowState": "normal"]])
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        let area = try await pageArea()
        return CGRect(x: area.minX.rounded(), y: area.minY.rounded(), width: area.width.rounded(), height: area.height.rounded())
    }

    func navigate(_ url: URL) async throws {
        _ = try await page!.call("Page.navigate", ["url": url.absoluteString])
    }

    /// The page's address and visible text.
    func address() async throws -> String { try await string("location.href") }
    /// Collapses Google Calendar's left menu and right side panel (the same buttons you'd click; Google remembers it),
    /// so the month view has room for event names. Returns what it did, for the report.
    func makeRoom() async throws -> String {
        try await string("""
        (() => {
          const buttons = [...document.querySelectorAll('button,[role=button]')];
          const label = e => e.getAttribute('aria-label') || '';
          const out = [];
          const menu = buttons.find(e => /^main (menu|drawer)/i.test(label(e)));
          if (!menu) out.push('left menu: button not found');
          else if (menu.getAttribute('aria-expanded') === 'false') out.push('left menu: already collapsed');
          else { menu.click(); out.push('left menu: collapsed'); }
          const side = buttons.find(e => /hide side panel/i.test(label(e)));
          if (side) { side.click(); out.push('side panel: hidden'); } else out.push('side panel: already hidden');
          return out.join(', ');
        })()
        """)
    }

    /// Closes Google's own pop-up prompts (e.g. "Want to get better notifications?") with their Dismiss button.
    func dismissPrompts() async -> Int {
        let n = try? await value("""
        (() => {
          const dialogs = [...document.querySelectorAll('[role=dialog],[role=alertdialog]')];
          let n = 0;
          for (const d of dialogs) {
            const b = [...d.querySelectorAll('button,[role=button]')].find(e => /^(dismiss|no thanks|got it)$/i.test((e.innerText || '').trim()));
            if (b) { b.click(); n++; }
          }
          return n;
        })()
        """) as? NSNumber
        return n?.intValue ?? 0
    }

    /// What's on screen besides the calendar: open dialogs' text, and whether the page is hidden or blank (for the report).
    func coverReport() async -> String {
        (try? await string("""
        (() => {
          const d = [...document.querySelectorAll('[role=dialog],[role=alertdialog]')].filter(e => e.offsetParent !== null)
            .map(e => (e.innerText || '').replace(/\\s+/g, ' ').slice(0, 80));
          return `dialogs ${d.length}${d.length ? ': ' + d.join(' | ') : ''} · hidden ${document.hidden} · text ${document.body.innerText.length}`;
        })()
        """)) ?? "unreadable"
    }

    func pageZoom() async -> Double { (try? await number("Math.round(window.outerWidth / window.innerWidth * 100)")) ?? 0 }

    /// Fills in Google Calendar's "Create new calendar" form (settings/createcalendar) and presses its button.
    func createCalendar(named name: String) async throws -> String {
        try await string("""
        (() => {
          const visible = e => e.offsetParent !== null;
          const field = [...document.querySelectorAll('input[type=text],input:not([type])')].filter(visible)[0];
          if (!field) return 'name field not found';
          field.focus();
          const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
          setter.call(field, \(String(reflecting: name)));
          field.dispatchEvent(new Event('input', { bubbles: true }));
          field.dispatchEvent(new Event('change', { bubbles: true }));
          const button = [...document.querySelectorAll('button,[role=button]')].filter(visible)
            .find(e => /^create calendar$/i.test((e.innerText || '').trim()));
          if (!button) return 'button not found';
          button.click();
          return 'submitted';
        })()
        """)
    }

    func html() async throws -> String { try await string("document.documentElement.outerHTML") }
    func text() async throws -> String { try await string("document.body ? document.body.innerText : ''") }

    /// Waits until every string shows on the page; false if they don't within `timeout` seconds.
    /// Day and week views open scrolled to the current hour: scrolls the first element showing `text` into the middle,
    /// so a recording made in the morning still shows a 7 PM event. True when found.
    func scrollIntoView(_ text: String) async -> Bool {
        let quoted = String(data: try! JSONSerialization.data(withJSONObject: [text]), encoding: .utf8)!.dropFirst().dropLast()
        let result = try? await string("""
        (() => {
          const wanted = \(quoted);
          const all = [...document.querySelectorAll('[role=button], [data-eventid], div, span')]
            .filter(e => e.offsetParent !== null && e.children.length === 0 && (e.textContent || '').includes(wanted));
          if (!all.length) return 'no';
          all[0].scrollIntoView({block: 'center'});
          return 'yes';
        })()
        """)
        return result == "yes"
    }

    func waitForText(_ wanted: [String], timeout: Double) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let t = try? await text(), wanted.allSatisfy({ t.contains($0) }) { return true }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return false
    }

    /// One key press in the page (Google Calendar's own shortcuts, e.g. "n" for the next month).
    func press(_ key: String, code: String, keyCode: Int) async throws {
        for type in ["keyDown", "keyUp"] {
            var params: [String: Any] = ["type": type, "key": key, "code": code, "windowsVirtualKeyCode": keyCode, "nativeVirtualKeyCode": keyCode]
            if type == "keyDown" { params["text"] = key }
            _ = try await page!.call("Input.dispatchKeyEvent", params)
        }
    }

    /// Brings the demo Chrome window to the front (only this Chrome; your everyday one is a different app instance).
    func bringToFront() async {
        _ = try? await page?.call("Page.bringToFront")
        if let pid = processID { NSRunningApplication(processIdentifier: pid)?.activate() }
    }

    func quit() async {
        _ = try? await browser?.call("Browser.close")
        page?.close()
        browser?.close()
        if let p = process {
            for _ in 0..<30 where p.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            if p.isRunning { p.terminate() }
        }
        process = nil
        Self.runningPID = 0
    }

    private func value(_ expression: String) async throws -> Any? {
        let r = try await page!.call("Runtime.evaluate", ["expression": expression, "returnByValue": true])
        return (r["result"] as? [String: Any])?["value"]
    }
    private func number(_ expression: String) async throws -> Double { (try await value(expression) as? NSNumber)?.doubleValue ?? 0 }
    private func string(_ expression: String) async throws -> String { try await value(expression) as? String ?? "" }
}

/// One Chrome DevTools connection: send a command, wait for its answer (events aren't turned on, so none arrive).
@MainActor
final class CDPSocket {
    private let task: URLSessionWebSocketTask
    private var nextID = 0

    init(_ url: URL) {
        task = URLSession.shared.webSocketTask(with: url)
        task.maximumMessageSize = 64 << 20
        task.resume()
    }

    func call(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        nextID += 1
        let id = nextID
        let data = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
        while true {
            let message = try await task.receive()
            let raw: Data
            switch message {
            case .string(let s): raw = Data(s.utf8)
            case .data(let d): raw = d
            @unknown default: continue
            }
            guard let json = try JSONSerialization.jsonObject(with: raw) as? [String: Any], json["id"] as? Int == id else { continue }
            if let error = json["error"] as? [String: Any] {
                throw DemoChrome.Problem("Chrome: \(method) failed (\(error["message"] as? String ?? "?"))")
            }
            return json["result"] as? [String: Any] ?? [:]
        }
    }

    func close() { task.cancel(with: .goingAway, reason: nil) }
}
