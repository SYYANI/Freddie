#if os(macOS)
import AppKit
import CryptoKit
import Foundation
import Observation

/// Where practice code runs.
enum PracticeRuntimeKind: String, CaseIterable, Identifiable, Sendable {
    /// A Jupyter server Freddie starts on this Mac, in its own Python environment.
    case local
    /// Any Jupyter server reachable by URL and token (a GPU box, JupyterHub, an SSH tunnel).
    case remote
    /// A Google Colab runtime assigned through the Colab API.
    case colab

    var id: String { rawValue }
}

/// Practice settings live in UserDefaults, not `AppSettings`, so older versions of
/// Freddie still open the store. Secrets go to `PracticeSecretStore`.
enum PracticePreferences {
    static let runtimeKindKey = "ReadPaper.Practice.Runtime"
    static let remoteURLKey = "ReadPaper.Practice.RemoteJupyterURL"
    static let localExtraPackagesKey = "ReadPaper.Practice.Local.ExtraPackages"
    static let colabClientIDKey = "ReadPaper.Practice.Colab.ClientID"
    static let colabQuotaProjectKey = "ReadPaper.Practice.Colab.QuotaProject"
    static let colabSpecKey = "ReadPaper.Practice.Colab.RuntimeSpec"
    static let colabRuntimeNameKey = "ReadPaper.Practice.Colab.RuntimeName"
    static let colabAccountEmailKey = "ReadPaper.Practice.Colab.AccountEmail"

    static func runtimeKind(_ defaults: UserDefaults = .standard) -> PracticeRuntimeKind {
        defaults.string(forKey: runtimeKindKey).flatMap(PracticeRuntimeKind.init(rawValue:)) ?? .local
    }

    static func colabSpec(_ defaults: UserDefaults = .standard) -> ColabRuntimeSpec {
        defaults.string(forKey: colabSpecKey).flatMap(ColabRuntimeSpec.init(storageValue:)) ?? .cpu
    }

    /// Extra pip packages for the local environment, separated by spaces or commas.
    static func extraPackages(_ defaults: UserDefaults = .standard) -> [String] {
        (defaults.string(forKey: localExtraPackagesKey) ?? "")
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }
}

@MainActor
protocol PracticeSecretStorage {
    func save(_ value: String, account: String) throws
    func load(account: String) throws -> String?
    func delete(account: String) throws
}

/// Practice secrets (remote Jupyter token, Google client secret and refresh token) in a
/// Secure Enclave envelope that needs no Touch ID, like library sync tokens: Colab keeps
/// refreshing its token in the background, and the login keychain would ask for the
/// password after every rebuild of an ad-hoc signed app. Falls back to the keychain.
@MainActor
struct PracticeSecretStore: PracticeSecretStorage {
    static let service = "com.yiyan.ReadPaper.practice"
    static let remoteJupyterTokenAccount = "remote-jupyter-token"
    static let googleClientSecretAccount = "google-oauth-client-secret"
    static let googleRefreshTokenAccount = "google-oauth-refresh-token"

    var vault = SecureAPIKeyVault(service: Self.service, requiresUserPresence: false)
    var keychain = KeychainStore(service: Self.service, accessPolicy: .unprotected)
    var isSecureEnclaveAvailable = SecureEnclave.isAvailable

    func save(_ value: String, account: String) throws {
        if isSecureEnclaveAvailable {
            try vault.save(value, account: account)
        } else {
            try keychain.save(value, account: account)
        }
    }

    func load(account: String) throws -> String? {
        if isSecureEnclaveAvailable {
            return try vault.loadWithoutAuthentication(account: account)
        }
        return try keychain.load(account: account)
    }

    func delete(account: String) throws {
        if isSecureEnclaveAvailable {
            try vault.delete(account: account)
        } else {
            try keychain.delete(account: account)
        }
    }
}

/// The Google account Colab runs under. Signing in opens Google's consent page in the
/// browser and waits for the redirect on a loopback port; the refresh token is kept so
/// later sessions need no browser.
@MainActor
@Observable
final class PracticeGoogleAccount {
    enum SignInState: Equatable {
        case idle
        case waitingForBrowser
        case finishing
    }

    static let shared = PracticeGoogleAccount()

    private(set) var email: String?
    private(set) var isSignedIn = false
    private(set) var signInState: SignInState = .idle
    private(set) var lastError: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let secrets: any PracticeSecretStorage
    @ObservationIgnored private let openURL: (URL) -> Void
    @ObservationIgnored private let perform: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))?
    @ObservationIgnored private var tokens: GoogleOAuthTokens?
    @ObservationIgnored private var refreshTask: Task<GoogleOAuthTokens, Error>?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private var receiver: GoogleOAuthLoopbackReceiver?

    init(
        defaults: UserDefaults = .standard,
        secrets: any PracticeSecretStorage = PracticeSecretStore(),
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        perform: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))? = nil
    ) {
        self.defaults = defaults
        self.secrets = secrets
        self.openURL = openURL
        self.perform = perform
        email = defaults.string(forKey: PracticePreferences.colabAccountEmailKey)
        isSignedIn = ((try? secrets.load(account: PracticeSecretStore.googleRefreshTokenAccount)) ?? nil) != nil
    }

    var clientID: String {
        defaults.string(forKey: PracticePreferences.colabClientIDKey) ?? ""
    }

    var hasClientSecret: Bool {
        ((try? secrets.load(account: PracticeSecretStore.googleClientSecretAccount)) ?? nil)?.isEmpty == false
    }

    /// Saves the OAuth client. A different client invalidates the current sign-in.
    func saveClient(clientID: String, clientSecret: String?) throws {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedID != self.clientID, isSignedIn {
            forgetSignIn()
        }
        defaults.set(trimmedID, forKey: PracticePreferences.colabClientIDKey)
        if let clientSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines), !clientSecret.isEmpty {
            try secrets.save(clientSecret, account: PracticeSecretStore.googleClientSecretAccount)
        }
    }

    private func configuration() throws -> GoogleOAuthClientConfiguration {
        let secret = (try secrets.load(account: PracticeSecretStore.googleClientSecretAccount)) ?? ""
        let configuration = GoogleOAuthClientConfiguration(clientID: clientID, clientSecret: secret)
        guard configuration.isComplete else { throw GoogleOAuthError.missingClient }
        return configuration
    }

    private func oauthClient() throws -> GoogleOAuthClient {
        var client = GoogleOAuthClient(configuration: try configuration())
        if let perform { client.perform = perform }
        return client
    }

    func signIn() {
        guard signInState == .idle else { return }
        lastError = nil
        signInTask = Task { [weak self] in
            await self?.runSignIn()
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        receiver?.stop()
    }

    private func runSignIn() async {
        defer {
            signInState = .idle
            receiver?.stop()
            receiver = nil
            signInTask = nil
        }
        do {
            let client = try oauthClient()
            let receiver = GoogleOAuthLoopbackReceiver()
            self.receiver = receiver
            try await receiver.start()
            let pkce = GoogleOAuthPKCE.random()
            let state = GoogleOAuthPKCE.random().verifier
            signInState = .waitingForBrowser
            openURL(client.authorizationURL(redirectURI: receiver.redirectURI, pkce: pkce, state: state))
            let callback = try await receiver.callback()
            let code = try callback.authorizationCode(expectedState: state)
            signInState = .finishing
            let tokens = try await client.exchange(code: code, redirectURI: receiver.redirectURI, pkce: pkce)
            guard let refreshToken = tokens.refreshToken else { throw GoogleOAuthError.invalidTokenResponse }
            try secrets.save(refreshToken, account: PracticeSecretStore.googleRefreshTokenAccount)
            self.tokens = tokens
            email = tokens.email
            defaults.set(tokens.email, forKey: PracticePreferences.colabAccountEmailKey)
            isSignedIn = true
        } catch is CancellationError {
            return
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Revokes the grant at Google and forgets it here.
    func signOut() async {
        let token = (try? secrets.load(account: PracticeSecretStore.googleRefreshTokenAccount)) ?? nil
        forgetSignIn()
        if let token, let client = try? oauthClient() {
            await client.revoke(token: token)
        }
    }

    private func forgetSignIn() {
        try? secrets.delete(account: PracticeSecretStore.googleRefreshTokenAccount)
        defaults.removeObject(forKey: PracticePreferences.colabAccountEmailKey)
        defaults.removeObject(forKey: PracticePreferences.colabRuntimeNameKey)
        tokens = nil
        refreshTask?.cancel()
        refreshTask = nil
        email = nil
        isSignedIn = false
    }

    /// A valid access token, refreshed when it is about to expire.
    func accessToken() async throws -> String {
        if let tokens, tokens.isFresh() { return tokens.accessToken }
        if let refreshTask { return try await refreshTask.value.accessToken }
        guard let refreshToken = try secrets.load(account: PracticeSecretStore.googleRefreshTokenAccount) else {
            isSignedIn = false
            throw GoogleOAuthError.notSignedIn
        }
        let client = try oauthClient()
        let task = Task { try await client.refresh(refreshToken: refreshToken) }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let refreshed = try await task.value
            tokens = refreshed
            if let rotated = refreshed.refreshToken, rotated != refreshToken {
                try? secrets.save(rotated, account: PracticeSecretStore.googleRefreshTokenAccount)
            }
            return refreshed.accessToken
        } catch GoogleOAuthError.tokenRequestFailed(let status, let message) where status == 400 || status == 401 {
            // `invalid_grant`: revoked or expired (Testing-mode projects expire after 7 days).
            forgetSignIn()
            lastError = GoogleOAuthError.tokenRequestFailed(status: status, message: message).localizedDescription
            throw GoogleOAuthError.notSignedIn
        }
    }

    func colabClient() -> ColabAPIClient {
        let quotaProject = defaults.string(forKey: PracticePreferences.colabQuotaProjectKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ColabAPIClient(
            accessToken: { [weak self] in
                guard let self else { throw GoogleOAuthError.notSignedIn }
                return try await self.accessToken()
            },
            quotaProject: quotaProject?.isEmpty == false ? quotaProject : nil
        )
    }
}
#endif
