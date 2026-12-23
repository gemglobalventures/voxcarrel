import Foundation

/// Why Readwise could not be signed in to.
public enum ReadwiseLinkError: Error, Equatable {
    /// The owner said no on Readwise's page.
    case denied
    /// What came back is not the answer to the sign-in that was begun: it is not used.
    case notThisSignIn
    /// Readwise refused, with this status; 0 when it said so on the way back.
    case refused(Int)
    /// The sign-in has run out or been taken away: only signing in again helps.
    case signedOut
    case notReachable
    /// Readwise cannot answer for now.
    case busy
    case unreadable
}

/// A sign-in to Readwise: the keys it gave, and when the first of them runs out.
/// Kept only where the app keeps keys; never written to the preferences or a log.
public struct ReadwiseSession: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?

    public init(accessToken: String, refreshToken: String?, expiresAt: Date?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    /// Whether the key should be renewed before it is used: it has less than 30 days of
    /// its ten months left.
    public func needsRenewing(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) < 30 * 86_400
    }
}

/// What Readwise is asked with: the token the owner pasted, or the key of a sign-in.
public enum ReadwiseKey: Equatable, Sendable {
    case token(String)
    case signIn(String)

    /// The request's Authorization line; nil for what could not be a key, which is sent nowhere.
    public var authorization: String? {
        let (kind, text) = switch self {
        case .token(let text): ("Token", text)
        case .signIn(let text): ("Bearer", text)
        }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return nil }
        return "\(kind) \(key)"
    }
}

/// Signing in to Readwise, as `HardcoverLink` does to Hardcover: the owner approves on
/// Readwise's page, in their browser, and comes back to an address on this Mac with a
/// code, which is exchanged for keys. The app never has the password.
public enum ReadwiseLink {
    /// What Readwise knows the app by. It is no secret: there is none.
    public static let clientId = "saDV4p7aAbtap2em7ru2FKbhfmKLgeOCRSe0teu1"
    static let authorizeAddress = URL(string: "https://readwise.io/o/authorize/")!
    static let tokenAddress = URL(string: "https://readwise.io/o/token/")!
    static let revokeAddress = URL(string: "https://readwise.io/o/revoke-token/")!
    /// The path the owner is sent back to on this Mac, as the app is registered with Readwise.
    public static let returnPath = "/readwise/callback"
    /// Only to read: nothing of the account can be changed with it.
    static let scope = "read"

    /// One sign-in that has been begun.
    public struct Attempt: Equatable, Sendable {
        public var state: String
        /// The secret the proof was made from; given only when the code is exchanged.
        public var verifier: String
        public var returnAddress: String
        /// Readwise's page for the owner to approve on.
        public var page: URL
    }

    /// Begins a sign-in: makes its state and its proof, and the page to open.
    public static func begin(port: Int, state: String? = nil, verifier: String? = nil) -> Attempt {
        let state = state ?? HardcoverLink.random(bytes: 24)
        let verifier = verifier ?? HardcoverLink.random(bytes: 48)
        let back = "http://127.0.0.1:\(port)\(returnPath)"
        var page = URLComponents(url: authorizeAddress, resolvingAgainstBaseURL: false)!
        page.queryItems = [
            URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: back), URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: HardcoverLink.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return Attempt(state: state, verifier: verifier, returnAddress: back, page: page.url!)
    }

    /// The code in the address the owner came back to: only an answer to this very sign-in.
    public static func code(in returned: URL, for attempt: Attempt) throws -> String {
        let items = URLComponents(url: returned, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard returned.path == returnPath, value("state") == attempt.state else { throw ReadwiseLinkError.notThisSignIn }
        if let refusal = value("error") {
            throw refusal == "access_denied" ? ReadwiseLinkError.denied : ReadwiseLinkError.refused(0)
        }
        guard let code = value("code"), !code.isEmpty else { throw ReadwiseLinkError.notThisSignIn }
        return code
    }

    /// Exchanges the code for keys.
    public static func exchange(
        code: String, for attempt: Attempt, transport: any AudibleTransport, now: Date = Date()
    ) async throws -> ReadwiseSession {
        try await session(
            from: [
                ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", attempt.returnAddress),
                ("client_id", clientId), ("code_verifier", attempt.verifier),
            ], transport: transport, now: now)
    }

    /// Renews the keys. What comes back is to be kept in their place at once.
    public static func renew(
        _ session: ReadwiseSession, transport: any AudibleTransport, now: Date = Date()
    ) async throws -> ReadwiseSession {
        guard let refresh = session.refreshToken else { throw ReadwiseLinkError.signedOut }
        var renewed = try await Self.session(
            from: [("grant_type", "refresh_token"), ("refresh_token", refresh), ("client_id", clientId)],
            transport: transport, now: now)
        renewed.refreshToken = renewed.refreshToken ?? refresh
        return renewed
    }

    /// Tells Readwise the sign-in is over. True when Readwise said so.
    @discardableResult
    public static func end(_ session: ReadwiseSession, transport: any AudibleTransport) async -> Bool {
        let request = HardcoverLink.form(
            revokeAddress, [("token", session.refreshToken ?? session.accessToken), ("client_id", clientId)])
        guard let answer = try? await transport.send(request) else { return false }
        return (200..<300).contains(answer.status)
    }

    private static func session(
        from fields: [(String, String)], transport: any AudibleTransport, now: Date
    ) async throws -> ReadwiseSession {
        let (data, status): (Data, Int)
        do {
            (data, status) = try await transport.send(HardcoverLink.form(tokenAddress, fields))
        } catch {
            throw ReadwiseLinkError.notReachable
        }
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200 else {
            if status == 429 || status >= 500 { throw ReadwiseLinkError.busy }
            if (answer?["error"] as? String) == "invalid_grant" { throw ReadwiseLinkError.signedOut }
            throw ReadwiseLinkError.refused(status)
        }
        guard let access = answer?["access_token"] as? String, !access.isEmpty else { throw ReadwiseLinkError.unreadable }
        let lasts = (answer?["expires_in"] as? NSNumber)?.doubleValue
        return ReadwiseSession(
            accessToken: access, refreshToken: answer?["refresh_token"] as? String,
            expiresAt: lasts.map { now.addingTimeInterval($0) })
    }
}
