import AppKit
import Network
import SpeedateCore

/// Holds the settings, Google sign-in state and the outbox, and routes each confirmed event to its calendar.
@MainActor
final class AppModel: ObservableObject, EventSending, HistoryEditing {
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
    /// The menu's "Recently added" (this session only).
    @Published private(set) var recent = RecentlyAdded()

    let auth = GoogleAuth()
    lazy var google = GoogleCalendarClient(auth: auth)
    let apple = AppleCalendarProvider()
    let outbox: Outbox
    let bubble = BubbleController()

    /// Called when anything the menu shows changes.
    var onChange: (() -> Void)?
    /// Reopens the quick-add popup with an event (for "Edit").
    var onEdit: ((String, EventDraft, Destination?) -> Void)?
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

    /// Fingerprints of events already added, so a second capture of the same syllabus doesn't add them again.
    let history: AddedHistory
    /// History (menu bar → History…): every batch of adds, moves and deletes for 60 days, with "Undo this batch".
    let batchHistory: BatchHistory
    /// Events added together from the checklist: one bubble for all of them once each has had its first try.
    private struct Batch {
        var ids: [UUID]
        /// Titles that couldn't even be written to disk (so they're not in the batch).
        var notKept: [String] = []
        var results: [UUID: (OutboxItem, SendResult)] = [:]
    }
    private var batches: [UUID: Batch] = [:]
    private var batchOf: [UUID: UUID] = [:]

    /// Self-check only: stands in for Google/Apple so nothing real is sent or deleted.
    var testSend: ((OutboxItem) async -> SendResult)?
    var testDelete: ((OutboxItem, String) async throws -> Void)?
    /// Self-check: History's stand-ins for looking an event up and removing an added one.
    var testCurrent: ((CalendarEvent) async throws -> CalendarEvent?)?
    var testDeleteAdded: ((CalendarEvent) async throws -> Void)?

    /// `automaticRetry: false` is for the self-check, which must never send anything.
    /// Self-check models never read your real calendar list (`testChoices` stands in, or nothing).
    private let isCheck: Bool

    init(automaticRetry: Bool = true, outboxURL: URL = Outbox.defaultFileURL, historyURL: URL? = AddedHistory.defaultFileURL) {
        isCheck = !automaticRetry
        outbox = Outbox(fileURL: outboxURL)
        history = AddedHistory(fileURL: historyURL)
        // The self-check and demo keep their History in memory: your real one is never touched.
        batchHistory = BatchHistory(fileURL: automaticRetry ? BatchHistory.defaultFileURL : nil)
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
        if let o = destinationOverride { return "\(o.provider == .google ? "Google" : "Apple Calendar") · \(o.calendarName)" }
        switch provider {
        case .google: return "Google · \(googleCalendarName)"
        case .apple: return "Apple Calendar · \(appleCalendarName)"
        }
    }

    /// The demo saves to its own throwaway account without changing your settings.
    var destinationOverride: Destination?

    /// Where events go unless you pick another calendar: the last one used (also what Settings shows).
    var destination: Destination {
        if let destinationOverride { return destinationOverride }
        switch provider {
        case .google: return Destination(provider: .google, calendarID: googleCalendarID, calendarName: googleCalendarName)
        case .apple: return Destination(provider: .apple, calendarID: appleCalendarName, calendarName: appleCalendarName)
        }
    }

    // MARK: The calendar picker (⌘K)

    /// Your calendars for the picker (the service chosen in Settings), with colours. Kept between openings so the list
    /// shows at once; refreshed in the background each time a checklist or popup opens.
    @Published private(set) var calendarChoices: [CalendarChoice] = []
    /// The demo lists its throwaway account's calendars instead.
    var testChoices: (() async -> [CalendarChoice])?
    private var choicesProvider: Destination.Provider?

    func refreshCalendarChoices() async {
        let provider = destination.provider
        if choicesProvider != provider { calendarChoices = []; choicesProvider = provider }
        do {
            let list: [CalendarChoice]
            if let testChoices { list = await testChoices() }
            else if isCheck { return }
            else if provider == .google {
                guard auth.isSignedIn, online else { return }
                list = try await google.ownedChoices()
            } else {
                guard apple.hasAccess else { return }
                list = try await apple.choices()
            }
            if destination.provider == provider { calendarChoices = list }
        } catch {
            log.error("Calendar list: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The calendar in use always appears in the list, even before (or without) the real list.
    var pickerChoices: [CalendarChoice] {
        calendarChoices.contains { $0.destination == destination } ? calendarChoices
            : [CalendarChoice(destination: destination, colorHex: nil)] + calendarChoices
    }

    func color(of d: Destination?) -> String? { calendarChoices.first { $0.destination == d }?.colorHex }

    /// The calendar picked for a whole list or a popup is used again next time (and shows in Settings).
    private func remember(_ d: Destination) {
        guard d != destination else { return }
        if destinationOverride != nil { destinationOverride = d; changed(); return }  // the demo: its own account only
        switch d.provider {
        case .google:
            provider = .google
            googleCalendarID = d.calendarID
            googleCalendarName = d.calendarName
        case .apple:
            provider = .apple
            appleCalendarName = d.calendarName
        }
    }

    // MARK: Saving

    /// Already added to the current calendar (or waiting in the outbox to be added there).
    func isAlreadyAdded(_ draft: EventDraft, in chosen: Destination? = nil) -> Bool {
        let dest = chosen ?? destination
        return history.contains(draft, in: dest)
            || outbox.items.contains { $0.destination == dest && AddedHistory.sameEvent($0.draft, draft) }
    }

    /// The checklist's Enter: every event is written to disk first, then sent one after another.
    /// One bubble reports them all ("Added 2 of 3 · 1 waiting"); Undo removes only the ones that were added.
    /// `to`: the list's calendar (remembered for next time); `rowCalendars`: a calendar per event (rows given their own).
    func submitBatch(_ drafts: [EventDraft], sourceText: String, to chosen: Destination? = nil, rowCalendars: [Destination?] = []) {
        guard !drafts.isEmpty else { return }
        if let chosen { remember(chosen) }
        let listCalendar = destination
        let batchID = UUID()
        var ids: [UUID] = []
        var notKept: [EventDraft] = []
        var keepError = ""
        for (i, draft) in drafts.enumerated() {
            let own = rowCalendars.indices.contains(i) ? rowCalendars[i] : nil
            let item = OutboxItem(draft: draft, sourceText: sourceText, destination: own ?? listCalendar)
            do {
                try outbox.add(item)
                ids.append(item.id)
                batchOf[item.id] = batchID
            } catch {
                notKept.append(draft)
                keepError = error.localizedDescription
            }
        }
        if !notKept.isEmpty {
            // Shown now, and again in the batch bubble, so it can't be missed. Edit reopens the first one.
            bubble.show(.failure, "Couldn't keep \(notKept.count) of \(drafts.count)", detail: keepError,
                        actions: [.init("Edit") { [weak self] in self?.onEdit?(sourceText, notKept[0], nil) }])
        }
        guard !ids.isEmpty else { return }
        batches[batchID] = Batch(ids: ids, notKept: notKept.map(\.title))
        waitingCount = outbox.waitingCount
        changed()
        Task {
            for id in ids { await outbox.send(id, using: self) }
        }
    }

    private func reportBatch(_ batchID: UUID) {
        guard let batch = batches[batchID], batch.results.count == batch.ids.count else { return }
        batches[batchID] = nil
        let done = batch.ids.compactMap { batch.results[$0] }
        let summary = BatchSummary(results: done.map(\.1))
        let added: [(OutboxItem, String)] = done.compactMap { item, result in
            if case .sent(let eventID) = result { return (item, eventID) } else { return nil }
        }
        if !added.isEmpty { onSaved?() }
        let entry = HistoryEntry(date: Date(), kind: .added, source: Self.source(added.first?.0.sourceText ?? "", or: added.first?.0.draft.title ?? ""),
                                 items: added.map { Self.historyItem($0.0, eventID: $0.1) })
        batchHistory.add(entry)

        var actions: [BubbleController.Action] = []
        if !added.isEmpty {
            actions.append(.init("Undo") { [weak self] in self?.undo(added, historyID: entry.id) })
        }
        if done.contains(where: { if case .needsSignIn = $0.1 { return true } else { return false } }) {
            actions.append(.init("Sign in") { [weak self] in self?.signIn() })
        }
        let rejected = done.filter { if case .failed = $0.1 { return true } else { return false } }.map(\.0)
        if !rejected.isEmpty {
            actions.append(.init("Retry") { [weak self] in rejected.forEach { self?.retry($0.id) } })
            actions.append(.init("Edit") { [weak self] in self?.edit(rejected[0]) })
        }
        let notAdded = done.filter { if case .sent = $0.1 { return false } else { return true } }
        var detail = added.map { $0.0.draft.title }.joined(separator: ", ")
        if let reason = notAdded.compactMap({ Self.message($0.1) }).first {
            detail = (detail.isEmpty ? "" : detail + "\n") + "Waiting: " + notAdded.map { $0.0.draft.title }.joined(separator: ", ") + ". " + reason
        }
        if !batch.notKept.isEmpty {
            detail += (detail.isEmpty ? "" : "\n") + "Couldn't keep: " + batch.notKept.joined(separator: ", ") + " (not added; add again)."
        }
        let clean = summary.allAdded && batch.notKept.isEmpty
        // A click opens the soonest-dated event that was added.
        let soonest = added.min { ($0.0.draft.start ?? .distantFuture) < ($1.0.draft.start ?? .distantFuture) }
        bubble.show(clean ? .success : .failure, summary.title, detail: detail, actions: actions, autoHide: clean ? 4 : nil,
                    opens: soonest.flatMap { opener(eventID: $0.1, in: $0.0.destination, title: $0.0.draft.title) })
        lastBatchSummary = summary.title
        lastBatchUndo = added.map(\.1)
    }

    /// Self-check: the last batch bubble's title and the event IDs its Undo would remove.
    private(set) var lastBatchSummary: String?
    func lastBatchSummaryReset() { lastBatchSummary = nil }
    private(set) var lastBatchUndo: [String] = []

    private static func message(_ result: SendResult) -> String? {
        switch result {
        case .sent: return nil
        case .offline(let m), .needsSignIn(let m), .failed(let m): return m
        }
    }

    /// Called after Enter. The event is written to disk first, then sent in the background.
    /// `to`: the calendar picked in the popup (remembered for next time); nil = the one in use.
    func submit(_ draft: EventDraft, sourceText: String, to chosen: Destination? = nil) {
        if let chosen { remember(chosen) }
        let item = OutboxItem(draft: draft, sourceText: sourceText, destination: destination)
        do {
            try outbox.add(item)
        } catch {
            // Couldn't even keep it: say so and offer Edit so nothing is lost.
            bubble.show(.failure, "Couldn't keep “\(draft.title)”", detail: error.localizedDescription,
                        actions: [.init("Edit") { [weak self] in self?.onEdit?(sourceText, draft, nil) }])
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
        if let testSend { return await testSend(item) }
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
        if case .sent(let eventID) = result {
            history.record(item.draft, in: item.destination)
            recent.add(item.draft, eventID: eventID, in: item.destination)
        }
        // Part of a checklist batch: its first try is reported together with the others.
        if let batchID = batchOf.removeValue(forKey: item.id), batches[batchID] != nil {
            batches[batchID]?.results[item.id] = (item, result)
            reportBatch(batchID)
            return
        }
        var historyID: UUID?
        if case .sent(let eventID) = result {
            let entry = HistoryEntry(date: Date(), kind: .added, source: Self.source(item.sourceText, or: item.draft.title),
                                     items: [Self.historyItem(item, eventID: eventID)])
            batchHistory.add(entry)
            historyID = entry.id
        }
        let userStarted = reportAll.remove(item.id) != nil
        let title = item.draft.title.isEmpty ? "event" : item.draft.title
        var when = Self.shortWhen(item.draft)
        if let r = item.draft.repeats { when += " · " + QuickAddController.repeatsText(r, now: Date()).replacingOccurrences(of: " · ", with: " ").replacingOccurrences(of: " (guess)", with: "") }

        switch result {
        case .sent(let eventID):
            onSaved?()
            let detail = userStarted ? when : "\(when) · sent after reconnecting"
            bubble.show(.success, "Added “\(title)”", detail: detail, actions: [
                .init("Undo") { [weak self] in self?.undo(item, eventID: eventID, historyID: historyID) },
            ], autoHide: 4, opens: opener(eventID: eventID, in: item.destination, title: title))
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
        onEdit?(item.sourceText, item.draft, item.destination)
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

    private func delete(_ item: OutboxItem, eventID: String) async throws {
        if let testDelete { return try await testDelete(item, eventID) }
        switch item.destination.provider {
        case .google: try await google.delete(eventID: eventID, calendarID: item.destination.calendarID)
        case .apple: try apple.delete(eventID: eventID)
        }
    }

    /// Undo for a checklist batch: removes only the events that were added (the waiting ones stay queued).
    private func undo(_ added: [(OutboxItem, String)], historyID: UUID? = nil) {
        Task { [weak self] in
            guard let self else { return }
            var failed: [(OutboxItem, String)] = []
            var lastError = ""
            for (item, eventID) in added {
                do {
                    try await self.delete(item, eventID: eventID)
                    self.history.remove(item.draft, in: item.destination)
                    self.recent.remove(eventID: eventID, in: item.destination)
                } catch {
                    failed.append((item, eventID))
                    lastError = error.localizedDescription
                }
            }
            if failed.isEmpty {
                if let historyID { self.batchHistory.markUndone(historyID) }
                self.bubble.show(.success, added.count == 1 ? "Removed “\(added[0].0.draft.title)”" : "Removed \(added.count) events",
                                 detail: nil, actions: [], autoHide: 2)
            } else {
                self.bubble.show(.failure, "Couldn't undo \(failed.count) of \(added.count)", detail: lastError, actions: [
                    .init("Try again") { [weak self] in self?.undo(failed, historyID: historyID) },
                ])
            }
        }
    }

    private func undo(_ item: OutboxItem, eventID: String, historyID: UUID? = nil) {
        Task { [weak self] in
            guard let self else { return }
            let bubble = self.bubble
            do {
                try await self.delete(item, eventID: eventID)
                self.history.remove(item.draft, in: item.destination)
                self.recent.remove(eventID: eventID, in: item.destination)
                if let historyID { self.batchHistory.markUndone(historyID) }
                bubble.show(.success, "Removed “\(item.draft.title)”", detail: nil, actions: [], autoHide: 2)
            } catch {
                bubble.show(.failure, "Couldn't undo “\(item.draft.title)”", detail: error.localizedDescription, actions: [
                    .init("Try again") { [weak self] in self?.undo(item, eventID: eventID, historyID: historyID) },
                ])
            }
        }
    }

    // MARK: /move and /delete

    /// Self-check: stand-ins for your calendar, so nothing real is searched or changed.
    var testFetch: ((DateInterval) async throws -> [CalendarEvent])?
    var testEditor: CalendarEditing?
    private lazy var runner = CommandRunner(editor: self)
    /// Self-check: the last command bubble's title.
    private(set) var lastCommandBubble: String?

    /// A fresh search for the quick-add popup, in the calendar service you've chosen.
    func makeSlashSession(now: @escaping () -> Date = Date.init) -> SlashSession {
        SlashSession(now: now) { [weak self] range in
            guard let self else { return [] }
            return try await self.upcomingEvents(range)
        }
    }

    private func upcomingEvents(_ range: DateInterval) async throws -> [CalendarEvent] {
        if let testFetch { return try await testFetch(range) }
        switch destination.provider {
        case .google:
            guard auth.isConfigured, auth.isSignedIn else {
                throw NSError(domain: "Speedate", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not signed in to Google. Sign in in Settings."])
            }
            guard online else {
                throw NSError(domain: "Speedate", code: 2, userInfo: [NSLocalizedDescriptionKey: "No internet connection."])
            }
            return try await google.upcoming(range)
        case .apple:
            return try await apple.upcoming(range)
        }
    }

    /// The popup closed: forget what the search found.
    func forgetSearch() { apple.forgetFound() }

    /// A confirmed /move or /delete: done in the background, then a bubble with Undo (⌘Z for its 4 seconds).
    func perform(_ request: SlashRequest) {
        let title: String
        let verb: String
        switch request {
        case .move(let e, _, _, _): title = e.title; verb = "move"
        case .delete(let e): title = e.title; verb = "delete"
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let done = try await self.runner.perform(request, now: Date(), recent: self.recent)
                self.runner.record(done, in: &self.recent)
                let entry: HistoryEntry
                switch done.kind {
                case .moved(let old, let new): entry = HistoryEntry(date: Date(), kind: .moved, source: new.title, items: [.init(event: new, before: old)])
                case .deleted(let old): entry = HistoryEntry(date: Date(), kind: .deleted, source: old.title, items: [.init(event: old)])
                }
                self.batchHistory.add(entry)
                self.commandHistory[done.bubbleTitle] = entry.id
                self.changed()
                self.lastCommandBubble = done.bubbleTitle
                self.bubble.show(.success, done.bubbleTitle, detail: done.bubbleDetail(), actions: [
                    .init("Undo") { [weak self] in self?.undoCommand(done) },
                ], autoHide: 4, opens: self.opener(done))
            } catch {
                self.lastCommandBubble = "Couldn't \(verb) “\(title)”"
                self.bubble.show(.failure, "Couldn't \(verb) “\(title)”", detail: error.localizedDescription, actions: [
                    .init("Try again") { [weak self] in self?.perform(request) },
                ])
            }
        }
    }

    private func undoCommand(_ done: CommandRunner.Done) {
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let back = try await self.runner.revert(done) else { return }  // already undone
                self.runner.recordUndo(done, restored: back, in: &self.recent)
                if let id = self.commandHistory[done.bubbleTitle] { self.batchHistory.markUndone(id) }
                self.changed()
                let title: String
                switch done.kind {
                case .moved: title = "Moved back “\(back.title)”"
                case .deleted: title = "Put back “\(back.title)”"
                }
                self.lastCommandBubble = title
                self.bubble.show(.success, title, detail: done.bubbleDetail(), actions: [], autoHide: 2,
                                 opens: self.opener(eventID: back.id, in: back.destination, title: back.title))
            } catch {
                self.lastCommandBubble = "Couldn't undo"
                self.bubble.show(.failure, "Couldn't undo", detail: error.localizedDescription, actions: [
                    .init("Try again") { [weak self] in self?.undoCommand(done) },
                ])
            }
        }
    }

    /// Clicking a bubble: the event in Google Calendar or Calendar, like Recently added.
    func opener(eventID: String, in destination: Destination, title: String) -> (() -> Void)? {
        guard let url = RecentlyAdded.link(eventID: eventID, destination: destination) else { return nil }
        return { [weak self] in
            self?.lastOpened = url
            if self?.openLinks == true, !NSWorkspace.shared.open(url) {
                self?.bubble.show(.failure, "Couldn't open “\(title)”", detail: "It's in \(destination.calendarName); open it from your calendar.", actions: [])
            }
        }
    }

    /// A command's bubble: the moved event, or a deleted one's day (Google), or Calendar (Apple has no link for a day).
    private func opener(_ done: CommandRunner.Done) -> (() -> Void)? {
        switch done.kind {
        case .moved(_, let new):
            return opener(eventID: new.id, in: new.destination, title: new.title)
        case .deleted(let old):
            let url = RecentlyAdded.dayLink(old.start, provider: old.destination.provider)
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal")
            return { [weak self] in
                self?.lastOpened = url
                if self?.openLinks == true, let url { NSWorkspace.shared.open(url) }
            }
        }
    }

    /// Self-check: what the last bubble click opened, and whether clicks really open things (off in the self-check).
    private(set) var lastOpened: URL?
    var openLinks = true

    // MARK: History

    /// A command's bubble title → its History entry, so the bubble's Undo marks it undone there too.
    private var commandHistory: [String: UUID] = [:]

    /// "CS 101 · Winter 2027": the first line of what was captured or typed, else the event's title.
    static func source(_ text: String, or title: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? title
        return line.count > 60 ? String(line.prefix(57)) + "…" : line
    }

    static func historyItem(_ item: OutboxItem, eventID: String) -> HistoryEntry.Item {
        let d = item.draft
        let cal = Calendar.current
        let start = d.start ?? Date()
        var end = d.end ?? start
        if d.isAllDay { end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(start, end)))! }  // as calendars report it
        let event = CalendarEvent(id: eventID, destination: item.destination, title: d.calendarTitle, location: d.location,
                                  start: d.isAllDay ? cal.startOfDay(for: start) : start, end: end, isAllDay: d.isAllDay,
                                  isRecurring: d.repeats != nil, handle: eventID)
        return HistoryEntry.Item(event: event, draft: d)
    }

    enum UndoChoice { case all, skipChanged, cancel }
    /// Self-check: the last History undo's bubble title.
    private(set) var lastHistoryUndo: String?

    /// History's "Undo this batch": events changed since are only undone if you say so (`ask`).
    func undoBatch(_ id: UUID, ask: @escaping (BatchUndo.Check) -> UndoChoice) {
        guard let entry = batchHistory.entry(id), entry.undoneAt == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let check = try await BatchUndo.check(entry, editor: self)
                var items = check.ready
                if !check.changed.isEmpty {
                    switch ask(check) {
                    case .cancel: return
                    case .all: items += check.changed
                    case .skipChanged: break
                    }
                }
                let result = await BatchUndo.undo(entry, items: items, editor: self)
                for item in result.done where entry.kind == .added {
                    if let d = item.draft { self.history.remove(d, in: item.event.destination) }
                    self.recent.remove(eventID: item.event.id, in: item.event.destination)
                }
                // Skipped changed ones keep the batch's Undo (they can still be undone later).
                if result.failed.isEmpty, items.count == check.ready.count + check.changed.count { self.batchHistory.markUndone(id) }
                self.changed()
                let n = result.done.count
                let verb = entry.kind == .added ? "Removed" : entry.kind == .moved ? "Moved back" : "Put back"
                let title = result.failed.isEmpty
                    ? (n == 0 ? "Nothing to undo" : "\(verb) \(n == 1 ? "“\(result.done[0].event.title)”" : "\(n) events")")
                    : "Couldn't undo \(result.failed.count) of \(items.count)"
                var detail: [String] = []
                if !check.gone.isEmpty { detail.append("\(check.gone.count) already \(entry.kind == .deleted ? "back" : "gone")") }
                if items.count < check.ready.count + check.changed.count { detail.append("\(check.changed.count) changed since: left as they are") }
                if let reason = result.failed.first?.1 { detail.append(reason) }
                self.lastHistoryUndo = title
                self.bubble.show(result.failed.isEmpty ? .success : .failure, title, detail: detail.isEmpty ? nil : detail.joined(separator: " · "),
                                 actions: result.failed.isEmpty ? [] : [.init("Try again") { [weak self] in self?.undoBatch(id, ask: ask) }],
                                 autoHide: result.failed.isEmpty ? 3 : nil)
            } catch {
                self.lastHistoryUndo = "Couldn't undo"
                self.bubble.show(.failure, "Couldn't undo “\(entry.summary)”", detail: error.localizedDescription, actions: [
                    .init("Try again") { [weak self] in self?.undoBatch(id, ask: ask) },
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

// MARK: Routing /move and /delete to the event's own calendar service
extension AppModel {
    func move(_ event: CalendarEvent, start: Date, end: Date, isAllDay: Bool) async throws -> CalendarEvent {
        if let testEditor { return try await testEditor.move(event, start: start, end: end, isAllDay: isAllDay) }
        switch event.destination.provider {
        case .google: return try await google.move(event, start: start, end: end, isAllDay: isAllDay)
        case .apple: return try await apple.move(event, start: start, end: end, isAllDay: isAllDay)
        }
    }

    func delete(_ event: CalendarEvent) async throws {
        if let testEditor { return try await testEditor.delete(event) }
        switch event.destination.provider {
        case .google: try await google.delete(event)
        case .apple: try await apple.delete(event)
        }
    }

    func current(_ event: CalendarEvent) async throws -> CalendarEvent? {
        if let testCurrent { return try await testCurrent(event) }
        switch event.destination.provider {
        case .google: return try await google.current(event)
        case .apple: return try await apple.current(event)
        }
    }

    /// An event Speedate added (a repeating one as a whole series), as the bubble's Undo removes it.
    func deleteAdded(_ event: CalendarEvent) async throws {
        if let testDeleteAdded { return try await testDeleteAdded(event) }
        switch event.destination.provider {
        case .google: try await google.delete(eventID: event.id, calendarID: event.destination.calendarID)
        case .apple: try apple.delete(eventID: event.id)
        }
    }

    func restore(_ event: CalendarEvent) async throws -> CalendarEvent {
        if let testEditor { return try await testEditor.restore(event) }
        switch event.destination.provider {
        case .google: return try await google.restore(event)
        case .apple: return try await apple.restore(event)
        }
    }
}
