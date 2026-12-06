import Foundation

/// Accuracy step 4 (owner's plan 2026-12-05): every batch of adds, moves and deletes, with "Undo this batch" that works
/// days later. Kept 60 days, only on this Mac (Application Support/Speedate/history.json). Replaces the 10-minute
/// "Undo delete" menu item. Titles, times, places and calendars only; a deleted event also keeps its notes.
public struct HistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case added, moved, deleted }
    public struct Item: Codable, Equatable, Sendable {
        /// Added: the event as added. Moved: where it went. Deleted: the event as it was.
        public var event: CalendarEvent
        /// Moved: where it was.
        public var before: CalendarEvent?
        /// Added: the draft, so Undo can forget its "already added" fingerprint.
        public var draft: EventDraft?
        public init(event: CalendarEvent, before: CalendarEvent? = nil, draft: EventDraft? = nil) {
            self.event = event
            self.before = before
            self.draft = draft
        }
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    /// Where it came from: the capture's or typed text's first line, or the event's title.
    public var source: String
    public var items: [Item]
    public var undoneAt: Date?

    public init(id: UUID = UUID(), date: Date, kind: Kind, source: String, items: [Item]) {
        self.id = id
        self.date = date
        self.kind = kind
        self.source = source
        self.items = items
    }

    /// "Added 4 events", "Added “Quiz 1”", "Moved “Review”", "Deleted 2 events".
    public var summary: String {
        let verb = kind == .added ? "Added" : kind == .moved ? "Moved" : "Deleted"
        return items.count == 1 ? "\(verb) “\(items[0].event.title)”" : "\(verb) \(items.count) events"
    }

    /// The calendars it touched, by name.
    public var calendars: String {
        var seen: [String] = []
        for i in items where !seen.contains(i.event.destination.calendarName) { seen.append(i.event.destination.calendarName) }
        return seen.joined(separator: ", ")
    }
}

@MainActor
public final class BatchHistory {
    public static let days = 60
    private let fileURL: URL?
    public private(set) var entries: [HistoryEntry] = []

    /// `fileURL: nil` keeps it in memory only (tests, self-check).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            entries = saved
        }
    }

    nonisolated public static var defaultFileURL: URL {
        Outbox.defaultFileURL.deletingLastPathComponent().appendingPathComponent("history.json")
    }

    /// Newest first; anything older than 60 days goes.
    /// No captured text or event notes are kept, except a deleted event's (needed to put it back). Review 2026-12-06.
    public func add(_ entry: HistoryEntry, now: Date = Date()) {
        guard !entry.items.isEmpty else { return }
        var entry = entry
        for i in entry.items.indices {
            entry.items[i].draft?.notes = ""
            entry.items[i].before?.notes = ""
            if entry.kind != .deleted { entry.items[i].event.notes = "" }
        }
        entries.insert(entry, at: 0)
        prune(now: now)
    }

    public func prune(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(Self.days) * 86_400)
        entries.removeAll { $0.date < cutoff }
        save()
    }

    public func markUndone(_ id: UUID, at date: Date = Date()) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].undoneAt = date
        save()
    }

    public func entry(_ id: UUID) -> HistoryEntry? { entries.first { $0.id == id } }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            // Losing this only loses the list; the calendar itself is untouched.
        }
    }
}

/// What History's Undo needs from a calendar service besides /move and /delete.
public protocol HistoryEditing: CalendarEditing {
    /// The event as it is now; nil when it's gone.
    func current(_ event: CalendarEvent) async throws -> CalendarEvent?
    /// Removes an event Speedate added (a repeating one as a whole series).
    func deleteAdded(_ event: CalendarEvent) async throws
}

public enum BatchUndo {
    public struct Check: Equatable {
        /// Still as Speedate left them: undone without asking.
        public var ready: [HistoryEntry.Item] = []
        /// Changed since (moved, renamed): undone only with "Undo anyway".
        public var changed: [HistoryEntry.Item] = []
        /// Already gone (added or moved ones) or already back (deleted ones): nothing to do.
        public var gone: [HistoryEntry.Item] = []
    }

    /// Looks at each event as it is now.
    public static func check(_ entry: HistoryEntry, editor: HistoryEditing, calendar: Calendar = .current) async throws -> Check {
        var out = Check()
        for item in entry.items {
            let now = try await editor.current(item.event)
            switch entry.kind {
            case .added, .moved:
                guard let now else { out.gone.append(item); continue }
                if differs(now, item.event, calendar: calendar) { out.changed.append(item) } else { out.ready.append(item) }
            case .deleted:
                if now == nil { out.ready.append(item) } else { out.gone.append(item) }
            }
        }
        return out
    }

    /// Undoes the given items; returns what couldn't be undone and why.
    public static func undo(_ entry: HistoryEntry, items: [HistoryEntry.Item], editor: HistoryEditing) async -> (done: [HistoryEntry.Item], failed: [(HistoryEntry.Item, String)]) {
        var done: [HistoryEntry.Item] = []
        var failed: [(HistoryEntry.Item, String)] = []
        for item in items {
            do {
                switch entry.kind {
                case .added:
                    try await editor.deleteAdded(item.event)
                case .moved:
                    guard let before = item.before else { continue }
                    let now = try await editor.current(item.event) ?? item.event
                    _ = try await editor.move(now, start: before.start, end: before.end, isAllDay: before.isAllDay)
                case .deleted:
                    _ = try await editor.restore(item.event)
                }
                done.append(item)
            } catch {
                failed.append((item, error.localizedDescription))
            }
        }
        return (done, failed)
    }

    /// Renamed, moved or given another place since (notes and guests don't count).
    static func differs(_ a: CalendarEvent, _ b: CalendarEvent, calendar: Calendar) -> Bool {
        func norm(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        if norm(a.title) != norm(b.title) || norm(a.location) != norm(b.location) || a.isAllDay != b.isAllDay { return true }
        if a.isAllDay { return !calendar.isDate(a.start, inSameDayAs: b.start) }
        return abs(a.start.timeIntervalSince(b.start)) > 59 || abs(a.end.timeIntervalSince(b.end)) > 59
    }
}
