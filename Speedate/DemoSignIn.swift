import AppKit
import Foundation

/// `--demo-sign-in <demo folder>` / `--demo-sign-out <demo folder>` (scripts/demo-sign-in.sh): signs the README demo
/// into its own throwaway Google account, in the demo Chrome window. Kept in its own Keychain entry
/// (dev.speedate.google-oauth.demo), so your normal sign-in is never read or changed. Never used in normal use.
@MainActor
enum DemoSignIn {
    static var isRequested: Bool { CommandLine.arguments.contains("--demo-sign-in") || CommandLine.arguments.contains("--demo-sign-out") }

    static var chromeFolder: (URL) -> URL = { $0.appendingPathComponent("chrome-profile") }
    /// The demo account's address, written at sign-in; the demo refuses to record with any other account.
    static func accountFile(_ folder: URL) -> URL { folder.appendingPathComponent("google-account.txt") }

    static func run() {
        let flag = CommandLine.arguments.contains("--demo-sign-out") ? "--demo-sign-out" : "--demo-sign-in"
        let folder = CommandLine.arguments.drop { $0 != flag }.dropFirst().first.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("demo")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let reportURL = folder.appendingPathComponent("sign-in.txt")
        func finish(_ lines: [String], ok: Bool) -> Never {
            let text = lines.joined(separator: "\n") + "\n"
            try? text.write(to: reportURL, atomically: true, encoding: .utf8)
            print(text, terminator: "")
            exit(ok ? 0 : 1)
        }

        let auth = GoogleAuth(keychainService: GoogleAuth.demoKeychainService)
        let chrome = chromeFolder(folder)
        Task { @MainActor in
            if flag == "--demo-sign-out" {
                await auth.signOut()
                finish(["Demo sign-in removed (Keychain entry \(GoogleAuth.demoKeychainService)). Your normal sign-in wasn't touched."], ok: true)
            }
            guard auth.isConfigured else { finish(["STOP Google sign-in isn't set up (Speedate/GoogleOAuth.plist)."], ok: false) }
            var openProblem: Error?
            auth.openSignInPage = { url in
                do { try DemoChrome.openForSignIn(url, dataFolder: chrome) } catch { openProblem = error; auth.cancelSignIn() }
            }
            do { try await auth.signIn() } catch {
                finish(["STOP \(openProblem?.localizedDescription ?? error.localizedDescription)"], ok: false)
            }
            let email: String?
            do { email = try await GoogleCalendarClient(auth: auth).listCalendars().email } catch {
                auth.forgetLocally()  // never revoke: it may be your normal account
                finish(["STOP signed in, but couldn't read the account's calendars (\(error.localizedDescription)); demo sign-in removed. Try again."], ok: false)
            }
            guard let email else {
                auth.forgetLocally()  // never revoke: it may be your normal account
                finish(["STOP couldn't tell which account this is; demo sign-in removed. Try again."], ok: false)
            }
            // Never the account Speedate normally uses.
            if let normal = UserDefaults.standard.string(forKey: "googleEmail"), normal.lowercased() == email.lowercased() {
                auth.forgetLocally()  // never revoke: it may be your normal account
                finish(["STOP that's the account Speedate normally uses, not the demo account. Demo sign-in removed; your normal sign-in is unchanged. Run it again and pick the demo account."], ok: false)
            }
            // Pinned: the demo only ever records with the account set up here.
            let pinned = accountFile(folder)
            if let before = try? String(contentsOf: pinned, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               !before.isEmpty, before.lowercased() != email.lowercased() {
                auth.forgetLocally()  // never revoke: it may be your normal account
                finish(["STOP that's not the demo account set up before (\(before)). Demo sign-in removed; nothing else changed. To use a different demo account, delete \(pinned.path) and run this again."], ok: false)
            }
            try? email.write(to: pinned, atomically: true, encoding: .utf8)
            try? DemoChrome.openForSignIn(URL(string: "https://calendar.google.com/calendar/u/0/r/settings")!, dataFolder: chrome)
            finish(["OK Speedate's demo is signed in to \(email) (its own Keychain entry; your normal sign-in wasn't touched).",
                    "The demo Chrome window now shows that account's Google Calendar settings. Finish the setup there, then quit that window (⌘Q)."], ok: true)
        }
    }
}
