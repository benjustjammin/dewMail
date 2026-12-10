import AuthenticationServices
import CryptoKit
import Foundation
import Security

/// Google sign-in for Gmail (OAuth with PKCE, the way Google wants native apps to do it). The app is "Internal" to
/// the automate.co.uk Workspace, so there's no consent review. The refresh token stays in this device's Keychain.
@MainActor
final class GoogleAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let clientID = "1053090251426-59kv05645uskdku35l40b15uprps0ffb.apps.googleusercontent.com"
    private static let scheme = "com.googleusercontent.apps.1053090251426-59kv05645uskdku35l40b15uprps0ffb"
    private static let redirect = scheme + ":/oauth2redirect"
    /// gmail.modify for reading, labels and sending through the API; mail.google.com for sending over Gmail's SMTP,
    /// which per-person tracking needs (one copy to each person, all showing the same To and Cc).
    fileprivate static let scopes = "openid email https://www.googleapis.com/auth/gmail.modify https://mail.google.com/"

    private(set) var email: String?
    private var accessToken: String?
    private var expiry = Date.distantPast
    private var session: ASWebAuthenticationSession?
    /// nil: the main (Workspace) account, signed in on each device. Otherwise another Google account added in
    /// Settings, whose sign-in is kept in iCloud Keychain so every device has it.
    let accountID: String?

    init(account: String? = nil, email: String? = nil) {
        accountID = account
        self.email = account == nil ? UserDefaults.standard.string(forKey: "accountEmail") : email
    }

    private var refreshToken: String? { accountID.map(AccountKeychain.read) ?? Keychain.read("refreshToken") }
    private func forgetRefreshToken() {
        if let accountID { AccountKeychain.delete(accountID) } else { Keychain.delete("refreshToken") }
    }

    var isSignedIn: Bool { refreshToken != nil }

    /// Another Google account (a personal Gmail): Google's sign-in, letting you pick the account. Returns its address
    /// and the token to keep.
    static func signInAnother() async throws -> (email: String, refreshToken: String) {
        let auth = GoogleAuth(account: "new")
        let tokens = try await auth.authorize(scopes: scopes, selectAccount: true, ownSignIn: false)
        guard let refresh = tokens.refresh_token else { throw AuthError.noRefreshToken }
        guard let email = tokens.id_token.flatMap(emailInIDToken) else { throw AuthError.google("Google didn't say which account that was.") }
        return (email, refresh)
    }

    // MARK: Signing in

    func signIn() async throws {
        let tokens = try await authorize(scopes: Self.scopes)
        guard let refresh = tokens.refresh_token else { throw AuthError.noRefreshToken }
        Keychain.write("refreshToken", refresh)
        store(tokens)
        email = tokens.id_token.flatMap(Self.emailInIDToken)
        UserDefaults.standard.set(email, forKey: "accountEmail")
    }

    /// A separate grant that can only see emails' headers (who from, subject, labels; never what they say), for the
    /// tracking server to spot new mail and alert the iPhone at once. It doesn't touch this device's own sign-in.
    func headerOnlyGrant() async throws -> String {
        let tokens = try await authorize(scopes: "https://www.googleapis.com/auth/gmail.metadata", hint: email, ownSignIn: false)
        guard let refresh = tokens.refresh_token else { throw AuthError.noRefreshToken }
        return refresh
    }

    /// A separate grant to answer invitations on your Google Calendar (events only), asked for the first time you
    /// answer one. Kept apart from the Gmail sign-in, which it never changes.
    private var calendarAccess: String?
    private var calendarExpiry = Date.distantPast

    func calendarToken() async throws -> String {
        if let calendarAccess, calendarExpiry.timeIntervalSinceNow > 60 { return calendarAccess }
        let tokens: Tokens
        if let refresh = Keychain.read("calendarRefreshToken") {
            do {
                tokens = try await tokenRequest(["refresh_token": refresh, "grant_type": "refresh_token"], ownSignIn: false)
            } catch {
                Keychain.delete("calendarRefreshToken")   // withdrawn: ask again next time
                throw error
            }
        } else {
            tokens = try await authorize(scopes: "https://www.googleapis.com/auth/calendar.events", hint: email, ownSignIn: false)
            guard let refresh = tokens.refresh_token else { throw AuthError.noRefreshToken }
            Keychain.write("calendarRefreshToken", refresh)
        }
        calendarAccess = tokens.access_token
        calendarExpiry = Date().addingTimeInterval(tokens.expires_in)
        return tokens.access_token
    }

    /// Google's sign-in page, then the code swapped for tokens.
    private func authorize(scopes: String, hint: String? = nil, selectAccount: Bool = false, ownSignIn: Bool = true) async throws -> Tokens {
        let verifier = Self.randomString()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var parts = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        parts.queryItems = [
            .init(name: "client_id", value: Self.clientID), .init(name: "redirect_uri", value: Self.redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: scopes),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type", value: "offline"), .init(name: "prompt", value: selectAccount ? "select_account consent" : "consent"),
        ]
        if let hint { parts.queryItems?.append(.init(name: "login_hint", value: hint)) }
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: parts.url!, callback: .customScheme(Self.scheme)) { url, error in
                if let url { continuation.resume(returning: url) } else { continuation.resume(throwing: error ?? AuthError.cancelled) }
            }
            session.presentationContextProvider = self
            self.session = session
            session.start()
        }
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value
        else { throw AuthError.cancelled }
        return try await tokenRequest(["code": code, "code_verifier": verifier, "grant_type": "authorization_code",
                                       "redirect_uri": Self.redirect], ownSignIn: ownSignIn)
    }

    func signOut() {
        Keychain.delete("refreshToken")
        Keychain.delete("calendarRefreshToken")
        calendarAccess = nil
        accessToken = nil
        email = nil
        UserDefaults.standard.removeObject(forKey: "accountEmail")
    }

    /// A current access token, refreshed when it's about to expire.
    func token() async throws -> String {
        if let accessToken, expiry.timeIntervalSinceNow > 60 { return accessToken }
        guard let refresh = refreshToken else { throw AuthError.signedOut }
        store(try await tokenRequest(["refresh_token": refresh, "grant_type": "refresh_token"]))
        return accessToken!
    }

    // MARK: Plumbing

    private struct Tokens: Decodable {
        let access_token: String
        let expires_in: Double
        let refresh_token: String?
        let id_token: String?
        let scope: String?
    }

    /// Whether this device's sign-in includes Gmail's full access (needed for SMTP). Older sign-ins don't, until you
    /// sign in again.
    var hasFullMailAccess: Bool {
        accountID != nil || UserDefaults.standard.string(forKey: "grantedScope")?.contains("https://mail.google.com/") == true
    }

    enum AuthError: LocalizedError {
        case cancelled, signedOut, noRefreshToken, google(String)
        var errorDescription: String? {
            switch self {
            case .cancelled: "Sign-in was cancelled."
            case .signedOut: "Sign in to your Google account."
            case .noRefreshToken: "Google didn't allow offline access. Try signing in again."
            case .google(let message): message
            }
        }
    }

    /// `ownSignIn`: a failure means this device's sign-in was withdrawn (not so for the server's header grant).
    private func tokenRequest(_ fields: [String: String], ownSignIn: Bool = true) async throws -> Tokens {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = (fields.merging(["client_id": Self.clientID]) { a, _ in a }).map { URLQueryItem(name: $0, value: $1) }
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await URLSession.mail.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            if ownSignIn, (response as? HTTPURLResponse)?.statusCode == 400 { forgetRefreshToken() }   // revoked
            throw AuthError.google(String(data: data, encoding: .utf8) ?? "Google sign-in failed.")
        }
        return try JSONDecoder().decode(Tokens.self, from: data)
    }

    private func store(_ tokens: Tokens) {
        accessToken = tokens.access_token
        expiry = Date().addingTimeInterval(tokens.expires_in)
        if accountID == nil, let scope = tokens.scope { UserDefaults.standard.set(scope, forKey: "grantedScope") }
    }

    private static func emailInIDToken(_ token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return claims["email"] as? String
    }

    static func randomString(_ bytes: Int = 32) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return data.base64URL
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if os(macOS)
            NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
            #else
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
            #endif
        }
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// This device's Keychain (the refresh token and the tracking key).
enum Keychain {
    private static let service = "com.automate.dewmail"

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ account: String, _ value: String) {
        delete(account)
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
                                   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete(_ account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
    }
}
