// GoogleAuth.swift
//
// OAuth 2.0 for Google Drive with a client of Google's type "iOS": authorization code flow with PKCE (S256),
// no client secret, redirect URI = reversed client ID. Pure Foundation, so it builds on iOS and, for tests,
// on Linux (swift-corelibs-foundation). The iOS-only parts (Keychain, ASWebAuthenticationSession) live in
// GoogleSignIn.swift.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: - Tokens and storage

/// The persisted OAuth state. `expiry` is the expiry of `accessToken`.
struct GoogleTokens: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiry: Date
}

/// Persistence for `GoogleTokens`. Implementations must be safe to call from any thread.
protocol TokenStorage {
    func load() -> GoogleTokens?
    func save(_ tokens: GoogleTokens)
    func clear()
}

/// Stores the tokens as a plain JSON file. Used by the Linux tests and as the fallback of `KeychainTokenStorage`.
final class FileTokenStorage: TokenStorage, @unchecked Sendable {
    let url: URL
    private let lock = NSLock()

    init(url: URL) {
        self.url = url
    }

    func load() -> GoogleTokens? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(GoogleTokens.self, from: data)
    }

    func save(_ tokens: GoogleTokens) {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = [.atomic]
        #endif
        // Best effort: if saving fails, the user only has to sign in again after the next launch.
        guard (try? data.write(to: url, options: options)) != nil else { return }
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - Errors

/// Errors of the Google sign-in and Drive layer. `errorDescription` is user-facing (German).
enum DriveError: Error, LocalizedError {
    case notSignedIn
    /// The refresh token was rejected (`invalid_grant`): the user must sign in again.
    case authExpired
    /// HTTP 404, or the file is in the trash.
    case notFound
    /// Any other HTTP error. `message` is Google's `error.message` (usually English) when there is one; `reason` the
    /// first of Drive's `errors[].reason` ("storageQuotaExceeded", "appNotAuthorizedToFile" …), "" when it gave none.
    case http(status: Int, message: String, reason: String = "")
    /// Transport error (offline, timeout, TLS, ...), usually a `URLError`.
    case network(Error)
    /// Cancelled by the user or by Swift task cancellation.
    case cancelled
    /// The server answered with something this client does not understand.
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return tr("Du bist nicht bei Google angemeldet.")
        case .authExpired:
            return tr("Die Google-Anmeldung ist abgelaufen oder wurde widerrufen. Bitte melde dich erneut an.")
        case .notFound:
            return tr("Die Datei wurde in Google Drive nicht gefunden oder liegt im Papierkorb.")
        case let .http(status, message, reason):
            let summary: String
            switch status {
            case 400: summary = tr("Google Drive hat die Anfrage abgelehnt")
            case 401: summary = tr("Die Google-Anmeldung ist ungültig")
            case 403 where reason == "storageQuotaExceeded": summary = tr("Dein Speicher in Google Drive ist voll")
            case 403 where Self.rateLimitReasons.contains(reason): summary = tr("Zu viele Anfragen an Google Drive, bitte versuche es später erneut")
            case 403: summary = tr("Kein Zugriff auf Google Drive")
            case 404: summary = tr("Nicht gefunden")
            case 429: summary = tr("Zu viele Anfragen an Google Drive, bitte versuche es später erneut")
            case 500...599: summary = tr("Google Drive ist vorübergehend nicht erreichbar")
            default: summary = tr("Google Drive hat einen Fehler gemeldet")
            }
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "\(summary) (HTTP \(status))." : "\(summary): \(detail) (HTTP \(status))"
        case let .network(error):
            return tr("Keine Verbindung zu Google Drive: \(error.localizedDescription)")
        case .cancelled:
            return tr("Der Vorgang wurde abgebrochen.")
        case .invalidResponse:
            return tr("Google hat eine unerwartete Antwort geschickt.")
        }
    }
}

/// What a Drive error means, by Drive's reason (developers.google.com/workspace/drive/api/guides/handle-errors), not
/// by its status alone: a 403 may be a rate limit, a full storage, a refusal for want of permission, or something
/// about one request only (a folder too deep, a parent that cannot be added).
extension DriveError {
    static let rateLimitReasons: Set<String> = ["rateLimitExceeded", "userRateLimitExceeded", "dailyLimitExceeded",
                                                "sharingRateLimitExceeded", "RATE_LIMIT_EXCEEDED"]
    static let permissionReasons: Set<String> = ["insufficientFilePermissions", "appNotAuthorizedToFile", "insufficientPermissions",
                                                 "forbidden", "teamDriveMembershipRequired", "cannotModifyInheritedTeamDrivePermission"]

    var reason: String {
        if case let .http(_, _, reason) = self { return reason }
        return ""
    }

    var status: Int? {
        if case let .http(status, _, _) = self { return status }
        return nil
    }

    /// Too many requests: 429, or a 403 for one of the rate limits.
    var isRateLimit: Bool { status == 429 || (status == 403 && Self.rateLimitReasons.contains(reason)) }

    /// The user's storage in Drive is full (403 storageQuotaExceeded).
    var isQuotaFull: Bool { status == 403 && reason == "storageQuotaExceeded" }

    /// Refused for want of the user's or the app's permission (403 insufficientFilePermissions, appNotAuthorizedToFile
    /// and the like). A 403 without a reason (not from Drive itself) counts too, unless its words say rate limit or quota.
    var isPermission: Bool {
        guard status == 403 else { return false }
        if !reason.isEmpty { return Self.permissionReasons.contains(reason) }
        guard case let .http(_, message, _) = self else { return false }
        let text = message.lowercased()
        return !(text.contains("rate limit") || text.contains("quota"))
    }

    static func isPermission(_ error: Error) -> Bool { (error as? DriveError)?.isPermission ?? false }
    static func isRateLimit(_ error: Error) -> Bool { (error as? DriveError)?.isRateLimit ?? false }
    static func isQuotaFull(_ error: Error) -> Bool { (error as? DriveError)?.isQuotaFull ?? false }
}

// MARK: - Authorization

/// A started sign-in: open `url` in an `ASWebAuthenticationSession` listening for `callbackScheme`, then pass the
/// callback URL together with this value to `GoogleAuth.completeAuthorization(callbackURL:pending:)`.
struct PendingAuthorization: Sendable {
    let url: URL
    let state: String
    let codeVerifier: String
    let redirectURI: String

    /// The URL scheme of `redirectURI`, i.e. the reversed client ID.
    var callbackScheme: String {
        guard let colon = redirectURI.firstIndex(of: ":") else { return redirectURI }
        return String(redirectURI[..<colon])
    }
}

/// Google OAuth for an installed iOS app. Thread-safe: all state is behind a lock, so it can be shared freely
/// between the UI and background tasks.
final class GoogleAuth: @unchecked Sendable {
    /// Endpoints, injectable for tests against a mock server.
    struct Endpoints: Sendable {
        var authorization: URL
        var token: URL
        var revocation: URL

        static let production = Endpoints(
            authorization: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            token: URL(string: "https://oauth2.googleapis.com/token")!,
            revocation: URL(string: "https://oauth2.googleapis.com/revoke")!
        )
    }

    /// Deliberately not the full "drive" scope: the app may read everything (to browse and download), but
    /// write only to files it created itself. It cannot change, move or delete any other file; Google
    /// enforces that, whatever the code does.
    static let requiredScopes = [
        "https://www.googleapis.com/auth/drive.readonly",
        "https://www.googleapis.com/auth/drive.file",
    ]
    static let driveScope = requiredScopes.joined(separator: " ")
    /// Access tokens expiring within this interval are refreshed before use.
    static let refreshLeeway: TimeInterval = 60
    /// Posted (on an arbitrary thread, `object` = the `GoogleAuth`) after sign-in, sign-out, and when a rejected
    /// refresh token signed the user out, i.e. whenever `isSignedIn` may have changed.
    static let signInStateDidChangeNotification = Notification.Name("GoogleAuth.signInStateDidChange")

    let clientID: String
    let redirectURI: String
    let endpoints: Endpoints
    private let storage: TokenStorage
    private let session: URLSession

    private let lock = NSLock()
    private var tokens: GoogleTokens?
    /// The single refresh request in flight; concurrent callers await it instead of starting their own.
    private var refreshTask: Task<GoogleTokens, Error>?
    private var refreshID = 0
    /// Incremented on sign-in and sign-out so that a refresh started for the previous account is discarded.
    private var generation = 0

    init(
        clientID: String,
        storage: TokenStorage,
        session: URLSession = .shared,
        endpoints: Endpoints = .production,
        redirectURI: String? = nil
    ) {
        self.clientID = clientID
        self.storage = storage
        self.session = session
        self.endpoints = endpoints
        self.redirectURI = redirectURI ?? Self.redirectURI(forClientID: clientID)
        self.tokens = storage.load()
    }

    /// True when a refresh token is stored.
    var isSignedIn: Bool {
        withLock { !(tokens?.refreshToken.isEmpty ?? true) }
    }

    /// `1234-abc.apps.googleusercontent.com` -> `com.googleusercontent.apps.1234-abc:/oauth2redirect`.
    static func redirectURI(forClientID clientID: String) -> String {
        clientID.split(separator: ".").reversed().joined(separator: ".") + ":/oauth2redirect"
    }

    func beginAuthorization() -> PendingAuthorization {
        let verifier = Self.randomToken(byteCount: 32) // 43 characters, the RFC 7636 minimum
        let state = Self.randomToken(byteCount: 16)
        let url = HTTP.url(endpoints.authorization, query: [
            ("client_id", clientID),
            ("redirect_uri", redirectURI),
            ("response_type", "code"),
            ("scope", Self.driveScope),
            ("code_challenge", Self.codeChallenge(forVerifier: verifier)),
            ("code_challenge_method", "S256"),
            ("state", state),
            ("access_type", "offline"),
            // consent: always issue a refresh token; select_account: let the user pick between several accounts.
            ("prompt", "select_account consent"),
        ])
        return PendingAuthorization(url: url, state: state, codeVerifier: verifier, redirectURI: redirectURI)
    }

    func completeAuthorization(callbackURL: URL, pending: PendingAuthorization) async throws {
        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }

        guard value("state") == pending.state else { throw DriveError.invalidResponse }
        if let error = value("error") {
            if error == "access_denied" { throw DriveError.cancelled }
            throw DriveError.http(status: 400, message: value("error_description") ?? error)
        }
        guard let code = value("code"), !code.isEmpty else { throw DriveError.invalidResponse }

        let requestedAt = Date()
        let response = try await requestTokens([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("client_id", clientID),
            ("redirect_uri", pending.redirectURI),
            ("code_verifier", pending.codeVerifier),
        ])
        guard let refreshToken = response.refreshToken, !refreshToken.isEmpty else {
            throw DriveError.invalidResponse
        }
        if let scope = response.scope,
           !Set(Self.requiredScopes).isSubset(of: Set(scope.split(separator: " ").map(String.init))) {
            // Google's consent screen lets the user untick single scopes; without Drive the tokens are useless.
            await revoke(refreshToken)
            throw DriveError.http(
                status: 403,
                message: tr("Bei der Anmeldung wurde der Zugriff auf Google Drive nicht erlaubt. Bitte melde dich erneut an und erlaube den Zugriff.")
            )
        }
        let newTokens = GoogleTokens(
            accessToken: response.accessToken,
            refreshToken: refreshToken,
            expiry: requestedAt.addingTimeInterval(response.lifetime)
        )
        withLock {
            generation += 1
            refreshTask = nil
            tokens = newTokens
            storage.save(newTokens)
        }
        postSignInStateChange()
    }

    /// Returns an access token that is valid for at least `refreshLeeway` seconds (or freshly issued),
    /// refreshing it if necessary. Concurrent callers share one refresh request.
    func validAccessToken() async throws -> String {
        // Re-evaluates when the awaited refresh was overtaken by a sign-in or sign-out.
        for _ in 0..<3 {
            try HTTP.checkCancellation()
            let step: TokenStep = withLock {
                guard let current = tokens, !current.refreshToken.isEmpty else { return .fail(DriveError.notSignedIn) }
                if !current.accessToken.isEmpty, current.expiry.timeIntervalSinceNow > Self.refreshLeeway {
                    return .ready(current.accessToken)
                }
                return .wait(refreshTask ?? startRefreshLocked(refreshToken: current.refreshToken))
            }
            switch step {
            case .ready(let token):
                return token
            case .fail(let error):
                throw error
            case .wait(let task):
                do {
                    return try await task.value.accessToken
                } catch is StaleRefresh {
                    continue
                }
            }
        }
        throw DriveError.notSignedIn
    }

    /// Marks the current access token as expired (e.g. after a 401) so that the next call refreshes it.
    func invalidateAccessToken() {
        withLock { tokens?.expiry = .distantPast }
    }

    /// Like `invalidateAccessToken()`, but only if `accessToken` is still the current token, so that several
    /// requests failing with 401 at the same time cause a single refresh.
    func invalidateAccessToken(_ accessToken: String) {
        withLock {
            if tokens?.accessToken == accessToken { tokens?.expiry = .distantPast }
        }
    }

    /// Forgets the tokens and revokes the grant at Google (best effort). Local state is cleared first, so a slow
    /// or failing revocation can never leave the app signed in.
    func signOut() async {
        let previous: GoogleTokens? = withLock {
            let previous = tokens
            tokens = nil
            refreshTask = nil
            generation += 1
            storage.clear()
            return previous
        }
        guard let previous else { return }
        postSignInStateChange()
        // Revoking the refresh token also revokes the access tokens issued for it.
        let token = previous.refreshToken.isEmpty ? previous.accessToken : previous.refreshToken
        if !token.isEmpty { await revoke(token) }
    }

    // MARK: Refresh internals

    private enum TokenStep {
        case ready(String)
        case wait(Task<GoogleTokens, Error>)
        case fail(Error)
    }

    /// Thrown to waiters of a refresh that was overtaken by a sign-in or sign-out.
    private struct StaleRefresh: Error {}

    private struct TokenResponse: Decodable {
        var accessToken: String
        var expiresIn: Double?
        var refreshToken: String?
        var scope: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresIn = "expires_in"
            case refreshToken = "refresh_token"
            case scope
        }

        var lifetime: TimeInterval { max(expiresIn ?? 3600, 0) }
    }

    /// Must be called with `lock` held.
    private func startRefreshLocked(refreshToken: String) -> Task<GoogleTokens, Error> {
        refreshID += 1
        let id = refreshID
        let generation = self.generation
        let task = Task<GoogleTokens, Error> {
            let requestedAt = Date()
            let result: Result<TokenResponse, Error>
            do {
                result = .success(try await self.requestTokens([
                    ("grant_type", "refresh_token"),
                    ("refresh_token", refreshToken),
                    ("client_id", self.clientID),
                ]))
            } catch {
                result = .failure(error)
            }
            return try self.finishRefresh(
                id: id, generation: generation, refreshToken: refreshToken, requestedAt: requestedAt, result: result
            )
        }
        refreshTask = task
        return task
    }

    private func finishRefresh(
        id: Int,
        generation: Int,
        refreshToken: String,
        requestedAt: Date,
        result: Result<TokenResponse, Error>
    ) throws -> GoogleTokens {
        var signedOut = false
        defer { if signedOut { postSignInStateChange() } }
        return try withLock {
            if refreshID == id { refreshTask = nil }
            guard generation == self.generation else { throw StaleRefresh() }
            switch result {
            case .success(let response):
                // Google normally sends no new refresh token on refresh: keep the old one.
                let newRefreshToken = response.refreshToken.flatMap { $0.isEmpty ? nil : $0 } ?? refreshToken
                let updated = GoogleTokens(
                    accessToken: response.accessToken,
                    refreshToken: newRefreshToken,
                    expiry: requestedAt.addingTimeInterval(response.lifetime)
                )
                tokens = updated
                storage.save(updated)
                return updated
            case .failure(let error):
                if let driveError = error as? DriveError, case .authExpired = driveError {
                    // The grant is gone (revoked, expired, password change): sign out locally.
                    tokens = nil
                    self.generation += 1
                    storage.clear()
                    signedOut = true
                }
                throw error
            }
        }
    }

    private func requestTokens(_ form: [(String, String)]) async throws -> TokenResponse {
        var request = URLRequest(url: endpoints.token, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = HTTP.formBody(form)
        let reply = try await HTTP.data(for: request, session: session)
        guard (200..<300).contains(reply.status) else {
            let info = HTTP.errorInfo(from: reply.data)
            if info.code == "invalid_grant" { throw DriveError.authExpired }
            throw DriveError.http(status: reply.status, message: info.message ?? "")
        }
        guard let response = try? JSONDecoder().decode(TokenResponse.self, from: reply.data),
              !response.accessToken.isEmpty
        else { throw DriveError.invalidResponse }
        return response
    }

    private func revoke(_ token: String) async {
        var request = URLRequest(url: endpoints.revocation, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = HTTP.formBody([("token", token)])
        _ = try? await HTTP.data(for: request, session: session)
    }

    private func postSignInStateChange() {
        NotificationCenter.default.post(name: Self.signInStateDidChangeNotification, object: self)
    }

    /// Synchronous on purpose: `NSLock` must not be held across suspension points.
    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: PKCE

    static func codeChallenge(forVerifier verifier: String) -> String {
        base64URL(sha256(Data(verifier.utf8)))
    }

    static func sha256(_ data: Data) -> Data {
        #if canImport(CryptoKit)
        return Data(SHA256.hash(data: data))
        #else
        return Data(SoftwareSHA256.hash([UInt8](data)))
        #endif
    }

    /// `byteCount` random bytes (system CSPRNG) as unpadded base64url.
    static func randomToken(byteCount: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<byteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

#if !canImport(CryptoKit)
extension GoogleAuth {
    /// Minimal SHA-256 (FIPS 180-4) for platforms without CryptoKit; only used for the PKCE code challenge.
    enum SoftwareSHA256 {
        private static let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]

        static func hash(_ message: [UInt8]) -> [UInt8] {
            var state: [UInt32] = [
                0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
            ]
            var padded = message
            padded.append(0x80)
            while padded.count % 64 != 56 { padded.append(0) }
            let bitLength = UInt64(message.count) &* 8
            for shift in stride(from: 56, through: 0, by: -8) {
                padded.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
            }

            var w = [UInt32](repeating: 0, count: 64)
            for chunk in stride(from: 0, to: padded.count, by: 64) {
                for i in 0..<16 {
                    let j = chunk + i * 4
                    var word = UInt32(padded[j]) << 24
                    word |= UInt32(padded[j + 1]) << 16
                    word |= UInt32(padded[j + 2]) << 8
                    word |= UInt32(padded[j + 3])
                    w[i] = word
                }
                for i in 16..<64 {
                    let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                    let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                    w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
                }
                var a = state[0], b = state[1], c = state[2], d = state[3]
                var e = state[4], f = state[5], g = state[6], h = state[7]
                for i in 0..<64 {
                    let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                    let choice = (e & f) ^ (~e & g)
                    let t1 = h &+ s1 &+ choice &+ k[i] &+ w[i]
                    let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                    let majority = (a & b) ^ (a & c) ^ (b & c)
                    let t2 = s0 &+ majority
                    h = g
                    g = f
                    f = e
                    e = d &+ t1
                    d = c
                    c = b
                    b = a
                    a = t1 &+ t2
                }
                state[0] = state[0] &+ a
                state[1] = state[1] &+ b
                state[2] = state[2] &+ c
                state[3] = state[3] &+ d
                state[4] = state[4] &+ e
                state[5] = state[5] &+ f
                state[6] = state[6] &+ g
                state[7] = state[7] &+ h
            }

            var digest: [UInt8] = []
            digest.reserveCapacity(32)
            for word in state {
                digest.append(UInt8(truncatingIfNeeded: word >> 24))
                digest.append(UInt8(truncatingIfNeeded: word >> 16))
                digest.append(UInt8(truncatingIfNeeded: word >> 8))
                digest.append(UInt8(truncatingIfNeeded: word))
            }
            return digest
        }

        private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
            (x >> n) | (x << (32 - n))
        }
    }
}
#endif

// MARK: - HTTP helpers (shared with DriveClient)

extension GoogleAuth {
    /// Small HTTP helpers. Requests run as completion-handler URLSession tasks bridged to async/await, which
    /// behave the same on Darwin and in swift-corelibs-foundation (including cancellation and the task handle
    /// needed for download progress).
    enum HTTP {
        /// A completed exchange. `@unchecked Sendable`: `HTTPURLResponse` is immutable but not marked Sendable
        /// in swift-corelibs-foundation.
        struct Reply: @unchecked Sendable {
            var data: Data
            var response: HTTPURLResponse

            var status: Int { response.statusCode }

            func header(_ name: String) -> String? {
                response.value(forHTTPHeaderField: name)
            }
        }

        /// The interesting parts of a Google error body: either the API format
        /// `{"error": {"code", "message", "status", "errors": [{"reason"}], "details": [{"reason"}]}}`
        /// or the OAuth format `{"error": "invalid_grant", "error_description": "..."}`.
        struct ErrorInfo {
            var message: String?
            var reasons: [String]
            var code: String?
        }

        /// RFC 3986 unreserved characters; everything else is percent-encoded in queries and form bodies.
        /// (`URLComponents.queryItems` would leave `+`, `&` or `=` alone, which Google reads differently.)
        static let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )

        static func percentEncode(_ string: String) -> String {
            string.addingPercentEncoding(withAllowedCharacters: unreserved) ?? string
        }

        static func encodedQuery(_ items: [(String, String)]) -> String {
            items.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
        }

        static func formBody(_ items: [(String, String)]) -> Data {
            Data(encodedQuery(items).utf8)
        }

        /// Appends the query items to `base`, keeping any query `base` already has.
        static func url(_ base: URL, query items: [(String, String)]) -> URL {
            guard !items.isEmpty, var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
                return base
            }
            let extra = encodedQuery(items)
            if let existing = components.percentEncodedQuery, !existing.isEmpty {
                components.percentEncodedQuery = existing + "&" + extra
            } else {
                components.percentEncodedQuery = extra
            }
            return components.url ?? base
        }

        static func checkCancellation() throws {
            if Task.isCancelled { throw DriveError.cancelled }
        }

        /// URLError cancellation and Swift task cancellation -> `.cancelled`, other URL errors -> `.network`.
        /// Everything else (e.g. file system errors) is passed through unchanged.
        static func mapError(_ error: Error) -> Error {
            if error is DriveError { return error }
            if error is CancellationError { return DriveError.cancelled }
            if let urlError = error as? URLError {
                return urlError.code == .cancelled ? DriveError.cancelled : DriveError.network(urlError)
            }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain {
                return nsError.code == URLError.Code.cancelled.rawValue ? DriveError.cancelled : DriveError.network(error)
            }
            return error
        }

        static func errorInfo(from data: Data) -> ErrorInfo {
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                // Not JSON (e.g. a proxy's HTML page): use short plain text only.
                let text = String(decoding: data.prefix(300), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let usable = !text.isEmpty && !text.hasPrefix("<")
                return ErrorInfo(message: usable ? text : nil, reasons: [], code: nil)
            }
            if let error = object["error"] as? [String: Any] {
                var reasons: [String] = []
                for key in ["errors", "details"] {
                    for entry in error[key] as? [[String: Any]] ?? [] {
                        if let reason = entry["reason"] as? String { reasons.append(reason) }
                    }
                }
                return ErrorInfo(message: error["message"] as? String, reasons: reasons, code: error["status"] as? String)
            }
            if let code = object["error"] as? String {
                let description = (object["error_description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return ErrorInfo(message: description ?? code, reasons: [code], code: code)
            }
            return ErrorInfo(message: nil, reasons: [], code: nil)
        }

        static func data(for request: URLRequest, session: URLSession) async throws -> Reply {
            try await run { finish in
                session.dataTask(with: request) { data, response, error in
                    finish(reply(data ?? Data(), response, error))
                }
            }
        }

        /// The body is streamed from `fileURL`, never loaded into memory.
        static func upload(for request: URLRequest, fromFile fileURL: URL, session: URLSession) async throws -> Reply {
            try await run { finish in
                session.uploadTask(with: request, fromFile: fileURL) { data, response, error in
                    finish(reply(data ?? Data(), response, error))
                }
            }
        }

        /// Downloads to disk. A 2xx body is moved to `staging` (replacing it); for other statuses the (small)
        /// body is returned in `Reply.data` and nothing is written. `progress` is polled about ten times per
        /// second with (bytes received, bytes expected or -1).
        static func download(
            for request: URLRequest,
            session: URLSession,
            movingTo staging: URL,
            progress: (@Sendable (_ received: Int64, _ expected: Int64) -> Void)?
        ) async throws -> Reply {
            let poller = ProgressPoller()
            defer { poller.stop() }
            return try await run(onStart: { task in
                if let progress { poller.start(polling: task, report: progress) }
            }) { finish in
                session.downloadTask(with: request) { location, response, error in
                    if let error {
                        finish(.failure(error))
                        return
                    }
                    guard let http = response as? HTTPURLResponse, let location else {
                        finish(.failure(DriveError.invalidResponse))
                        return
                    }
                    // The temporary file is deleted when this handler returns, so move or read it now.
                    if (200..<300).contains(http.statusCode) {
                        do {
                            let fileManager = FileManager.default
                            if fileManager.fileExists(atPath: staging.path) { try fileManager.removeItem(at: staging) }
                            try fileManager.moveItem(at: location, to: staging)
                            finish(.success(Reply(data: Data(), response: http)))
                        } catch {
                            finish(.failure(error))
                        }
                    } else {
                        let body = (try? Data(contentsOf: location)) ?? Data()
                        finish(.success(Reply(data: Data(body.prefix(64 * 1024)), response: http)))
                    }
                }
            }
        }

        private static func reply(_ data: Data, _ response: URLResponse?, _ error: Error?) -> Result<Reply, Error> {
            if let error { return .failure(error) }
            guard let http = response as? HTTPURLResponse else { return .failure(DriveError.invalidResponse) }
            return .success(Reply(data: data, response: http))
        }

        /// Runs the task made by `makeTask` and waits for its completion handler. Cancelling the Swift task
        /// cancels the URLSession task; errors are mapped with `mapError`.
        private static func run(
            onStart: ((URLSessionTask) -> Void)? = nil,
            _ makeTask: (_ finish: @escaping @Sendable (Result<Reply, Error>) -> Void) -> URLSessionTask
        ) async throws -> Reply {
            let canceller = TaskCanceller()
            do {
                return try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Reply, Error>) in
                        let task = makeTask { result in continuation.resume(with: result) }
                        let alreadyCancelled = !canceller.attach(task)
                        task.resume()
                        onStart?(task)
                        // Cancelling a running task makes its completion handler report URLError.cancelled.
                        if alreadyCancelled { task.cancel() }
                    }
                } onCancel: {
                    canceller.cancel()
                }
            } catch {
                throw mapError(error)
            }
        }

        /// Lets the cancellation handler reach a URLSession task that is created later.
        private final class TaskCanceller: @unchecked Sendable {
            private let lock = NSLock()
            private var task: URLSessionTask?
            private var cancelled = false

            /// Remembers `task`; returns false if cancellation was requested already.
            func attach(_ task: URLSessionTask) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                self.task = task
                return !cancelled
            }

            func cancel() {
                lock.lock()
                cancelled = true
                let task = self.task
                lock.unlock()
                task?.cancel()
            }
        }

        /// Polls a task's byte counters; works the same everywhere, unlike delegate-based progress.
        private final class ProgressPoller: @unchecked Sendable {
            private let lock = NSLock()
            private var poller: Task<Void, Never>?
            private var stopped = false

            func start(polling task: URLSessionTask, report: @escaping @Sendable (Int64, Int64) -> Void) {
                let observed = ObservedTask(task: task)
                let poller = Task.detached(priority: .utility) {
                    while !Task.isCancelled {
                        report(observed.task.countOfBytesReceived, observed.task.countOfBytesExpectedToReceive)
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                }
                lock.lock()
                let alreadyStopped = stopped
                if !alreadyStopped { self.poller = poller }
                lock.unlock()
                if alreadyStopped { poller.cancel() }
            }

            func stop() {
                lock.lock()
                stopped = true
                let poller = self.poller
                self.poller = nil
                lock.unlock()
                poller?.cancel()
            }
        }

        /// `URLSessionTask` is thread-safe but not marked Sendable in swift-corelibs-foundation.
        private struct ObservedTask: @unchecked Sendable {
            let task: URLSessionTask
        }
    }
}
