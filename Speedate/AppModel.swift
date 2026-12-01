import AppKit
import Network
import SpeedateCore

/// Holds the settings, Google sign-in state and the outbox, and routes each confirmed event to its calendar.
@MainActor
final class AppModel: ObservableObject, EventSending {
    // Settings (remembered in UserDefaults)
    @Published var provider: Destination.Provider { didSet { defaults.set(provider.rawValue, forKey: "provider"); changed() } }
    @Published var googleCalendarID: String { didSet { defaults.set(googleCalendarID, forKey: "googleCalendarID"); changed() } }
    @Published var googleCalendarName: String { didSet { defaults.set(googleCalendarName, forKey: "googleCalendarName"); changed() } }
    @Published var appleCalendarName: String { didSet { defaults.set(appleCalendarName, forKey: "appleCalendarName"); changed() } }
    @Published var googleEmail: String? { didSet { defaults.set(googleEmail, forKey: "googleEmail") } }

    // Live state for Settings and the menu
    @Published private(set) var googleSignedIn: Bool
    @Published private(set) var googleCalendars: [CalendarInfo] = []
    @Published private(set) var appleCalendars: [String] = []
    @Published private(set) var signingIn = false
    @Published var settingsMessage: String?
    @Published private(set) var waitingCount = 0

    let auth = GoogleAuth()
    lazy var google = GoogleCalendarClient(auth: auth)
    let apple = AppleCalendarProvider()
    let outbox: Outbox
    let bubble = BubbleController()

    /// Called when anything the menu shows changes.
    var onChange: (() -> Void)?
    /// Reopens the quick-add popup with an event (for "Edit").
    var onEdit: ((String, EventDraft) -> Void)?
    var onSaved: (() -> Void)?

    private let defaults = UserDefaults.standard
    private let pathMonitor = NWPathMonitor()
    /// Kept up to date by the network monitor (settable for the self-check).
    var online = true
    private var retryTimer: Timer?
    /// Sends you started (first try, Retry): these always report back; automatic retries only report success.
    private var reportAll: Set<UUID> = []
    /// The queued event being edited: held back from sending, replaced only when the edit is confirmed.
    private var editing: UUID?

    /// `automaticRetry: false` is for the self-check, which must never send anything.
    init(automaticRetry: Bool = true, outboxURL: URL = Outbox.defaultFileURL) {
        outbox = Outbox(fileURL: outboxURL)
        provider = Destination.Provider(rawValue: defaults.string(forKey: "provider") ?? "") ?? .apple
        googleCalendarID = defaults.string(forKey: "googleCalendarID") ?? ""
        googleCalendarName = defaults.string(forKey: "googleCalendarName") ?? "Speedate"
        appleCalendarName = defaults.string(forKey: "appleCalendarName") ?? "Speedate"
        googleEmail = defaults.string(forKey: "googleEmail")
        googleSignedIn = false
        googleSignedIn = auth.isSignedIn
        waitingCount = outbox.waitingCount

        outbox.onResult = { [weak self] item, result in self?.report(item, result) }
        if automaticRetry { startAutomaticRetry() }
        if let problem = outbox.loadProblem {
            DispatchQueue.main.async { [weak self] in
                self?.bubble.show(.failure, "Some waiting events couldn't be read", detail: problem, actions: [])
            }
        }
    }

    private func changed() { onChange?() }

    // MARK: Where events go

    var destinationName: String {
        switch provider {
        case .google: return "Google · \(googleCalendarName)"
        case .apple: return "Apple Calendar · \(appleCalendarName)"
        }
    }

    private var destination: Destination {
        switch provider {
        case .google: return Destination(provider: .google, calendarID: googleCalendarID, calendarName: googleCalendarName)
        case .apple: return Destination(provider: .apple, calendarID: appleCalendarName, calendarName: appleCalendarName)
        }
    }

    // MARK: Saving

    /// Called after Enter. The event is written to disk first, then sent in the background.
    func submit(_ draft: EventDraft, sourceText: String) {
        let item = OutboxItem(draft: draft, sourceText: sourceText, destination: destination)
        do {
            try outbox.add(item)
        } catch {
            // Couldn't even keep it: say so and offer Edit so nothing is lost.
            bubble.show(.failure, "Couldn't keep “\(draft.title)”", detail: error.localizedDescription,
                        actions: [.init("Edit") { [weak self] in self?.onEdit?(sourceText, draft) }])
            return
        }
        if let old = editing {
            outbox.remove(old)  // the edited version is safely queued; now drop the original
            editing = nil
        }
        waitingCount = outbox.waitingCount
        changed()
        reportAll.insert(item.id)
        Task { await outbox.send(item.id, using: self) }
    }

    func send(_ item: OutboxItem) async -> SendResult {
        if item.id == editing { return .offline("Being edited.") }  // keep it; don't send the old version
        switch item.destination.provider {
        case .google:
            // No connection: keep it and say so at once, instead of waiting for the request to time out.
            // It's sent automatically when the connection comes back.
            guard online else { return .offline("No internet connection. Will send when you're back online.") }
            guard auth.isConfigured else { return .needsSignIn("Google sign-in isn't set up yet.") }
            guard auth.isSignedIn else { return .needsSignIn("Not signed in to Google. Sign in to send.") }
            guard !item.destination.calendarID.isEmpty else { return .failed("No Google calendar chosen. Choose one in Settings.") }
            return await google.send(item)
        case .apple:
            return await apple.send(item)
        }
    }

    private func report(_ item: OutboxItem, _ result: SendResult) {
        waitingCount = outbox.waitingCount
        googleSignedIn = auth.isSignedIn
        changed()
        let userStarted = reportAll.remove(item.id) != nil
        let title = item.draft.title.isEmpty ? "event" : item.draft.title
        let when = Self.shortWhen(item.draft)

        switch result {
        case .sent(let eventID):
            onSaved?()
            let detail = userStarted ? when : "\(when) · sent after reconnecting"
            bubble.show(.success, "Added “\(title)”", detail: detail, actions: [
                .init("Undo") { [weak self] in self?.undo(item, eventID: eventID) },
            ], autoHide: 4)
        case .offline(let message) where userStarted:
            bubble.show(.failure, "Couldn't add “\(title)” yet", detail: message, actions: failureActions(item))
        case .needsSignIn(let message) where userStarted || item.attempts == 1:
            bubble.show(.failure, "Couldn't add “\(title)”", detail: message, actions: [
                .init("Sign in") { [weak self] in self?.signIn() },
                .init("Edit") { [weak self] in self?.edit(item) },
            ])
        case .failed(let message):
            bubble.show(.failure, "Couldn't add “\(title)”", detail: message, actions: failureActions(item))
        default:
            break  // automatic retry still waiting: stay quiet, the menu shows the count
        }
    }

    private func failureActions(_ item: OutboxItem) -> [BubbleController.Action] {
        [
            .init("Retry") { [weak self] in self?.retry(item.id) },
            .init("Edit") { [weak self] in self?.edit(item) },
            .init("Discard") { [weak self] in self?.discard(item) },
        ]
    }

    func retry(_ id: UUID) {
        reportAll.insert(id)
        Task { await outbox.send(id, using: self) }
    }

    /// "Retry now" from the menu: everything waiting, including ones that need you.
    func retryAll() {
        for item in outbox.items { reportAll.insert(item.id) }
        Task { await outbox.retry(states: [.pending, .waitingForSignIn, .failed], using: self) }
    }

    /// Reopens the popup with the event. The original stays queued (not sent) until the edit is confirmed.
    func edit(_ item: OutboxItem) {
        editing = item.id
        onEdit?(item.sourceText, item.draft)
    }

    /// The popup was closed without saving: the original is kept and sent as before.
    func cancelEdit() {
        guard editing != nil else { return }
        editing = nil
        Task { await outbox.retry(using: self) }
    }

    private func discard(_ item: OutboxItem) {
        outbox.remove(item.id)
        waitingCount = outbox.waitingCount
        changed()
    }

    private func undo(_ item: OutboxItem, eventID: String) {
        Task { [weak self] in
            guard let self else { return }
            let bubble = self.bubble, google = self.google, apple = self.apple
            do {
                switch item.destination.provider {
                case .google: try await google.delete(eventID: eventID, calendarID: item.destination.calendarID)
                case .apple: try apple.delete(eventID: eventID)
                }
                bubble.show(.success, "Removed “\(item.draft.title)”", detail: nil, actions: [], autoHide: 2)
            } catch {
                bubble.show(.failure, "Couldn't undo “\(item.draft.title)”", detail: error.localizedDescription, actions: [
                    .init("Try again") { [weak self] in self?.undo(item, eventID: eventID) },
                ])
            }
        }
    }

    // MARK: Automatic retry

    private func startAutomaticRetry() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let nowOnline = path.status == .satisfied
                defer { self.online = nowOnline }
                if nowOnline && !self.online { await self.outbox.retry(using: self) }  // back online
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "speedate.network"))

        // A slow, steady retry for anything still pending (e.g. Google was busy).
        retryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.outbox.items.contains(where: { $0.state == .pending }) else { return }
                await self.outbox.retry(using: self)
            }
        }

        // On launch: send what was left from last time.
        Task { await outbox.retry(states: auth.isSignedIn ? [.pending, .waitingForSignIn] : [.pending], using: self) }
    }

    // MARK: Google sign-in

    func signIn() {
        guard auth.isConfigured else {
            settingsMessage = "Add your Google client ID and secret to Speedate/GoogleOAuth.plist, then rebuild."
            return
        }
        guard !signingIn else { return }
        signingIn = true
        settingsMessage = "Finish signing in in your browser…"
        Task {
            defer { signingIn = false }
            do {
                try await auth.signIn()
                googleSignedIn = true
                NSApp.activate(ignoringOtherApps: true)
                guard await refreshGoogleCalendars(selectDefault: true), !googleCalendarID.isEmpty else {
                    // Signed in, but no calendar to save to: say so and keep saving where it did before.
                    let why = settingsMessage ?? "No calendar you own was found."
                    settingsMessage = why + " Events still go to \(destinationName) until a Google calendar is chosen."
                    bubble.show(.failure, "Signed in, but couldn't load your Google calendars", detail: why, actions: [
                        tryGoogleSetupAgain,
                    ])
                    return
                }
                await finishGoogleSetup(alreadyLoaded: true)
            } catch GoogleAuthError.cancelled {
                settingsMessage = nil
            } catch {
                settingsMessage = error.localizedDescription
            }
        }
    }

    /// After sign-in (or "Try again"): use Google once a calendar is chosen, then send what was waiting.
    func finishGoogleSetup(alreadyLoaded: Bool = false) async {
        if !alreadyLoaded {
            guard await refreshGoogleCalendars(selectDefault: true), !googleCalendarID.isEmpty else {
                bubble.show(.failure, "Still couldn't load your Google calendars", detail: settingsMessage, actions: [
                    tryGoogleSetupAgain,
                ])
                return
            }
        }
        provider = .google  // Google becomes the default after signing in
        settingsMessage = nil
        bubble.show(.success, "Signed in to Google", detail: googleEmail, actions: [], autoHide: 3)
        await outbox.retry(states: [.pending, .waitingForSignIn], using: self)
    }

    private var tryGoogleSetupAgain: BubbleController.Action {
        .init("Try again") { [weak self] in Task { await self?.finishGoogleSetup() } }
    }

    func cancelSignIn() { auth.cancelSignIn() }

    func signOut() {
        Task {
            await auth.signOut()
            googleSignedIn = false
            googleCalendars = []
            googleEmail = nil
            if provider == .google { provider = .apple }
        }
    }

    /// Loads your Google calendars. Returns false (with the reason in `settingsMessage`) if it couldn't.
    @discardableResult
    func refreshGoogleCalendars(selectDefault: Bool = false) async -> Bool {
        do {
            let (calendars, email) = try await google.listCalendars()
            googleCalendars = calendars
            googleEmail = email ?? googleEmail
            let current = calendars.first { $0.id == googleCalendarID }
            if current == nil || selectDefault {
                // Prefer a calendar named "Speedate", else the main one.
                let pick = current ?? calendars.first { $0.name == "Speedate" } ?? calendars.first { $0.isPrimary } ?? calendars.first
                if let pick {
                    googleCalendarID = pick.id
                    googleCalendarName = pick.name
                }
            } else if let current {
                googleCalendarName = current.name
            }
            // Only true when the chosen calendar really is one of yours (not left over from another account).
            if !calendars.contains(where: { $0.id == googleCalendarID }) {
                settingsMessage = "No Google calendar you own was found."
                return false
            }
            return true
        } catch GoogleAuthError.signedOut {
            googleSignedIn = false
            settingsMessage = "Google sign-in has expired. Sign in again."
        } catch {
            settingsMessage = "Couldn't load your Google calendars: \(error.localizedDescription)"
        }
        return false
    }

    func refreshAppleCalendars() async {
        do {
            appleCalendars = try await apple.calendarNames()
        } catch {
            settingsMessage = error.localizedDescription
        }
    }

    // MARK: Helpers

    static func shortWhen(_ draft: EventDraft) -> String {
        guard let start = draft.start else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = draft.isAllDay ? "EEE MMM d" : "EEE MMM d, h:mm a"
        return f.string(from: draft.isDeadline && !draft.isAllDay ? (draft.end ?? start) : start)
    }
}
