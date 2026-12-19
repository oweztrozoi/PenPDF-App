// GoogleSignIn.swift
//
// iOS-only parts of the Google sign-in: Keychain token storage and the ASWebAuthenticationSession presenter.
// The OAuth logic itself is in GoogleAuth.swift.

#if canImport(UIKit) && canImport(AuthenticationServices)
import AuthenticationServices
import Foundation
import Security
import UIKit

/// Stores the tokens as a generic password item in the Keychain. Sideloaded builds (SideStore) may be signed without
/// a usable keychain entitlement (errSecMissingEntitlement); whenever a Keychain call fails, the tokens silently go
/// to a JSON file at `fallbackFile` instead.
final class KeychainTokenStorage: TokenStorage, @unchecked Sendable {
    let service: String
    private let account = "tokens"
    private let fallback: FileTokenStorage

    init(service: String = "penpdf.google", fallbackFile: URL) {
        self.service = service
        self.fallback = FileTokenStorage(url: fallbackFile)
    }

    func load() -> GoogleTokens? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let tokens = try? JSONDecoder().decode(GoogleTokens.self, from: data) {
            return tokens
        }
        // Not in the Keychain, or the Keychain is unusable: an earlier save may have gone to the file.
        return fallback.load()
    }

    func save(_ tokens: GoogleTokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = baseQuery.merging(attributes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        if status == errSecSuccess {
            fallback.clear() // never keep a stale copy next to the Keychain item
        } else {
            fallback.save(tokens)
        }
    }

    func clear() {
        _ = SecItemDelete(baseQuery as CFDictionary)
        fallback.clear()
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// Shows Google's sign-in page in an `ASWebAuthenticationSession` (sharing Safari's cookies, so an existing Google
/// login can be reused) and completes the sign-in with `GoogleAuth`.
@MainActor
final class GoogleSignInPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum SignInError: LocalizedError {
        case couldNotStart

        var errorDescription: String? {
            tr("Das Google-Anmeldefenster konnte nicht geöffnet werden.")
        }
    }

    /// Strong reference while the sheet is shown (the session is torn down when released).
    private var session: ASWebAuthenticationSession?

    /// Throws `DriveError.cancelled` when the user closes the sheet or declines access.
    func signIn(auth: GoogleAuth) async throws {
        let pending = auth.beginAuthorization()
        let callbackURL = try await present(pending)
        try await auth.completeAuthorization(callbackURL: callbackURL, pending: pending)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let window = scene?.keyWindow ?? scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first {
            return window
        }
        if let scene { return UIWindow(windowScene: scene) }
        return ASPresentationAnchor()
    }

    private func present(_ pending: PendingAuthorization) async throws -> URL {
        let gate = GoogleSignInCallbackGate()
        // Explicitly @Sendable (thus not main-actor isolated): the handler may be called on any thread.
        let completion: ASWebAuthenticationSession.CompletionHandler = { @Sendable callbackURL, error in
            if let callbackURL {
                gate.finish(.success(callbackURL))
            } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                gate.finish(.failure(DriveError.cancelled))
            } else {
                gate.finish(.failure(error ?? DriveError.invalidResponse))
            }
        }
        let session: ASWebAuthenticationSession
        if #available(iOS 17.4, *) {
            session = ASWebAuthenticationSession(
                url: pending.url, callback: .customScheme(pending.callbackScheme), completionHandler: completion
            )
        } else {
            session = ASWebAuthenticationSession(
                url: pending.url, callbackURLScheme: pending.callbackScheme, completionHandler: completion
            )
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false

        self.session?.cancel() // only one sign-in sheet at a time
        self.session = session
        defer {
            // The calling task was cancelled: close the sheet (no effect on a finished session).
            if Task.isCancelled { session.cancel() }
            if self.session === session { self.session = nil }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                gate.attach(continuation)
                // Already cancelled: the cancellation handler has resumed the continuation, don't show the sheet.
                guard !Task.isCancelled else { return }
                if !session.start() {
                    gate.finish(.failure(SignInError.couldNotStart))
                }
            }
        } onCancel: {
            gate.finish(.failure(DriveError.cancelled))
        }
    }
}

/// Hands the first result of a web authentication session to the waiting continuation, exactly once, whichever
/// thread it arrives on and even if it arrives before the continuation exists.
private final class GoogleSignInCallbackGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?
    private var delivered = false

    func attach(_ continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        if let result {
            delivered = true
            self.result = nil
            lock.unlock()
            continuation.resume(with: result)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func finish(_ result: Result<URL, Error>) {
        lock.lock()
        guard !delivered, self.result == nil else {
            lock.unlock()
            return
        }
        if let continuation {
            self.continuation = nil
            delivered = true
            lock.unlock()
            continuation.resume(with: result)
        } else {
            self.result = result
            lock.unlock()
        }
    }
}
#endif
