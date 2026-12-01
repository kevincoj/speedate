import AppKit
import SpeedateCore
import SwiftUI

/// Settings: where events go (Google or Apple Calendar), Google sign-in, and which calendar.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var shortcuts: Shortcuts

    var body: some View {
        Form {
            Section {
                Picker("Save events to", selection: $model.provider) {
                    Text("Google Calendar").tag(Destination.Provider.google)
                    Text("Apple Calendar").tag(Destination.Provider.apple)
                }
                .pickerStyle(.radioGroup)
            }

            Section("Google Calendar") {
                if !model.auth.isConfigured {
                    Text("Google sign-in isn't set up yet. Add your client ID and secret to Speedate/GoogleOAuth.plist and rebuild.")
                        .foregroundStyle(.secondary)
                } else if model.googleSignedIn {
                    LabeledContent("Signed in as", value: model.googleEmail ?? "your Google account")
                    Picker("Calendar", selection: Binding(
                        get: { model.googleCalendarID },
                        set: { id in
                            model.googleCalendarID = id
                            model.googleCalendarName = model.googleCalendars.first { $0.id == id }?.name ?? model.googleCalendarName
                        })) {
                        if model.googleCalendars.isEmpty {
                            Text(model.googleCalendarName).tag(model.googleCalendarID)
                        }
                        ForEach(model.googleCalendars) { cal in
                            Text(cal.isPrimary ? "\(cal.name) (main)" : cal.name).tag(cal.id)
                        }
                    }
                    HStack {
                        Button("Reload calendars") { Task { await model.refreshGoogleCalendars() } }
                        Spacer()
                        Button("Sign out") { model.signOut() }
                    }
                } else if model.signingIn {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Waiting for you to finish in the browser…")
                        Spacer()
                        Button("Cancel") { model.cancelSignIn() }
                    }
                } else {
                    Button("Sign in with Google…") { model.signIn() }
                        .keyboardShortcut(.defaultAction)
                    Text("Speedate asks for two permissions only: see your list of calendars, and add/change/delete events on calendars you own.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Apple Calendar") {
                Picker("Calendar", selection: $model.appleCalendarName) {
                    if !model.appleCalendars.contains(model.appleCalendarName) {
                        Text(model.appleCalendarName).tag(model.appleCalendarName)
                    }
                    ForEach(model.appleCalendars, id: \.self) { Text($0).tag($0) }
                }
                Button("Reload calendars") { Task { await model.refreshAppleCalendars() } }
            }

            Section("Shortcuts") {
                ForEach(Shortcuts.Action.allCases) { action in
                    ShortcutRow(action: action, shortcuts: shortcuts)
                }
            }

            if let message = model.settingsMessage {
                Text(message).foregroundStyle(.orange)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        // A fixed width, and exactly as tall as the controls need, so nothing is hidden or scrolled.
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            if model.googleSignedIn { await model.refreshGoogleCalendars() }
            if model.apple.hasAccess { await model.refreshAppleCalendars() }
        }
    }
}

/// One shortcut: the recorder, a Reset button, and what's wrong with it right here (taken, clashes, not yet available).
struct ShortcutRow: View {
    let action: Shortcuts.Action
    @ObservedObject var shortcuts: Shortcuts

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(action.name)
                Spacer()
                ShortcutRecorder(combo: shortcuts.combo(action),
                                 onStartStop: { recording in recording ? shortcuts.pauseAll() : shortcuts.resumeAll() },
                                 onRecord: { shortcuts.set(action, to: $0) })
                    .frame(width: 150, height: 24)
                Button("Reset") { shortcuts.resetToDefault(action) }
                    .disabled(shortcuts.combo(action) == action.defaultCombo && shortcuts.status[action] != nil && !isProblem)
            }
            switch shortcuts.status[action] {
            case .problem(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.caption)
            case .off:
                Text("Off. Use the menu bar menu instead.").foregroundStyle(.secondary).font(.caption)
            case .notYetAvailable:
                Text("Starts working with screen capture (milestone 3).").foregroundStyle(.secondary).font(.caption)
            default:
                EmptyView()
            }
        }
    }

    private var isProblem: Bool {
        if case .problem = shortcuts.status[action] { return true }
        return false
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    var combo: KeyCombo?
    var onStartStop: (Bool) -> Void
    var onRecord: (KeyCombo?) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderField {
        let field = ShortcutRecorderField()
        field.combo = combo
        field.onStartStop = onStartStop
        field.onRecord = onRecord
        return field
    }

    func updateNSView(_ field: ShortcutRecorderField, context: Context) {
        field.combo = combo
        field.onStartStop = onStartStop
        field.onRecord = onRecord
    }
}

@MainActor
final class SettingsWindowController {
    private(set) var window: NSWindow?
    private let model: AppModel
    private let shortcuts: Shortcuts

    init(model: AppModel, shortcuts: Shortcuts) {
        self.model = model
        self.shortcuts = shortcuts
    }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(model: model, shortcuts: shortcuts))
            host.sizingOptions = [.preferredContentSize]  // the window takes the size the controls need
            let w = NSWindow(contentViewController: host)
            w.title = "Speedate Settings"
            w.styleMask = [.titled, .closable]  // fixed size: not resizable
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        // A menu bar app isn't the active app, so bring Speedate forward first, then the window.
        // (After a click in the menu macOS grants this; it won't let any app take focus without one.)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}
