import AppKit
import SpeedateCore
import SwiftUI

/// Settings: where events go (Google or Apple Calendar), Google sign-in, and which calendar.
struct SettingsView: View {
    @ObservedObject var model: AppModel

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

            if let message = model.settingsMessage {
                Text(message).foregroundStyle(.orange)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .task {
            if model.googleSignedIn { await model.refreshGoogleCalendars() }
            if model.apple.hasAccess { await model.refreshAppleCalendars() }
        }
    }
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            w.title = "Speedate Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }
}
