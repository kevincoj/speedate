import AppKit
import CryptoKit
import Foundation
import Network
import Security

/// The client ID/secret from Speedate/GoogleOAuth.plist (git-ignored; never committed).
struct GoogleOAuthConfig {
    let clientID: String
    let clientSecret: String

    /// nil when the file is missing or still has the placeholders.
    static func load() -> GoogleOAuthConfig? {
        guard let url = Bundle.main.url(forResource: "GoogleOAuth", withExtension: "plist"),
              let dict = NSDictionary(contentsOf: url) as? [String: Any],
              let id = dict["ClientID"] as? String, let secret = dict["ClientSecret"] as? String,
              id.hasSuffix(".apps.googleusercontent.com"), !id.hasPrefix("PASTE-"), !secret.hasPrefix("PASTE-"), !secret.isEmpty
        else { return nil }
        return GoogleOAuthConfig(clientID: id, clientSecret: secret)
    }
}

enum GoogleAuthError: LocalizedError {
    case notConfigured
    case signedOut
    case cancelled
    case timedOut
    case denied(String)
    case invalidResponse
    case network(URLError)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Google sign-in isn't set up yet (Speedate/GoogleOAuth.plist)."
        case .signedOut: return "Not signed in to Google."
        case .cancelled: return "Sign-in was cancelled."
        case .timedOut: return "Sign-in took too long. Try again."
        case .denied(let reason): return "Google didn't allow the sign-in (\(reason))."
        case .invalidResponse: return "Google sent an unexpected answer."
        case .network(let e): return e.localizedDescription
        }
    }
}

/// Google sign-in for a desktop app: browser + PKCE + a one-time listener on 127.0.0.1.
/// Only the refresh token is stored, and only in the macOS Keychain.
@MainActor
final class GoogleAuth {
    static let scopes = [
        "https://www.googleapis.com/auth/calendar.calendarlist.readonly",
        "https://www.googleapis.com/auth/calendar.events.owned",
    ]

    nonisolated static let keychainService = "dev.speedate.google-oauth"
    /// The README demo's own throwaway account (scripts/demo-sign-in.sh); never used in normal use.
    nonisolated static let demoKeychainService = "dev.speedate.google-oauth.demo"

    let config: GoogleOAuthConfig?
    private let keychain: KeychainItem
    private var accessToken: (value: String, expires: Date)?
    private var pendingReceiver: LoopbackReceiver?
    /// Where Google's sign-in page opens (the default browser; the demo uses its own Chrome window).
    var openSignInPage: (URL) -> Void = { NSWorkspace.shared.open($0) }

    init(config: GoogleOAuthConfig? = GoogleOAuthConfig.load(), keychainService: String = GoogleAuth.keychainService) {
        self.config = config
        keychain = KeychainItem(service: keychainService, account: "refresh-token")
    }

    var isConfigured: Bool { config != nil }
    var isSignedIn: Bool { keychain.read() != nil }

    // MARK: Sign in / out

    func signIn() async throws {
        guard let config else { throw GoogleAuthError.notConfigured }
        pendingReceiver?.cancel()
        let receiver = LoopbackReceiver()
        pendingReceiver = receiver
        defer { pendingReceiver = nil }

        let port = try await receiver.start()
        let redirect = "http://127.0.0.1:\(port)/"
        let verifier = PKCE.verifier()
        let state = PKCE.verifier(length: 32)

        var auth = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        auth.queryItems = [
            .init(name: "client_id", value: config.clientID),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: Self.scopes.joined(separator: " ")),
            .init(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
        ]
        openSignInPage(auth.url!)

        let code = try await receiver.waitForCode(expectedState: state, timeout: 300)
        let tokens = try await tokenRequest([
            "code": code,
            "client_id": config.clientID,
            "client_secret": config.clientSecret,
            "code_verifier": verifier,
            "redirect_uri": redirect,
            "grant_type": "authorization_code",
        ])
        guard let refresh = tokens.refreshToken else { throw GoogleAuthError.invalidResponse }
        try keychain.write(refresh)
        accessToken = (tokens.accessToken, Date().addingTimeInterval(tokens.expiresIn - 60))
    }

    func signOut() async {
        if let refresh = keychain.read() {
            var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = "token=\(refresh)".data(using: .utf8)
            _ = try? await URLSession.shared.data(for: req)  // best effort; the local copy is deleted either way
        }
        keychain.delete()
        accessToken = nil
    }

    /// Forgets the sign-in on this Mac only, without revoking it at Google. Revoking ends every sign-in of that account
    /// with this app, so the demo uses this when it refuses an account that may be the one Speedate normally uses.
    func forgetLocally() {
        keychain.delete()
        accessToken = nil
    }

    func cancelSignIn() { pendingReceiver?.cancel() }

    // MARK: Access tokens

    /// A valid access token, refreshing it if needed. Throws `.signedOut` when the sign-in has expired or was revoked.
    func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let token = accessToken, token.expires > Date() { return token.value }
        guard let config else { throw GoogleAuthError.notConfigured }
        guard let refresh = keychain.read() else { throw GoogleAuthError.signedOut }
        do {
            let tokens = try await tokenRequest([
                "client_id": config.clientID,
                "client_secret": config.clientSecret,
                "refresh_token": refresh,
                "grant_type": "refresh_token",
            ])
            accessToken = (tokens.accessToken, Date().addingTimeInterval(tokens.expiresIn - 60))
            return tokens.accessToken
        } catch GoogleAuthError.denied(let reason) where reason == "invalid_grant" {
            // Expired (7 days in Testing), revoked, or replaced. Sign in again.
            keychain.delete()
            accessToken = nil
            throw GoogleAuthError.signedOut
        }
    }

    private struct Tokens {
        var accessToken: String
        var refreshToken: String?
        var expiresIn: TimeInterval
    }

    private func tokenRequest(_ form: [String: String]) async throws -> Tokens {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\(Self.formEncode($0.value))" }.joined(separator: "&").data(using: .utf8)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch let e as URLError {
            throw GoogleAuthError.network(e)
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200, let access = json["access_token"] as? String else {
            throw GoogleAuthError.denied(json["error"] as? String ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return Tokens(accessToken: access, refreshToken: json["refresh_token"] as? String,
                      expiresIn: (json["expires_in"] as? Double) ?? 3600)
    }

    private static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

// MARK: - PKCE

enum PKCE {
    static func verifier(length: Int = 64) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in chars.randomElement(using: &rng)! })
    }

    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Loopback receiver

/// Listens on 127.0.0.1 (this Mac only, not other devices) for Google's one redirect, then stops.
final class LoopbackReceiver: @unchecked Sendable {
    private var listener: NWListener?
    private var continuation: CheckedContinuation<String, Error>?
    private var expectedState = ""
    private let queue = DispatchQueue(label: "speedate.oauth-loopback")

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            let once = ResumeOnce()  // state updates arrive on one serial queue; resume only the first time
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { cont.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let e):
                    if once.claim() { cont.resume(throwing: e) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func waitForCode(expectedState: String, timeout: TimeInterval) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                self.expectedState = expectedState
                self.continuation = cont
                self.queue.asyncAfter(deadline: .now() + timeout) { self.finish(.failure(GoogleAuthError.timedOut)) }
            }
        }
    }

    func cancel() {
        queue.async { self.finish(.failure(GoogleAuthError.cancelled)) }
    }

    private func finish(_ result: Result<String, Error>) {
        listener?.cancel()
        listener = nil
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(with: result)
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let items = URLComponents(string: "http://127.0.0.1\(path)")?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

            let message: String
            if let error = value("error") {
                message = "Sign-in didn't finish (\(error)). You can close this tab."
                self.finish(.failure(GoogleAuthError.denied(error)))
            } else if let code = value("code"), value("state") == self.expectedState {
                message = "Signed in to Speedate. You can close this tab."
                self.finish(.success(code))
            } else {
                message = "Waiting for Google sign-in…"  // e.g. a favicon request; keep listening
            }
            let html = "<!doctype html><meta charset=utf-8><title>Speedate</title><body style=\"font:16px -apple-system;margin:15vh auto;max-width:28em;text-align:center\"><p>\(message)</p>"
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            conn.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in conn.cancel() })
        }
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

// MARK: - Keychain

/// One secret in the login Keychain (generic password).
struct KeychainItem {
    let service: String
    let account: String

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func write(_ value: String) throws {
        delete()
        var q = query
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "Couldn't save the Google sign-in to the Keychain (\(status))."])
        }
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
