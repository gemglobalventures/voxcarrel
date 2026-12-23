import CryptoKit
import Foundation
import Security

/// Why Hardcover could not be signed in to, or asked.
public enum HardcoverError: Error, Equatable {
    /// The owner said no on Hardcover's page.
    case denied
    /// What came back is not the answer to the sign-in that was begun: it is not used.
    case notThisSignIn
    /// Hardcover refused the sign-in or the request; its own word for why, when it gave one.
    case refused(Int, String?)
    /// The sign-in has run out or been taken away: only signing in again helps.
    case signedOut
    /// There was no answer: no network, or the address could not be reached.
    case notReachable
    /// Hardcover answered that it cannot serve the request for now (too many at once, or a fault of its own).
    case busy(Int)
    /// Hardcover answered, but not with what was asked for.
    case unreadable
}

/// A sign-in to Hardcover: the keys it gave, and when the first of them runs out.
/// Kept only where the app keeps keys; never written to the preferences or a log.
public struct HardcoverSession: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?

    public init(accessToken: String, refreshToken: String?, expiresAt: Date?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    /// Whether the key should be renewed before it is used: it has less than a day left.
    public func needsRenewing(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) < 86_400
    }
}

/// Signing in to Hardcover as its own guide for desktop apps describes: the owner
/// approves on Hardcover's page, in their browser, and is sent back to an address on
/// this Mac with a code, which is exchanged for keys. The app never has the password.
/// A proof made at the start (PKCE) ties the code to the sign-in that asked for it.
public enum HardcoverLink {
    public static let authorizeAddress = URL(string: "https://hardcover.app/oauth2/authorize")!
    public static let tokenAddress = URL(string: "https://api.hardcover.app/oauth2/token")!
    public static let revokeAddress = URL(string: "https://api.hardcover.app/oauth2/revoke")!
    /// Who Hardcover says it is on the way back.
    public static let issuer = "https://api.hardcover.app"
    /// The path the owner is sent back to on this Mac, as the app is registered with Hardcover.
    public static let returnPath = "/hardcover/callback"
    /// What is asked for: the owner's library to read and to change, the catalogue to
    /// look books up in, and which account this is.
    public static let scopes = ["read:library", "write:library", "read:catalog", "read:me"]

    /// One sign-in that has been begun.
    public struct Attempt: Equatable, Sendable {
        /// Sent out and expected back unchanged.
        public var state: String
        /// The secret the proof was made from; given only when the code is exchanged.
        public var verifier: String
        /// Where on this Mac the owner is sent back to.
        public var returnAddress: String
        /// Hardcover's page for the owner to approve on.
        public var page: URL
    }

    /// The address the owner is sent back to, for a port this Mac is listening on.
    public static func returnAddress(port: Int) -> String { "http://127.0.0.1:\(port)\(returnPath)" }

    /// Letters and digits that are safe in an address, from random bytes.
    static func random(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return encoded(Data(bytes))
    }

    static func encoded(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The proof sent at the start: the secret, hashed.
    static func challenge(for verifier: String) -> String {
        encoded(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// Begins a sign-in: makes its state and its proof, and the page to open.
    public static func begin(clientId: String, port: Int, state: String? = nil, verifier: String? = nil) -> Attempt {
        let state = state ?? random(bytes: 24)
        let verifier = verifier ?? random(bytes: 48)
        let back = returnAddress(port: port)
        var page = URLComponents(url: authorizeAddress, resolvingAgainstBaseURL: false)!
        page.queryItems = [
            URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: back), URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state), URLQueryItem(name: "code_challenge", value: challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return Attempt(state: state, verifier: verifier, returnAddress: back, page: page.url!)
    }

    /// The code in the address the owner came back to. Only an answer to this very
    /// sign-in, from Hardcover itself, is used.
    public static func code(in returned: URL, for attempt: Attempt) throws -> String {
        let items = URLComponents(url: returned, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard returned.path == returnPath, value("state") == attempt.state else { throw HardcoverError.notThisSignIn }
        if let issuer = value("iss"), !issuer.isEmpty, issuer != Self.issuer { throw HardcoverError.notThisSignIn }
        if let refusal = value("error") {
            throw refusal == "access_denied" ? HardcoverError.denied : HardcoverError.refused(0, value("error_description") ?? refusal)
        }
        guard let code = value("code"), !code.isEmpty else { throw HardcoverError.notThisSignIn }
        return code
    }

    /// A form to send; `ReadwiseLink` sends its own the same way.
    static func form(_ address: URL, _ fields: [(String, String)]) -> URLRequest {
        var body = URLComponents()
        body.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // A plus sign in a form stands for a space: it is written out.
        request.httpBody = Data((body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        return request
    }

    private static func session(from data: Data, status: Int, keeping old: String? = nil, now: Date) throws -> HardcoverSession {
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200 else {
            if AudibleAccountError.saysNotNow(status) { throw HardcoverError.busy(status) }
            let why = answer?["error_description"] as? String ?? answer?["error"] as? String
            if (answer?["error"] as? String) == "invalid_grant" { throw HardcoverError.signedOut }
            throw HardcoverError.refused(status, why)
        }
        guard let answer, let access = answer["access_token"] as? String, !access.isEmpty else { throw HardcoverError.unreadable }
        let lasts = (answer["expires_in"] as? NSNumber)?.doubleValue
        return HardcoverSession(
            accessToken: access, refreshToken: answer["refresh_token"] as? String ?? old,
            expiresAt: lasts.map { now.addingTimeInterval($0) })
    }

    private static func send(_ request: URLRequest, _ transport: any AudibleTransport) async throws -> (data: Data, status: Int) {
        do {
            return try await transport.send(request)
        } catch {
            throw HardcoverError.notReachable
        }
    }

    /// Exchanges the code for keys.
    public static func exchange(
        code: String, for attempt: Attempt, clientId: String, transport: any AudibleTransport, now: Date = Date()
    ) async throws -> HardcoverSession {
        let request = form(tokenAddress, [
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", attempt.returnAddress),
            ("client_id", clientId), ("code_verifier", attempt.verifier),
        ])
        let (data, status) = try await send(request, transport)
        return try session(from: data, status: status, now: now)
    }

    /// Renews the keys with the one kept for that. The key spent is of no use again:
    /// what comes back is to be kept in its place at once.
    public static func renew(
        _ session: HardcoverSession, clientId: String, transport: any AudibleTransport, now: Date = Date()
    ) async throws -> HardcoverSession {
        guard let refresh = session.refreshToken else { throw HardcoverError.signedOut }
        let request = form(tokenAddress, [("grant_type", "refresh_token"), ("refresh_token", refresh), ("client_id", clientId)])
        let (data, status) = try await send(request, transport)
        return try Self.session(from: data, status: status, now: now)
    }

    /// Tells Hardcover the sign-in is over, so that it is no longer listed among the
    /// owner's connected apps. True when Hardcover said so.
    @discardableResult
    public static func end(_ session: HardcoverSession, clientId: String, transport: any AudibleTransport) async -> Bool {
        let request = form(revokeAddress, [("token", session.refreshToken ?? session.accessToken), ("client_id", clientId)])
        guard let answer = try? await send(request, transport) else { return false }
        return (200..<300).contains(answer.status)
    }
}
