import Foundation

/// Runs a confirmed "/move" or "/delete", undoes it, and keeps "Undo delete" in the menu for 10 minutes
/// (in memory only), since Enter to pick then Enter to confirm makes a quick accidental delete possible.
@MainActor
public final class CommandRunner {
    public static let undoDeleteMinutes = 10.0

    public struct Done: Equatable {
        public enum Kind: Equatable {
            case moved(old: CalendarEvent, new: CalendarEvent)
            case deleted(CalendarEvent)
        }
        public let id = UUID()
        public let kind: Kind
        /// Its line in Recently added before the command, to put back on Undo.
        let previousEntry: RecentlyAdded.Event?

        public var bubbleTitle: String {
            switch kind {
            case .moved(_, let e): return "Moved “\(e.title)”"
            case .deleted(let e): return "Deleted “\(e.title)”"
            }
        }

        /// "Fri Oct 9, 3:00 PM": where it went, or when the deleted one was.
        public func bubbleDetail(calendar: Calendar = .current) -> String {
            let e: CalendarEvent
            switch kind {
            case .moved(_, let new): e = new
            case .deleted(let old): e = old
            }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.dateFormat = e.isAllDay ? "EEE MMM d" : "EEE MMM d, h:mm a"
            return f.string(from: e.start)
        }
    }

    private let editor: CalendarEditing
    private var lastDelete: (done: Done, at: Date)?
    private var undone: Set<UUID> = []

    public init(editor: CalendarEditing) { self.editor = editor }

    // MARK: Doing it

    /// Changes the calendar. Call `record` afterwards for Recently added.
    public func perform(_ request: SlashRequest, now: Date, recent: RecentlyAdded) async throws -> Done {
        switch request {
        case .move(let event, let start, let end, let isAllDay):
            let moved = try await editor.move(event, start: start, end: end, isAllDay: isAllDay)
            return Done(kind: .moved(old: event, new: moved), previousEntry: recent.entry(eventID: event.id, in: event.destination))
        case .delete(let event):
            try await editor.delete(event)
            let done = Done(kind: .deleted(event), previousEntry: recent.entry(eventID: event.id, in: event.destination))
            lastDelete = (done, now)
            return done
        }
    }

    /// Recently added after a command: a moved event goes to the top with its new time; a deleted one goes.
    public func record(_ done: Done, in recent: inout RecentlyAdded) {
        switch done.kind {
        case .moved(let old, let new):
            recent.remove(eventID: old.id, in: old.destination)
            recent.insert(RecentlyAdded.Event(new))
        case .deleted(let old):
            recent.remove(eventID: old.id, in: old.destination)
        }
    }

    /// Both steps (tests).
    public func run(_ request: SlashRequest, now: Date, recent: inout RecentlyAdded) async throws -> Done {
        let done = try await perform(request, now: now, recent: recent)
        record(done, in: &recent)
        return done
    }

    // MARK: Undo

    /// Puts things back. Returns nil if this was already undone (e.g. from the menu).
    public func revert(_ done: Done) async throws -> CalendarEvent? {
        guard !undone.contains(done.id) else { return nil }
        let back: CalendarEvent
        switch done.kind {
        case .moved(let old, let new):
            back = try await editor.move(new, start: old.start, end: old.end, isAllDay: old.isAllDay)
        case .deleted(let old):
            back = try await editor.restore(old)
        }
        undone.insert(done.id)
        if lastDelete?.done.id == done.id { lastDelete = nil }
        return back
    }

    /// Recently added after Undo: the line it had before, if it had one.
    public func recordUndo(_ done: Done, restored: CalendarEvent, in recent: inout RecentlyAdded) {
        if case .moved(_, let new) = done.kind { recent.remove(eventID: new.id, in: new.destination) }
        guard var previous = done.previousEntry else { return }
        previous.eventID = restored.id
        recent.insert(previous)
    }

    public func undo(_ done: Done, recent: inout RecentlyAdded) async throws {
        guard let restored = try await revert(done) else { return }
        recordUndo(done, restored: restored, in: &recent)
    }

    // MARK: "Undo delete" in the menu

    /// The menu's item, for 10 minutes after a delete.
    public func undoDeleteItem(now: Date) -> String? {
        guard let last = lastDelete, now.timeIntervalSince(last.at) <= Self.undoDeleteMinutes * 60,
              case .deleted(let e) = last.done.kind else { return nil }
        return "Undo delete “\(e.title)”"
    }

    public var lastDeleteDone: Done? { lastDelete?.done }

    public func undoLastDelete(now: Date, recent: inout RecentlyAdded) async throws {
        guard undoDeleteItem(now: now) != nil, let done = lastDelete?.done else { return }
        try await undo(done, recent: &recent)
    }
}

extension RecentlyAdded.Event {
    init(_ e: CalendarEvent) {
        self.init(eventID: e.id, title: e.title, start: e.start, end: e.end, isAllDay: e.isAllDay, isDeadline: false, destination: e.destination)
    }
}
