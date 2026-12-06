import Foundation

/// Where a confirmed event should go.
public struct Destination: Codable, Equatable, Sendable {
    public enum Provider: String, Codable, Sendable { case google, apple }
    public var provider: Provider
    /// Google calendar ID, or the Apple calendar's name.
    public var calendarID: String
    public var calendarName: String

    public init(provider: Provider, calendarID: String, calendarName: String) {
        self.provider = provider
        self.calendarID = calendarID
        self.calendarName = calendarName
    }
}

/// A confirmed event that hasn't reached the calendar yet.
public struct OutboxItem: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Waiting to be sent; retried automatically (offline, server busy).
        case pending
        /// Waiting for Google sign-in; sent automatically after signing in.
        case waitingForSignIn
        /// Needs you (calendar missing, rejected); only retried when you ask.
        case failed
    }

    public var id: UUID
    public var draft: EventDraft
    /// The text as typed, so "Edit" can reopen the popup exactly as it was.
    public var sourceText: String
    public var destination: Destination
    public var createdAt: Date
    public var attempts: Int = 0
    public var state: State = .pending
    public var lastError: String?
    /// The Mac's time zone when it was confirmed: an all-day event is sent as that zone's day, so it stays on its date
    /// if the zone changes before it's sent (nil in older outbox files: today's zone).
    public var timeZone: String?

    public init(id: UUID = UUID(), draft: EventDraft, sourceText: String, destination: Destination, createdAt: Date = Date(),
                timeZone: String? = TimeZone.current.identifier) {
        self.timeZone = timeZone
        self.id = id
        self.draft = draft
        self.sourceText = sourceText
        self.destination = destination
        self.createdAt = createdAt
    }

    /// The zone its all-day days were read in.
    public var dayZone: TimeZone { timeZone.flatMap(TimeZone.init(identifier:)) ?? .current }

    /// A stable ID for the event on Google's side, so a retry after a lost reply can't create a duplicate.
    /// Lowercase hex is valid for Google event IDs (base32hex characters, 5–1024 long).
    public var remoteEventID: String {
        id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
}

public enum SendResult: Equatable, Sendable {
    /// Saved; the calendar's ID for the event (used by Undo).
    case sent(eventID: String)
    /// No connection or a temporary server problem: keep and retry automatically.
    case offline(String)
    /// Google sign-in missing or expired: keep and send after signing in.
    case needsSignIn(String)
    /// Rejected for a reason only you can fix: keep, retry only when asked.
    case failed(String)
}

public protocol EventSending: AnyObject {
    func send(_ item: OutboxItem) async -> SendResult
}

/// Confirmed events are written to disk before any sending is tried, so nothing is lost if the app quits,
/// the Mac is offline, or Google sign-in has expired. Sent events are removed.
@MainActor
public final class Outbox {
    public private(set) var items: [OutboxItem] = []
    private let fileURL: URL
    private var inFlight: Set<UUID> = []

    /// Called after every send attempt (for the bubble and the menu).
    public var onResult: ((OutboxItem, SendResult) -> Void)?

    /// Set when a saved outbox file couldn't be read: it's moved aside (never overwritten) and you're told.
    public private(set) var loadProblem: String?

    public init(fileURL: URL) {
        self.fileURL = fileURL
        guard let data = try? Data(contentsOf: fileURL) else { return }  // no file yet: nothing waiting
        do {
            items = try JSONDecoder.outbox.decode([OutboxItem].self, from: data)
        } catch {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let aside = fileURL.deletingLastPathComponent().appendingPathComponent("outbox-unreadable-\(stamp).json")
            do {
                try FileManager.default.moveItem(at: fileURL, to: aside)
                loadProblem = "Speedate couldn't read the events that were waiting to be sent. They were kept in \(aside.path)."
            } catch {
                loadProblem = "Speedate couldn't read the events that were waiting to be sent (\(fileURL.path))."
            }
        }
    }

    nonisolated public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Speedate/outbox.json")
    }

    public var waitingCount: Int { items.count }

    /// Saves the item to disk. Call `send` afterwards.
    @discardableResult
    public func add(_ item: OutboxItem) throws -> OutboxItem {
        items.append(item)
        do {
            try persist()
        } catch {
            items.removeAll { $0.id == item.id }  // not kept: don't send it later behind your back
            throw error
        }
        return item
    }

    public func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        try? persist()
    }

    public func item(_ id: UUID) -> OutboxItem? { items.first { $0.id == id } }

    /// Tries one item now, whatever its state (the first send, or "Retry").
    public func send(_ id: UUID, using sender: EventSending) async {
        guard let item = item(id), !inFlight.contains(id) else { return }
        inFlight.insert(id)
        let result = await sender.send(item)
        inFlight.remove(id)
        apply(result, to: id)
    }

    /// Automatic retry: tries every item in the given states (by default the ones that can retry on their own).
    public func retry(states: Set<OutboxItem.State> = [.pending], using sender: EventSending) async {
        for item in items where states.contains(item.state) {
            await send(item.id, using: sender)
        }
    }

    private func apply(_ result: SendResult, to id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        item.attempts += 1
        switch result {
        case .sent:
            items.remove(at: index)
        case .offline(let message):
            item.state = .pending
            item.lastError = message
            items[index] = item
        case .needsSignIn(let message):
            item.state = .waitingForSignIn
            item.lastError = message
            items[index] = item
        case .failed(let message):
            item.state = .failed
            item.lastError = message
            items[index] = item
        }
        try? persist()
        onResult?(item, result)
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder.outbox.encode(items)
        try data.write(to: fileURL, options: .atomic)
    }
}

extension JSONEncoder {
    static var outbox: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

extension JSONDecoder {
    static var outbox: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
