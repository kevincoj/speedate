import XCTest
@testable import SpeedateCore

/// A pretend calendar whose connection and sign-in can be switched off.
final class FakeCalendar: EventSending {
    var online = true
    var signedIn = true
    var rejects = false
    /// Simulates a reply lost after Google already saved the event.
    var loseNextReply = false
    private(set) var saved: [String: OutboxItem] = [:]
    private(set) var attempts = 0

    func send(_ item: OutboxItem) async -> SendResult {
        attempts += 1
        guard online else { return .offline("No internet connection") }
        guard signedIn else { return .needsSignIn("Google sign-in expired") }
        if rejects { return .failed("Calendar not found") }
        if saved[item.remoteEventID] == nil {
            saved[item.remoteEventID] = item
            if loseNextReply { loseNextReply = false; return .offline("Connection lost") }
            return .sent(eventID: item.remoteEventID)
        }
        // Same event ID again (Google answers 409): already there, so it counts as sent, not a duplicate.
        return .sent(eventID: item.remoteEventID)
    }
}

@MainActor
final class OutboxTests: XCTestCase {
    var file: URL!

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory
            .appendingPathComponent("speedate-outbox-\(UUID().uuidString)/outbox.json")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    private func item(_ text: String = "PS6 due thu 11:59pm") -> OutboxItem {
        let draft = QuickAddParser().parse(text)
        return OutboxItem(draft: draft, sourceText: text,
                          destination: Destination(provider: .google, calendarID: "cal123", calendarName: "Speedate"))
    }

    func testUnreadableOutboxIsSetAsideNotWiped() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data(#"[{"from": "a future version", "unknown": true}]"#.utf8)
        try damaged.write(to: file)

        let outbox = Outbox(fileURL: file)
        XCTAssertTrue(outbox.items.isEmpty)
        XCTAssertNotNil(outbox.loadProblem, "you're told the waiting events couldn't be read")
        let kept = try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("outbox-unreadable-") }
        XCTAssertEqual(kept.count, 1, "the unreadable file is kept aside")
        XCTAssertEqual(try Data(contentsOf: kept[0]), damaged, "with its contents untouched")

        // Saving a new event doesn't touch the set-aside copy.
        try outbox.add(item())
        XCTAssertEqual(try Data(contentsOf: kept[0]), damaged)
    }

    func testNoOutboxFileIsNotAProblem() {
        XCTAssertNil(Outbox(fileURL: file).loadProblem)
    }

    func testOfflineEventSurvivesQuitAndIsSentWhenBackOnline() async throws {
        let google = FakeCalendar()
        google.online = false

        let outbox = Outbox(fileURL: file)
        let added = try outbox.add(item())
        await outbox.send(added.id, using: google)
        XCTAssertEqual(outbox.items.first?.state, .pending)
        XCTAssertEqual(outbox.items.first?.lastError, "No internet connection")

        // Quit and reopen: a new Outbox reads the same file.
        let reopened = Outbox(fileURL: file)
        XCTAssertEqual(reopened.items.count, 1)
        XCTAssertEqual(reopened.items.first?.draft, added.draft, "the event comes back exactly as confirmed")
        XCTAssertEqual(reopened.items.first?.sourceText, "PS6 due thu 11:59pm")

        // Back online: the automatic retry sends it and clears it, also on disk.
        google.online = true
        await reopened.retry(using: google)
        XCTAssertTrue(reopened.items.isEmpty)
        XCTAssertEqual(google.saved.count, 1)
        XCTAssertTrue(Outbox(fileURL: file).items.isEmpty)
    }

    func testSignedOutEventWaitsForSignInEvenAcrossQuit() async throws {
        let google = FakeCalendar()
        google.signedIn = false
        let outbox = Outbox(fileURL: file)
        let added = try outbox.add(item())
        await outbox.send(added.id, using: google)
        XCTAssertEqual(outbox.items.first?.state, .waitingForSignIn)

        let reopened = Outbox(fileURL: file)
        // Network-triggered retries leave it alone while signed out…
        await reopened.retry(using: google)
        XCTAssertEqual(google.attempts, 1)
        // …and signing in sends it.
        google.signedIn = true
        await reopened.retry(states: [.pending, .waitingForSignIn], using: google)
        XCTAssertTrue(reopened.items.isEmpty)
        XCTAssertEqual(google.saved.count, 1)
    }

    func testRejectedEventIsKeptAndOnlyRetriedWhenAsked() async throws {
        let google = FakeCalendar()
        google.rejects = true
        let outbox = Outbox(fileURL: file)
        let added = try outbox.add(item())
        await outbox.send(added.id, using: google)
        XCTAssertEqual(outbox.items.first?.state, .failed)

        await outbox.retry(using: google)  // automatic retry skips it
        XCTAssertEqual(google.attempts, 1)

        google.rejects = false
        await outbox.send(added.id, using: google)  // "Retry" button
        XCTAssertTrue(outbox.items.isEmpty)
    }

    func testLostReplyDoesNotCreateADuplicate() async throws {
        let google = FakeCalendar()
        google.loseNextReply = true
        let outbox = Outbox(fileURL: file)
        let added = try outbox.add(item())
        await outbox.send(added.id, using: google)
        XCTAssertEqual(outbox.items.count, 1, "looks unsent, so it's kept")
        await outbox.retry(using: google)
        XCTAssertTrue(outbox.items.isEmpty)
        XCTAssertEqual(google.saved.count, 1, "same event ID on retry, so only one event exists")
    }

    func testEventIsOnDiskBeforeAnySendIsTried() throws {
        let outbox = Outbox(fileURL: file)
        try outbox.add(item("dinner fri 7pm"))
        XCTAssertEqual(Outbox(fileURL: file).items.first?.sourceText, "dinner fri 7pm")
    }

    func testRemoteIDIsValidForGoogle() {
        let id = item().remoteEventID
        XCTAssertEqual(id.count, 32)
        XCTAssertTrue(id.allSatisfy { "0123456789abcdefghijklmnopqrstuv".contains($0) })
    }
}

final class GoogleEventJSONTests: XCTestCase {
    let la = TimeZone(identifier: "America/Los_Angeles")!

    func testTimedEvent() throws {
        var d = EventDraft()
        d.title = "Dinner"
        d.location = "Royce Hall"
        d.notes = "dinner fri 7pm royce hall"
        d.start = ISO8601DateFormatter().date(from: "2026-12-05T03:00:00Z")  // Fri Dec 4, 7 PM LA
        d.end = d.start!.addingTimeInterval(3600)
        let body = try XCTUnwrap(GoogleEventJSON.body(for: d, eventID: "abc123", timeZone: la))
        XCTAssertEqual(body["summary"] as? String, "Dinner")
        XCTAssertEqual(body["location"] as? String, "Royce Hall")
        XCTAssertEqual(body["description"] as? String, "dinner fri 7pm royce hall")
        XCTAssertEqual((body["start"] as? [String: String])?["dateTime"], "2026-12-04T19:00:00-08:00")
        XCTAssertEqual((body["end"] as? [String: String])?["dateTime"], "2026-12-04T20:00:00-08:00")
        XCTAssertEqual((body["start"] as? [String: String])?["timeZone"], "America/Los_Angeles")
    }

    func testAllDayEndIsTheNextDay() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = la
        var d = EventDraft()
        d.title = "Midterm"
        d.isAllDay = true
        d.start = cal.date(from: DateComponents(year: 2026, month: 12, day: 10))
        d.end = d.start
        let body = try XCTUnwrap(GoogleEventJSON.body(for: d, eventID: "abc123", timeZone: la))
        XCTAssertEqual((body["start"] as? [String: String])?["date"], "2026-12-10")
        XCTAssertEqual((body["end"] as? [String: String])?["date"], "2026-12-11")
        XCTAssertNil(body["location"])
    }

    func testNoDateGivesNoBody() {
        XCTAssertNil(GoogleEventJSON.body(for: EventDraft(), eventID: "x"))
    }
}
