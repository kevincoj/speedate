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
        let (data, _) = try await request("GET", url.url!)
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

    func send(_ item: OutboxItem) async -> SendResult {
        guard let body = GoogleEventJSON.body(for: item.draft, eventID: item.remoteEventID),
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
