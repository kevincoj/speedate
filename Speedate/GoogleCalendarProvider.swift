import Foundation
import SpeedateCore

struct CalendarInfo: Identifiable, Hashable {
    let id: String
    let name: String
    let isPrimary: Bool
}

/// Saves straight to Google Calendar with the signed-in account.
@MainActor
final class GoogleCalendarClient {
    let auth: GoogleAuth
    private let base = URL(string: "https://www.googleapis.com/calendar/v3")!

    init(auth: GoogleAuth) {
        self.auth = auth
    }

    /// Calendars you own (the only ones Speedate may add to), plus the account's email from the primary calendar.
    func listCalendars() async throws -> (calendars: [CalendarInfo], email: String?) {
        var url = URLComponents(url: base.appendingPathComponent("users/me/calendarList"), resolvingAgainstBaseURL: false)!
        url.queryItems = [.init(name: "minAccessRole", value: "owner"), .init(name: "maxResults", value: "250")]
        let (data, status) = try await request("GET", url.url!)
        try Self.check(status, data, doing: "list your calendars")
        let items = ((try JSONSerialization.jsonObject(with: data)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        let calendars = items.compactMap { item -> CalendarInfo? in
            guard let id = item["id"] as? String else { return nil }
            let name = (item["summaryOverride"] as? String) ?? (item["summary"] as? String) ?? id
            return CalendarInfo(id: id, name: name, isPrimary: item["primary"] as? Bool ?? false)
        }
        // The primary calendar's ID is the account's email address.
        return (calendars.sorted { ($0.isPrimary ? 0 : 1, $0.name) < ($1.isPrimary ? 0 : 1, $1.name) },
                calendars.first { $0.isPrimary }?.id)
    }

    /// The calendar picker's list: only calendars you own (as /move searches), main calendar first, with their colours.
    func ownedChoices() async throws -> [CalendarChoice] {
        let (data, status) = try await request("GET", url(GoogleEventRequests.calendarList))
        try Self.check(status, data, doing: "list your calendars")
        let items = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        let primary = items.first { $0["primary"] as? Bool == true }?["id"] as? String
        return try GoogleEventRequests.ownedCalendars(data)
            .sorted { ($0.id == primary ? 0 : 1, $0.name.lowercased()) < ($1.id == primary ? 0 : 1, $1.name.lowercased()) }
            .map { CalendarChoice(destination: Destination(provider: .google, calendarID: $0.id, calendarName: $0.name), colorHex: $0.color) }
    }

    func send(_ item: OutboxItem) async -> SendResult {
        guard let body = GoogleEventJSON.body(for: item.draft, eventID: item.remoteEventID, dayZone: item.dayZone),
              let json = try? JSONSerialization.data(withJSONObject: body) else {
            return .failed("This event has no date.")
        }
        let url = base.appendingPathComponent("calendars").appendingPathComponent(item.destination.calendarID).appendingPathComponent("events")
        do {
            let (data, status) = try await request("POST", url, body: json)
            if (200..<300).contains(status) {
                let id = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["id"] as? String
                return .sent(eventID: id ?? item.remoteEventID)
            }
            return Self.result(forStatus: status, data: data, item: item)
        } catch let error as GoogleAuthError {
            switch error {
            case .signedOut: return .needsSignIn("Google sign-in has expired. Sign in again to send.")
            case .notConfigured: return .needsSignIn(error.localizedDescription)
            case .network(let e): return .offline(Self.describe(e))
            default: return .offline(error.localizedDescription)
            }
        } catch let e as URLError {
            return .offline(Self.describe(e))
        } catch {
            return .offline(error.localizedDescription)
        }
    }

    func delete(eventID: String, calendarID: String) async throws {
        let url = base.appendingPathComponent("calendars").appendingPathComponent(calendarID)
            .appendingPathComponent("events").appendingPathComponent(eventID)
        let (_, status) = try await request("DELETE", url)
        guard (200..<300).contains(status) || status == 410 || status == 404 else {
            throw NSError(domain: "Speedate", code: status, userInfo: [NSLocalizedDescriptionKey: "Google said \(status) when removing the event."])
        }
    }

    // MARK: /move and /delete (every change: sendUpdates=none, one occurrence only)

    /// Upcoming events in every calendar you own, occurrences one by one.
    func upcoming(_ range: DateInterval) async throws -> [CalendarEvent] {
        // Only calendars you own: shared ones are never requested (owner, 2026-12-02).
        let (listData, listStatus) = try await request("GET", url(GoogleEventRequests.calendarList))
        try Self.check(listStatus, listData, doing: "list your calendars")
        let calendars = try GoogleEventRequests.ownedCalendars(listData)
        var events: [CalendarEvent] = []
        for c in calendars {
            let destination = Destination(provider: .google, calendarID: c.id, calendarName: c.name)
            var token: String?
            repeat {
                let (data, status) = try await request("GET", url(GoogleEventRequests.list(calendarID: c.id, range: range, pageToken: token)))
                try Self.check(status, data, doing: "search “\(c.name)”")
                let page = try GoogleEventRequests.parse(data, destination: destination)
                events += page.events
                token = page.nextPageToken
            } while token != nil
        }
        return events
    }

    /// `--calendar-report`: every calendar in the list, by name only: searched or not, and whether it's yours.
    func calendarReport() async throws -> [String] {
        let (data, status) = try await request("GET", url("users/me/calendarList?maxResults=250"))
        try Self.check(status, data, doing: "list your calendars")
        let owned = try GoogleEventRequests.ownedCalendars(data)
        let items = ((try JSONSerialization.jsonObject(with: data)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return items.map { item in
            let id = item["id"] as? String ?? ""
            let role = item["accessRole"] as? String ?? "?"
            if let c = owned.first(where: { $0.id == id }) { return "searched   yours      \(role)  \(c.name)" }
            let name = (item["summaryOverride"] as? String) ?? (item["summary"] as? String) ?? "?"
            return "left out   not yours  \(role)  \(name.contains("@") ? String(name.prefix { $0 != "@" }) : name)"
        }
    }

    func move(_ event: CalendarEvent, start: Date, end: Date, isAllDay: Bool) async throws -> CalendarEvent {
        let body = try JSONSerialization.data(withJSONObject: GoogleEventRequests.moveBody(start: start, end: end, isAllDay: isAllDay))
        let (data, status) = try await request("PATCH", url(GoogleEventRequests.change(event)), body: body)
        try Self.check(status, data, doing: "move “\(event.title)”")
        var moved = event
        moved.start = start
        moved.end = end
        moved.isAllDay = isAllDay
        return moved
    }

    func delete(_ event: CalendarEvent) async throws {
        let (data, status) = try await request("DELETE", url(GoogleEventRequests.change(event)))
        if status == 410 { return }  // already gone
        try Self.check(status, data, doing: "delete “\(event.title)”")
    }

    /// History: the event as it is now (nil when it's gone or cancelled).
    func current(_ event: CalendarEvent) async throws -> CalendarEvent? {
        let path = "calendars/\(event.destination.calendarID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? event.destination.calendarID)/events/\(event.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? event.id)"
        let (data, status) = try await request("GET", url(path))
        if status == 404 || status == 410 { return nil }
        try Self.check(status, data, doing: "look up “\(event.title)”")
        guard let item = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let wrapped = try JSONSerialization.data(withJSONObject: ["items": [item]])
        return try GoogleEventRequests.parse(wrapped, destination: event.destination).events.first
    }

    /// The same event (or occurrence) back, guests and series included.
    func restore(_ event: CalendarEvent) async throws -> CalendarEvent {
        let body = try JSONSerialization.data(withJSONObject: GoogleEventRequests.restoreBody)
        let (data, status) = try await request("PATCH", url(GoogleEventRequests.change(event)), body: body)
        try Self.check(status, data, doing: "put back “\(event.title)”")
        return event
    }

    private func url(_ pathAndQuery: String) -> URL { URL(string: base.absoluteString + "/" + pathAndQuery)! }

    private static func check(_ status: Int, _ data: Data, doing what: String) throws {
        guard !(200..<300).contains(status) else { return }
        let message = (((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
        let text: String
        switch status {
        case 401: text = "Google sign-in has expired. Sign in again in Settings."
        case 403: text = "Google didn't allow Speedate to \(what)\(message.map { ": \($0)" } ?? ".")"
        case 404: text = "Couldn't find it in Google Calendar any more. Search again."
        case 429, 500...599: text = "Google is busy right now (\(status)). Try again in a moment."
        default: text = "Couldn't \(what): \(message ?? "Google said \(status)")."
        }
        throw NSError(domain: "Speedate", code: status, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private static func result(forStatus status: Int, data: Data, item: OutboxItem) -> SendResult {
        let message = (((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
        switch status {
        case 409:
            // Same event ID already exists: an earlier attempt got through but its reply was lost.
            return .sent(eventID: item.remoteEventID)
        case 401:
            return .needsSignIn("Google sign-in has expired. Sign in again to send.")
        case 403 where (message ?? "").localizedCaseInsensitiveContains("insufficient"):
            return .failed("Speedate doesn't have permission to add to “\(item.destination.calendarName)”. Sign out and in again in Settings.")
        case 404:
            return .failed("Couldn't find the Google calendar “\(item.destination.calendarName)”. Choose a calendar in Settings.")
        case 429, 500...599:
            return .offline("Google is busy right now (\(status)). Will retry.")
        default:
            return .failed("Google didn't accept the event: \(message ?? "error \(status)").")
        }
    }

    private static func describe(_ e: URLError) -> String {
        switch e.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "No internet connection. Will send when you're back online."
        case .timedOut: return "Google didn't answer in time. Will retry."
        default: return "Couldn't reach Google (\(e.localizedDescription)). Will retry."
        }
    }

    /// One authorized call; on 401 it refreshes the access token once and retries.
    private func request(_ method: String, _ url: URL, body: Data? = nil) async throws -> (Data, Int) {
        for attempt in 0..<2 {
            let token = try await auth.validAccessToken(forceRefresh: attempt > 0)
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.httpMethod = method
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                req.httpBody = body
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 && attempt == 0 { continue }
            return (data, status)
        }
        throw GoogleAuthError.signedOut
    }
}
