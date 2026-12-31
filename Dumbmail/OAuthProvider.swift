import Foundation
import os
import Network
import CryptoKit
import AppKit

/// "Sign in with Google" and "Sign in with Microsoft": OAuth 2.0 for mail (XOAUTH2), the way
/// those providers now want mail apps to log in. Outlook.com and Microsoft 365 accept nothing
/// else; Gmail also takes app passwords.
///
/// The sign-in happens in your browser, as Google and Microsoft require for desktop apps: the
/// app listens on this Mac only (127.0.0.1) for the browser's redirect, and proves with PKCE
/// that it's the app that started the sign-in. What's kept is a refresh token, in the
/// Keychain; access tokens (an hour each) are fetched with it as needed, in memory only.
nonisolated enum OAuthProvider: String, Codable, Sendable, CaseIterable {
    case google
    case microsoft

    var name: String {
        switch self {
        case .google: return "Google"
        case .microsoft: return "Microsoft"
        }
    }

    var clientID: String {
        switch self {
        case .google: return OAuthClients.googleClientID
        case .microsoft: return OAuthClients.microsoftClientID
        }
    }

    /// Google asks desktop apps to send the (not actually secret) client secret; Microsoft
    /// public clients have none.
    var clientSecret: String? {
        switch self {
        case .google: return OAuthClients.googleClientSecret.isEmpty ? nil : OAuthClients.googleClientSecret
        case .microsoft: return nil
        }
    }

    /// Whether its client ID has been filled in (OAuthClients.swift).
    var isConfigured: Bool { !clientID.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Whether Settings offers its sign-in for setting up an account. Google's is hidden until
    /// Google approves the app's verification (the restricted Gmail scope); accounts already
    /// signed in with Google keep working and can still sign in again. To bring it back,
    /// return true for `.google`.
    var isOffered: Bool {
        switch self {
        case .google: return false
        case .microsoft: return true
        }
    }

    var authorizeURL: URL {
        switch self {
        case .google: return URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        // "common": work, school, and personal (Outlook.com) accounts alike.
        case .microsoft: return URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize")!
        }
    }

    var tokenURL: URL {
        switch self {
        case .google: return URL(string: "https://oauth2.googleapis.com/token")!
        case .microsoft: return URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/token")!
        }
    }

    /// Where a refresh token is revoked on signing out. Microsoft has no way to revoke one
    /// token (only "sign out everywhere"), so its token is just forgotten, and Settings offers
    /// `microsoftAccessPage`.
    var revokeURL: URL? {
        switch self {
        case .google: return URL(string: "https://oauth2.googleapis.com/revoke")!
        case .microsoft: return nil
        }
    }

    /// Where a Microsoft account's owner ends dumbmail's access at Microsoft, which revokes its
    /// refresh tokens there: a personal account's list of apps with access, or a work
    /// account's "Sign out everywhere". Personal accounts are the ones sending through
    /// smtp-mail.outlook.com (`AccountSettings.microsoft`).
    static func microsoftAccessPage(for account: AccountSettings) -> URL {
        account.smtpHost == "smtp-mail.outlook.com"
            ? URL(string: "https://account.live.com/consent/Manage")!
            : URL(string: "https://myaccount.microsoft.com")!
    }

    /// What sign-in asks permission for: mail access (reading over IMAP, sending over SMTP),
    /// the address it's for, the vacation responder (ProviderVacation.swift), and reading
    /// contacts for address suggestions (ProviderContacts.swift).
    var scopes: [String] {
        switch self {
        case .google:
            return ["https://mail.google.com/", Self.gmailSettingsScope,
                    Self.googleContactsScope, Self.googleOtherContactsScope, "openid", "email"]
        case .microsoft:
            return mailScopes + [Self.graphMailboxSettingsScope, Self.graphContactsScope]
        }
    }

    /// The scopes a mail token is asked for. Microsoft gives a token for one service at a time,
    /// so its mail token leaves out Graph, which gets its own token (`OAuthTokens.accessToken`).
    var mailScopes: [String] {
        switch self {
        case .google:
            return scopes
        case .microsoft:
            return ["https://outlook.office.com/IMAP.AccessAsUser.All",
                    "https://outlook.office.com/SMTP.Send",
                    "offline_access", "openid", "email", "profile"]
        }
    }

    /// Gmail's vacation responder (users.settings.updateVacation takes only this scope).
    static let gmailSettingsScope = "https://www.googleapis.com/auth/gmail.settings.basic"
    /// Outlook's automatic replies, through Microsoft Graph's mailboxSettings.
    static let graphMailboxSettingsScope = "https://graph.microsoft.com/MailboxSettings.ReadWrite"
    /// Google Contacts, read only (People API: people.connections.list).
    static let googleContactsScope = "https://www.googleapis.com/auth/contacts.readonly"
    /// Google's "other contacts": people written to but not saved (otherContacts.list).
    static let googleOtherContactsScope = "https://www.googleapis.com/auth/contacts.other.readonly"
    /// Outlook contacts, read only, through Microsoft Graph.
    static let graphContactsScope = "https://graph.microsoft.com/Contacts.Read"

    /// The address the person signed in as, from the ID token. Microsoft's `email` is the
    /// account's contact address, which can be anything (a Gmail address, say), so its
    /// `preferred_username`, the name typed at sign-in, comes first.
    func signedInAddress(_ claims: [String: String]) -> String? {
        switch self {
        case .google: return claims["email"] ?? claims["preferred_username"]
        case .microsoft: return claims["preferred_username"] ?? claims["email"]
        }
    }

    /// The address the browser is sent back to. Google wants the IP literal; Microsoft's
    /// console only accepts "http://localhost" (it ignores the port when matching).
    func redirectURI(port: UInt16) -> String {
        switch self {
        case .google: return "http://127.0.0.1:\(port)"
        case .microsoft: return "http://localhost:\(port)"
        }
    }

    /// Asks for a refresh token every time (Google only gives one when consent is shown).
    var extraParameters: [String: String] {
        switch self {
        case .google: return ["access_type": "offline", "prompt": "consent"]
        case .microsoft: return ["prompt": "select_account"]
        }
    }
}

nonisolated enum OAuthError: Error, CustomStringConvertible {
    case notConfigured(OAuthProvider)
    case cancelled
    case timedOut
    /// The provider said no (e.g. "access_denied" when Cancel is clicked in the browser).
    case refused(String)
    case stateMismatch
    case tokenRequestFailed(String)
    /// The saved sign-in is missing, expired, or was revoked: sign in again in Settings.
    case signInNeeded(OAuthProvider)
    case listenerFailed(String)
    /// The system's secure random generator failed (PKCE verifier or state).
    case noRandomness

    var description: String {
        switch self {
        case .notConfigured(let provider):
            return String(localized: "Sign in with \(provider.name) isn't set up in this build yet (OAuthClients.swift needs its client ID).")
        case .cancelled:
            return String(localized: "Sign-in was cancelled.")
        case .timedOut:
            return String(localized: "Sign-in timed out waiting for the browser. Try again.")
        case .refused(let reason):
            return String(localized: "Sign-in didn't go through: \(reason).")
        case .stateMismatch:
            return String(localized: "Sign-in was refused because the browser's answer didn't match this request. Try again.")
        case .tokenRequestFailed(let reason):
            return String(localized: "Couldn't finish signing in: \(reason)")
        case .signInNeeded(let provider):
            return String(localized: "This account needs you to sign in with \(provider.name) again (Settings → Accounts).")
        case .listenerFailed(let reason):
            return String(localized: "Couldn't start sign-in on this Mac: \(reason)")
        case .noRandomness:
            return String(localized: "Couldn't start sign-in on this Mac: no secure random numbers. Try again.")
        }
    }
}

/// What a finished sign-in gives back.
nonisolated struct OAuthSignInResult: Sendable {
    let provider: OAuthProvider
    /// The address the provider signed in (from its ID token), if it said.
    let email: String?
    let name: String?
    let refreshToken: String
    let accessToken: String
    let expiresAt: Date
}

// MARK: - Signing in

nonisolated enum OAuthSignIn {
    /// Opens the provider's sign-in page in the browser and waits (up to five minutes) for it
    /// to send the browser back here; then trades the code for tokens. `loginHint` pre-fills
    /// the address.
    static func run(_ provider: OAuthProvider, loginHint: String) async throws -> OAuthSignInResult {
        guard provider.isConfigured else { throw OAuthError.notConfigured(provider) }
        let verifier = try PKCE.verifier()
        let state = try PKCE.verifier()

        let redirect = LoopbackRedirect()
        let port = try await redirect.start()
        defer { redirect.stop() }
        let redirectURI = provider.redirectURI(port: port)

        var query: [String: String] = [
            "response_type": "code",
            "client_id": provider.clientID,
            "redirect_uri": redirectURI,
            "scope": provider.scopes.joined(separator: " "),
            "code_challenge": PKCE.challenge(for: verifier),
            "code_challenge_method": "S256",
            "state": state,
        ]
        if !loginHint.isEmpty { query["login_hint"] = loginHint }
        query.merge(provider.extraParameters) { current, _ in current }
        let url = authorizeURL(provider.authorizeURL, query)

        let answer = try await redirect.waitForAnswer(timeout: .seconds(300)) {
            _ = await MainActor.run { NSWorkspace.shared.open(url) }
        }
        if let error = answer["error"] {
            throw OAuthError.refused(answer["error_description"]?.replacingOccurrences(of: "+", with: " ") ?? error)
        }
        guard answer["state"] == state else { throw OAuthError.stateMismatch }
        guard let code = answer["code"] else { throw OAuthError.refused("no code came back") }

        var form = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "client_id": provider.clientID,
            "code_verifier": verifier,
        ]
        if let secret = provider.clientSecret { form["client_secret"] = secret }
        // Microsoft: consent covered Graph too, but this first token is for mail only.
        if provider == .microsoft { form["scope"] = provider.mailScopes.joined(separator: " ") }
        let tokens = try await requestTokens(provider, form: form)
        guard let refresh = tokens.refresh_token, !refresh.isEmpty else {
            throw OAuthError.tokenRequestFailed(String(localized: "\(provider.name) didn't give the app lasting access. Try again."))
        }
        let identity = tokens.id_token.map(IDToken.claims) ?? [:]
        return OAuthSignInResult(
            provider: provider,
            email: provider.signedInAddress(identity)?.lowercased(),
            name: identity["name"],
            refreshToken: refresh,
            accessToken: tokens.access_token,
            expiresAt: Date.now.addingTimeInterval(TimeInterval(tokens.expires_in ?? 3600))
        )
    }

    static func authorizeURL(_ base: URL, _ query: [String: String]) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" alone, which servers read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// The token endpoint's answer.
    struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int?
        let id_token: String?
    }

    struct TokenError: Decodable {
        let error: String
        let error_description: String?
    }

    /// POSTs a form to the provider's token endpoint. An "invalid_grant" answer means the
    /// saved sign-in no longer works.
    static func requestTokens(_ provider: OAuthProvider, form: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: provider.tokenURL, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(formEncode(form).utf8)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status), let tokens = try? JSONDecoder().decode(TokenResponse.self, from: data) {
            return tokens
        }
        if let error = try? JSONDecoder().decode(TokenError.self, from: data) {
            if error.error == "invalid_grant" { throw OAuthError.signInNeeded(provider) }
            throw OAuthError.tokenRequestFailed(error.error_description ?? error.error)
        }
        throw OAuthError.tokenRequestFailed(String(localized: "\(provider.name) answered with HTTP \(status)."))
    }

    static func formEncode(_ form: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
    }
}

/// Proof Key for Code Exchange (RFC 7636): a random verifier kept here, and its SHA-256 sent
/// with the sign-in, so a code intercepted on its way back is useless to anyone else.
nonisolated enum PKCE {
    static func verifier() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw OAuthError.noRandomness
        }
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Reads the claims (email, name) out of an ID token. It came straight from the provider's
/// token endpoint over HTTPS, so its signature isn't checked here.
nonisolated enum IDToken {
    static func claims(_ token: String) -> [String: String] {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return [:] }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object.compactMapValues { $0 as? String }
    }
}

// MARK: - The browser's way back

/// A tiny web server on 127.0.0.1 (and ::1), for one sign-in: it waits for the browser to come
/// back with the code, shows "you can close this tab", and stops. Nothing outside this Mac can
/// reach it. Needs the sandbox's "Incoming Connections (Server)" setting.
nonisolated final class LoopbackRedirect: @unchecked Sendable {
    private let queue = DispatchQueue(label: "oauth-redirect")
    private var listeners: [NWListener] = []
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?

    /// Starts listening on a free port and returns it.
    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw OAuthError.listenerFailed(friendlyDescription(of: error))
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = OnceBox(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(.success(listener.port?.rawValue ?? 0))
                case .failed(let error): once.resume(.failure(OAuthError.listenerFailed(friendlyDescription(of: error))))
                case .cancelled: once.resume(.failure(OAuthError.cancelled))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
        }
        guard port != 0 else { throw OAuthError.listenerFailed("no port") }
        lock.withLock { listeners.append(listener) }

        // "localhost" may resolve to ::1 first: answer there too, on the same port, if it's free.
        let six = NWParameters.tcp
        six.requiredLocalEndpoint = .hostPort(host: .ipv6(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        if let ipv6 = try? NWListener(using: six) {
            ipv6.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            ipv6.start(queue: queue)
            lock.withLock { listeners.append(ipv6) }
        }
        return port
    }

    /// Runs `openBrowser`, then waits for the browser's answer (its query parameters).
    func waitForAnswer(timeout: Duration, openBrowser: @escaping @Sendable () async -> Void) async throws -> [String: String] {
        let timer = Task {
            try? await Task.sleep(for: timeout)
            self.finish(.failure(OAuthError.timedOut))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let earlier: Result<[String: String], Error>? = lock.withLock {
                    if let result { return result }
                    self.continuation = continuation
                    return nil
                }
                if let earlier {
                    continuation.resume(with: earlier)
                } else {
                    Task { await openBrowser() }
                }
            }
        } onCancel: {
            self.finish(.failure(OAuthError.cancelled))
        }
    }

    func stop() {
        let all = lock.withLock { () -> [NWListener] in
            let current = listeners
            listeners = []
            return current
        }
        all.forEach { $0.cancel() }
    }

    private func finish(_ outcome: Result<[String: String], Error>) {
        let waiting: CheckedContinuation<[String: String], Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = outcome
            let current = continuation
            continuation = nil
            return current
        }
        waiting?.resume(with: outcome)
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if buffer.range(of: Data("\r\n\r\n".utf8)) == nil, !isComplete, error == nil, buffer.count < 65_536 {
                self.receiveRequest(on: connection, buffer: buffer)
                return
            }
            switch RedirectRequest.parse(buffer) {
            case .answer(let parameters):
                Self.respond(on: connection, status: "200 OK", page: Self.donePage(error: parameters["error"] != nil))
                self.finish(.success(parameters))
            case .malformed:
                // Fails closed: the sign-in ends rather than picking among conflicting values.
                Self.respond(on: connection, status: "400 Bad Request", page: Self.donePage(error: true))
                self.finish(.failure(OAuthError.refused(String(localized: "the browser\u{2019}s answer was malformed"))))
            case .other:
                Self.respond(on: connection, status: "404 Not Found", page: nil)
            }
        }
    }

    static func donePage(error: Bool) -> String {
        let message = error
            ? String(localized: "Sign-in didn't go through. You can close this tab; dumbmail says why.")
            : String(localized: "You're signed in. You can close this tab and go back to dumbmail.")
        return "<!doctype html><meta charset=utf-8><title>dumbmail</title><body style=\"font: 16px -apple-system, sans-serif; margin: 4em; text-align: center\"><p>\(message)</p></body>"
    }

    static func respond(on connection: NWConnection, status: String, page: String?) {
        let body = Data((page ?? "Not found").utf8)
        let head = """
            HTTP/1.1 \(status)\r
            Content-Type: text/html; charset=utf-8\r
            Content-Length: \(body.count)\r
            Connection: close\r
            Cache-Control: no-store\r
            \r

            """
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// Resumes a continuation once.
    private final class OnceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<UInt16, Error>?
        init(_ continuation: CheckedContinuation<UInt16, Error>) { self.continuation = continuation }
        func resume(_ result: Result<UInt16, Error>) {
            let pending: CheckedContinuation<UInt16, Error>? = lock.withLock {
                let current = continuation
                continuation = nil
                return current
            }
            pending?.resume(with: result)
        }
    }
}

// MARK: - Tokens while running

/// Hands out access tokens for signed-in accounts: from memory while they're good (with a
/// minute to spare), otherwise fresh from the provider with the refresh token in the Keychain.
/// One refresh at a time per account.
actor OAuthTokens {
    static let shared = OAuthTokens()

    private var cached: [String: (token: String, expires: Date)] = [:]
    private var refreshing: [String: Task<String, Error>] = [:]

    /// Where an account's refresh token is kept in the Keychain.
    nonisolated static func keychainKey(for account: AccountSettings) -> String {
        "oauth:" + account.keychainKey
    }

    /// Saves a new sign-in: the refresh token to the Keychain, the access token in memory.
    func store(_ result: OAuthSignInResult, for account: AccountSettings) {
        let key = Self.keychainKey(for: account)
        Keychain.setPassword(result.refreshToken, for: key)
        cached[key] = (result.accessToken, result.expiresAt)
    }

    /// Signs an account out: forgets its refresh token (Keychain) and access tokens (memory),
    /// and for Google revokes the refresh token, which ends its access tokens too. Offline,
    /// the revoke fails quietly; the token is still gone from this Mac. `refreshToken`: the
    /// token, when the caller already took it out of the Keychain.
    func signOut(_ account: AccountSettings, refreshToken: String? = nil) async {
        let key = Self.keychainKey(for: account)
        let refresh = refreshToken ?? Keychain.password(for: key)
        Keychain.deletePassword(for: key)
        invalidate(account)
        guard let refresh, !refresh.isEmpty, let url = account.oauthProvider?.revokeURL else { return }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(OAuthSignIn.formEncode(["token": refresh]).utf8)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        _ = try? await session.data(for: request)
    }

    /// Forgets the access tokens in memory (after the server turned one down, say).
    func invalidate(_ account: AccountSettings) {
        let key = Self.keychainKey(for: account)
        cached = cached.filter { $0.key != key && !$0.key.hasPrefix(key + " ") }
    }

    /// A token for mail, or with `scope` (Microsoft only) for another service, such as Graph:
    /// the same saved sign-in, a separate token.
    func accessToken(for account: AccountSettings, scope: String? = nil) async throws -> String {
        guard let provider = account.oauthProvider else { throw OAuthError.signInNeeded(.google) }
        let key = Self.keychainKey(for: account)
        let scope = provider == .microsoft ? scope : nil
        let cacheKey = key + (scope.map { " " + $0 } ?? "")
        if let current = cached[cacheKey], current.expires.timeIntervalSinceNow > 60 {
            return current.token
        }
        if let running = refreshing[cacheKey] { return try await running.value }
        guard let refresh = Keychain.password(for: key), !refresh.isEmpty else {
            throw OAuthError.signInNeeded(provider)
        }
        let task = Task<String, Error> {
            var form = [
                "grant_type": "refresh_token",
                "refresh_token": refresh,
                "client_id": provider.clientID,
            ]
            if provider == .microsoft {
                form["scope"] = scope.map { "\($0) offline_access" } ?? provider.mailScopes.joined(separator: " ")
            }
            if let secret = provider.clientSecret { form["client_secret"] = secret }
            let tokens: OAuthSignIn.TokenResponse
            do {
                tokens = try await OAuthSignIn.requestTokens(provider, form: form)
            } catch OAuthError.signInNeeded(let provider) where scope == nil {
                // The provider says the sign-in is over (expired, revoked, password changed):
                // forget it, so it's never sent again. Not for another scope: Microsoft also
                // says invalid_grant when that one alone wasn't consented to.
                AuthLog.log.error("\(provider.name, privacy: .public) refused the saved sign-in (invalid_grant); deleted")
                Keychain.deletePassword(for: key)
                self.invalidate(account)
                throw OAuthError.signInNeeded(provider)
            }
            // Microsoft sends a new refresh token each time; keep the newest.
            if let newRefresh = tokens.refresh_token, !newRefresh.isEmpty, newRefresh != refresh {
                Keychain.setPassword(newRefresh, for: key)
            }
            self.remember(tokens.access_token, expiresIn: tokens.expires_in ?? 3600, key: cacheKey)
            return tokens.access_token
        }
        refreshing[cacheKey] = task
        defer { refreshing[cacheKey] = nil }
        return try await task.value
    }

    private func remember(_ token: String, expiresIn: Int, key: String) {
        cached[key] = (token, Date.now.addingTimeInterval(TimeInterval(expiresIn)))
    }
}

/// The SASL XOAUTH2 message both providers use: "user=…^Aauth=Bearer …^A^A" (not yet base64).
nonisolated func xoauth2(user: String, accessToken: String) -> Data {
    Data("user=\(user)\u{01}auth=Bearer \(accessToken)\u{01}\u{01}".utf8)
}
