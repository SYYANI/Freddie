import CryptoKit
import Foundation
import Network

/// The reader's own Google Cloud OAuth client ("Desktop app" type). Freddie ships no
/// client of its own: Colab API access is granted to the reader's project.
struct GoogleOAuthClientConfiguration: Equatable, Sendable {
    var clientID: String
    var clientSecret: String

    var isComplete: Bool {
        !clientID.trimmingCharacters(in: .whitespaces).isEmpty
            && !clientSecret.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

struct GoogleOAuthTokens: Equatable, Sendable {
    var accessToken: String
    var expiresAt: Date
    var refreshToken: String?
    var email: String?

    func isFresh(at date: Date = Date(), margin: TimeInterval = 120) -> Bool {
        expiresAt.timeIntervalSince(date) > margin
    }
}

/// Proof Key for Code Exchange (RFC 7636), S256.
struct GoogleOAuthPKCE: Equatable, Sendable {
    let verifier: String
    let challenge: String

    init(verifier: String) {
        self.verifier = verifier
        challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func random() -> GoogleOAuthPKCE {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        return GoogleOAuthPKCE(verifier: base64URL(Data(bytes)))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum GoogleOAuthError: LocalizedError, Equatable {
    case missingClient
    case denied(String)
    case stateMismatch
    case missingCode
    case timedOut
    case listenerFailed(String)
    case tokenRequestFailed(status: Int, message: String)
    case invalidTokenResponse
    case notSignedIn

    var errorDescription: String? {
        switch self {
        case .missingClient:
            return AppLocalization.localized("Enter the OAuth client ID and client secret of your Google Cloud project first.")
        case .denied(let reason):
            return AppLocalization.format("Google sign-in was not completed: %@", reason)
        case .stateMismatch:
            return AppLocalization.localized("The Google sign-in response did not match this request. Try again.")
        case .missingCode:
            return AppLocalization.localized("Google did not return an authorization code.")
        case .timedOut:
            return AppLocalization.localized("Google sign-in timed out. Try again.")
        case .listenerFailed(let reason):
            return AppLocalization.format("Freddie could not wait for the Google sign-in response: %@", reason)
        case .tokenRequestFailed(let status, let message):
            return AppLocalization.format("Google rejected the token request (HTTP %lld): %@", status, message)
        case .invalidTokenResponse:
            return AppLocalization.localized("Google sent a token response Freddie cannot read.")
        case .notSignedIn:
            return AppLocalization.localized("Sign in with Google to use Colab.")
        }
    }
}

/// Google's OAuth 2.0 endpoints for installed apps: loopback redirect plus PKCE.
struct GoogleOAuthClient: Sendable {
    static let authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!
    static let colabScope = "https://www.googleapis.com/auth/colaboratory"
    /// `openid email` only so settings can say which account is connected.
    static let scopes = ["openid", "email", colabScope]

    var configuration: GoogleOAuthClientConfiguration
    var perform: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse) = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GoogleOAuthError.invalidTokenResponse }
        return (data, http)
    }

    func authorizationURL(redirectURI: String, pkce: GoogleOAuthPKCE, state: String) -> URL {
        var components = URLComponents(url: Self.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            // A refresh token, so Colab keeps working after the hour-long access token.
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        return components.url!
    }

    func exchange(code: String, redirectURI: String, pkce: GoogleOAuthPKCE, now: Date = Date()) async throws -> GoogleOAuthTokens {
        try await tokenRequest([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "code_verifier": pkce.verifier,
            "client_id": configuration.clientID,
            "client_secret": configuration.clientSecret,
        ], now: now)
    }

    func refresh(refreshToken: String, now: Date = Date()) async throws -> GoogleOAuthTokens {
        var tokens = try await tokenRequest([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": configuration.clientID,
            "client_secret": configuration.clientSecret,
        ], now: now)
        // Google only sometimes rotates the refresh token.
        tokens.refreshToken = tokens.refreshToken ?? refreshToken
        return tokens
    }

    func revoke(token: String) async {
        var request = URLRequest(url: Self.revokeEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody(["token": token])
        _ = try? await perform(request)
    }

    private func tokenRequest(_ fields: [String: String], now: Date) async throws -> GoogleOAuthTokens {
        var request = URLRequest(url: Self.tokenEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody(fields)
        let (data, response) = try await perform(request)
        let json = try? JSONDecoder().decode(PracticeJSON.self, from: data)
        guard (200..<300).contains(response.statusCode) else {
            let message = json?["error_description"]?.stringValue
                ?? json?["error"]?.stringValue
                ?? String(decoding: data.prefix(200), as: UTF8.self)
            throw GoogleOAuthError.tokenRequestFailed(status: response.statusCode, message: message)
        }
        return try Self.tokens(from: json, now: now)
    }

    static func tokens(from json: PracticeJSON?, now: Date) throws -> GoogleOAuthTokens {
        guard let accessToken = json?["access_token"]?.stringValue, !accessToken.isEmpty else {
            throw GoogleOAuthError.invalidTokenResponse
        }
        let lifetime = json?["expires_in"]?.intValue ?? 3600
        return GoogleOAuthTokens(
            accessToken: accessToken,
            expiresAt: now.addingTimeInterval(TimeInterval(lifetime)),
            refreshToken: json?["refresh_token"]?.stringValue,
            email: json?["id_token"]?.stringValue.flatMap(email(fromIDToken:))
        )
    }

    /// The `email` claim of an ID token. The token came straight from Google's token
    /// endpoint over TLS, so it is only decoded, not verified.
    static func email(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONDecoder().decode(PracticeJSON.self, from: data) else { return nil }
        return json["email"]?.stringValue
    }

    static func formBody(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = fields.sorted { $0.key < $1.key }.map { key, value in
            let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(key)=\(encoded)"
        }
        .joined(separator: "&")
        return Data(body.utf8)
    }
}

/// What Google's redirect carried back to the loopback address.
struct GoogleOAuthCallback: Equatable, Sendable {
    var code: String?
    var state: String?
    var error: String?

    /// Parses the request line of the redirect (`GET /?code=…&state=… HTTP/1.1`).
    /// Nil for requests that are not the redirect, such as `/favicon.ico`.
    init?(requestHead: String) {
        guard let line = requestHead.components(separatedBy: "\r\n").first else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let components = URLComponents(string: "http://127.0.0.1\(parts[1])"),
              components.path == "/" || components.path.isEmpty else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        code = value("code")
        state = value("state")
        error = value("error")
        guard code != nil || error != nil else { return nil }
    }

    func authorizationCode(expectedState: String) throws -> String {
        if let error { throw GoogleOAuthError.denied(error) }
        guard state == expectedState else { throw GoogleOAuthError.stateMismatch }
        guard let code, !code.isEmpty else { throw GoogleOAuthError.missingCode }
        return code
    }
}

/// Waits on `127.0.0.1` for Google's redirect after the reader signs in in their browser.
/// The port is picked by the system; the listener only accepts local connections and
/// stops after the first redirect.
final class GoogleOAuthLoopbackReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.yiyan.ReadPaper.google-oauth")
    private let lock = NSLock()
    private var listener: NWListener?
    private var continuation: CheckedContinuation<GoogleOAuthCallback, Error>?
    private var result: Result<GoogleOAuthCallback, Error>?

    private(set) var port: UInt16 = 0

    var redirectURI: String {
        "http://127.0.0.1:\(port)"
    }

    /// Starts listening and returns once the port is known.
    func start() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw GoogleOAuthError.listenerFailed(error.localizedDescription)
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.port = listener.port?.rawValue ?? 0
                    if once.claim() { ready.resume() }
                case .failed(let error):
                    if once.claim() { ready.resume(throwing: GoogleOAuthError.listenerFailed(error.localizedDescription)) }
                    self?.finish(.failure(GoogleOAuthError.listenerFailed(error.localizedDescription)))
                case .cancelled:
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Waits for the redirect, at most `timeout`.
    func callback(timeout: Duration = .seconds(300)) async throws -> GoogleOAuthCallback {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.finish(.failure(GoogleOAuthError.timedOut))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let result {
                    lock.unlock()
                    continuation.resume(with: result)
                    return
                }
                self.continuation = continuation
                lock.unlock()
            }
        } onCancel: {
            self.finish(.failure(CancellationError()))
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func finish(_ outcome: Result<GoogleOAuthCallback, Error>) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = outcome
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: outcome)
        queue.async { [weak self] in self?.stop() }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            let head = String(decoding: buffer, as: UTF8.self)
            if head.contains("\r\n\r\n") || isComplete || error != nil || buffer.count > 64 * 1024 {
                if let callback = GoogleOAuthCallback(requestHead: head) {
                    self.respond(on: connection, status: "200 OK", body: Self.completionPage(success: callback.error == nil))
                    self.finish(.success(callback))
                } else {
                    self.respond(on: connection, status: "404 Not Found", body: "")
                }
                return
            }
            self.receive(on: connection, buffer: buffer)
        }
    }

    private func respond(on connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bodyData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    static func completionPage(success: Bool) -> String {
        let message = success
            ? AppLocalization.localized("Signed in. You can close this tab and return to Freddie.")
            : AppLocalization.localized("Sign-in was not completed. You can close this tab and return to Freddie.")
        let escaped = message
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!DOCTYPE html><html><head><meta charset="UTF-8"><title>Freddie</title>\
        <style>body{font:15px -apple-system,sans-serif;display:flex;height:90vh;align-items:center;justify-content:center;color:#333}</style>\
        </head><body><p>\(escaped)</p></body></html>
        """
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
