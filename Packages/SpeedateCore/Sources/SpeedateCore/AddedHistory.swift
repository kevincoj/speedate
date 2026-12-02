import CryptoKit
import Foundation

/// What Speedate has already added, so capturing the same syllabus twice doesn't add the events twice.
/// Only a fingerprint of each event is kept (title, start and calendar, hashed): no titles or dates are readable
/// from the file, and it never leaves the Mac. Undo removes the fingerprint again.
@MainActor
public final class AddedHistory {
    private let fileURL: URL?
    private var fingerprints: [String] = []
    private var lookup: Set<String> = []
    /// Oldest fingerprints are dropped past this, so the file stays small.
    public static let limit = 5000

    /// `fileURL: nil` keeps it in memory only (tests, self-check).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String].self, from: data) {
            fingerprints = saved
            lookup = Set(saved)
        }
    }

    nonisolated public static var defaultFileURL: URL {
        Outbox.defaultFileURL.deletingLastPathComponent().appendingPathComponent("added.json")
    }

    public func contains(_ draft: EventDraft, in destination: Destination) -> Bool {
        guard let key = Self.fingerprint(draft, destination) else { return false }
        return lookup.contains(key)
    }

    public func record(_ draft: EventDraft, in destination: Destination) {
        guard let key = Self.fingerprint(draft, destination), !lookup.contains(key) else { return }
        fingerprints.append(key)
        lookup.insert(key)
        if fingerprints.count > Self.limit {
            let dropped = fingerprints.prefix(fingerprints.count - Self.limit)
            lookup.subtract(dropped)
            fingerprints.removeFirst(dropped.count)
        }
        save()
    }

    public func remove(_ draft: EventDraft, in destination: Destination) {
        guard let key = Self.fingerprint(draft, destination), lookup.contains(key) else { return }
        lookup.remove(key)
        fingerprints.removeAll { $0 == key }
        save()
    }

    /// Same title (ignoring case and extra spaces), same start, same calendar.
    nonisolated public static func sameEvent(_ a: EventDraft, _ b: EventDraft) -> Bool {
        a.start != nil && a.start == b.start && normalized(a.title) == normalized(b.title)
    }

    nonisolated static func normalized(_ title: String) -> String {
        title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    nonisolated static func fingerprint(_ draft: EventDraft, _ destination: Destination) -> String? {
        guard let start = draft.start else { return nil }
        let text = [normalized(draft.title), String(Int(start.timeIntervalSince1970)),
                    destination.provider.rawValue, destination.calendarID].joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(fingerprints).write(to: fileURL, options: .atomic)
        } catch {
            // Losing this only means a duplicate might not be flagged; the events themselves are safe.
        }
    }
}
