import Foundation
import Testing

@testable import VoxCarrelCore

/// Hardcover as a test has it answer: each request is kept, and answered in turn.
final class FakeHardcover: AudibleTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(Data, Int)] = []
    private var kept: [URLRequest] = []
    var fails = false

    var asked: [URLRequest] { lock.withLock { kept } }

    func answer(_ object: Any, status: Int = 200) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        lock.withLock { answers.append((data, status)) }
    }

    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        if fails { throw AudibleAccountError.notReachable }
        return lock.withLock {
            kept.append(request)
            return answers.isEmpty ? (Data("{}".utf8), 404) : answers.removeFirst()
        }
    }

    /// The fields of a form that was sent.
    static func form(_ request: URLRequest) -> [String: String] {
        var parts = URLComponents()
        parts.percentEncodedQuery = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        return Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }
}

/// HC1–HC6: signing in to Hardcover and reading a library from it.
@Suite struct HardcoverTests {
    let clientId = "client-of-a-test"
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func HC1_aSignInBeginsWithAPageOnHardcoverAndAProofOfItsOwn() throws {
        let attempt = HardcoverLink.begin(clientId: clientId, port: 51_234, state: "STATE", verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let page = try #require(URLComponents(url: attempt.page, resolvingAgainstBaseURL: false))
        #expect(page.scheme == "https" && page.host == "hardcover.app" && page.path == "/oauth2/authorize")
        let fields = Dictionary(uniqueKeysWithValues: (page.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(fields["response_type"] == "code" && fields["client_id"] == clientId && fields["state"] == "STATE")
        #expect(fields["redirect_uri"] == "http://127.0.0.1:51234/hardcover/callback" && attempt.returnAddress == fields["redirect_uri"])
        #expect(fields["scope"] == "read:library write:library read:catalog read:me")
        // The proof is the secret hashed, as the standard's own example has it; the secret itself is not sent.
        #expect(fields["code_challenge"] == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM" && fields["code_challenge_method"] == "S256")
        #expect(!attempt.page.absoluteString.contains(attempt.verifier))
        // Left to itself, each sign-in has a state and a secret of its own, long enough to be one.
        let one = HardcoverLink.begin(clientId: clientId, port: 1)
        let two = HardcoverLink.begin(clientId: clientId, port: 1)
        #expect(one.state != two.state && one.verifier != two.verifier && one.verifier.count >= 43 && one.state.count >= 20)
        #expect(one.verifier.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) })
    }

    @Test func HC2_onlyTheAnswerToThisSignInIsTaken() throws {
        let attempt = HardcoverLink.begin(clientId: clientId, port: 5, state: "STATE", verifier: "v")
        func back(_ query: String, path: String = "/hardcover/callback") -> URL { URL(string: "http://127.0.0.1:5\(path)?\(query)")! }
        #expect(try HardcoverLink.code(in: back("code=C0DE&state=STATE&iss=https%3A%2F%2Fapi.hardcover.app"), for: attempt) == "C0DE")
        #expect(try HardcoverLink.code(in: back("state=STATE&code=C0DE"), for: attempt) == "C0DE")
        // Another sign-in's answer, another sender, another path, or no code: not used.
        for wrong in [
            back("code=C0DE&state=OTHER"), back("code=C0DE"), back("state=STATE"), back("code=&state=STATE"),
            back("code=C0DE&state=STATE&iss=https%3A%2F%2Fexample.com"), back("code=C0DE&state=STATE", path: "/elsewhere"),
        ] {
            #expect(throws: HardcoverError.notThisSignIn) { _ = try HardcoverLink.code(in: wrong, for: attempt) }
        }
        // The owner said no; or Hardcover gave another reason.
        #expect(throws: HardcoverError.denied) { _ = try HardcoverLink.code(in: back("error=access_denied&state=STATE"), for: attempt) }
        #expect(throws: HardcoverError.refused(0, "bad scope")) {
            _ = try HardcoverLink.code(in: back("error=invalid_scope&error_description=bad%20scope&state=STATE"), for: attempt)
        }
    }

    @Test func HC3_theCodeIsExchangedForKeysAndTheKeysAreRenewedAndGivenUp() async throws {
        let hardcover = FakeHardcover()
        let attempt = HardcoverLink.begin(clientId: clientId, port: 5, state: "STATE", verifier: "SECRET+/=")
        hardcover.answer(["access_token": "hc_at_one", "refresh_token": "hc_rt_one", "expires_in": 604_800])
        let session = try await HardcoverLink.exchange(code: "C0DE", for: attempt, clientId: clientId, transport: hardcover, now: now)
        #expect(session == HardcoverSession(accessToken: "hc_at_one", refreshToken: "hc_rt_one", expiresAt: now.addingTimeInterval(604_800)))
        var request = try #require(hardcover.asked.last)
        #expect(request.url == HardcoverLink.tokenAddress && request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        // The secret goes now, and only now, as it is; no client secret exists to send.
        #expect(FakeHardcover.form(request) == [
            "grant_type": "authorization_code", "code": "C0DE", "redirect_uri": "http://127.0.0.1:5/hardcover/callback",
            "client_id": clientId, "code_verifier": "SECRET+/=",
        ])
        // A week's key with six days left is not renewed yet; with less than a day left it is.
        #expect(!session.needsRenewing(now: now.addingTimeInterval(86_400)) && session.needsRenewing(now: now.addingTimeInterval(520_000)))
        #expect(!HardcoverSession(accessToken: "a", refreshToken: nil, expiresAt: nil).needsRenewing(now: now))

        hardcover.answer(["access_token": "hc_at_two", "refresh_token": "hc_rt_two", "expires_in": 604_800])
        let renewed = try await HardcoverLink.renew(session, clientId: clientId, transport: hardcover, now: now)
        #expect(renewed.accessToken == "hc_at_two" && renewed.refreshToken == "hc_rt_two")
        request = try #require(hardcover.asked.last)
        #expect(FakeHardcover.form(request) == ["grant_type": "refresh_token", "refresh_token": "hc_rt_one", "client_id": clientId])

        // A key Hardcover no longer takes: signed out, and said so. Busy, refused, unreadable, unreachable: each its own.
        hardcover.answer(["error": "invalid_grant"], status: 400)
        await #expect(throws: HardcoverError.signedOut) { _ = try await HardcoverLink.renew(renewed, clientId: clientId, transport: hardcover) }
        hardcover.answer([:], status: 503)
        await #expect(throws: HardcoverError.busy(503)) { _ = try await HardcoverLink.renew(renewed, clientId: clientId, transport: hardcover) }
        hardcover.answer(["error": "invalid_client", "error_description": "unknown app"], status: 401)
        await #expect(throws: HardcoverError.refused(401, "unknown app")) {
            _ = try await HardcoverLink.exchange(code: "C", for: attempt, clientId: clientId, transport: hardcover)
        }
        hardcover.answer(["nothing": true])
        await #expect(throws: HardcoverError.unreadable) { _ = try await HardcoverLink.renew(renewed, clientId: clientId, transport: hardcover) }
        await #expect(throws: HardcoverError.signedOut) {
            _ = try await HardcoverLink.renew(HardcoverSession(accessToken: "a", refreshToken: nil, expiresAt: nil), clientId: clientId, transport: hardcover)
        }
        hardcover.fails = true
        await #expect(throws: HardcoverError.notReachable) { _ = try await HardcoverLink.renew(renewed, clientId: clientId, transport: hardcover) }
        hardcover.fails = false

        // Signing out tells Hardcover, with the key that ends both.
        hardcover.answer([:])
        #expect(await HardcoverLink.end(renewed, clientId: clientId, transport: hardcover))
        request = try #require(hardcover.asked.last)
        #expect(request.url == HardcoverLink.revokeAddress && FakeHardcover.form(request) == ["token": "hc_rt_two", "client_id": clientId])
        hardcover.answer([:], status: 500)
        #expect(await HardcoverLink.end(renewed, clientId: clientId, transport: hardcover) == false)
    }

    private let session = HardcoverSession(accessToken: "hc_at_test", refreshToken: "hc_rt_test", expiresAt: nil)

    private func entry(_ id: Int, title: String, status: Int = 2, extra: [String: Any] = [:]) -> [String: Any] {
        var item: [String: Any] = [
            "id": id, "book_id": id + 1_000, "status_id": status, "rating": NSNull(), "privacy_setting_id": 3,
            "updated_at": "2026-11-28T11:43:37.812+00:00", "book": ["title": title], "edition": NSNull(), "user_book_reads": [],
        ]
        for (key, value) in extra { item[key] = value }
        return item
    }

    @Test func HC4_theLibraryIsReadWithItsEditionsAndWhereEachBookHasGotTo() async throws {
        let hardcover = FakeHardcover()
        hardcover.answer(["data": ["me": [["id": 77, "username": "ann"]]]])
        let account = try await HardcoverLibraryReader.account(session: session, transport: hardcover)
        #expect(account.id == 77 && account.name == "ann")
        var request = try #require(hardcover.asked.last)
        #expect(request.url == HardcoverLibraryReader.address && request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer hc_at_test")

        let audio: [String: Any] = ["id": 9, "isbn_13": NSNull(), "isbn_10": "", "asin": "B000TEST01", "pages": NSNull(), "audio_seconds": 36_000, "reading_format_id": 2]
        let paper: [String: Any] = ["id": 8, "isbn_13": "9780000000002", "isbn_10": "0000000000", "asin": NSNull(), "pages": 400, "audio_seconds": NSNull(), "reading_format_id": 1]
        hardcover.answer(["data": ["user_books": [
            entry(1, title: "The Long Road", extra: [
                "rating": 4.5, "edition": paper,
                "user_book_reads": [["id": 501, "progress_pages": 100, "progress_seconds": NSNull(), "started_at": "2026-11-01", "edition": paper]],
            ]),
            entry(2, title: "The Tide Table", extra: [
                "rating": "3.0", "edition": audio,
                "user_book_reads": [["id": 502, "progress_pages": NSNull(), "progress_seconds": 9_000, "started_at": NSNull(), "edition": audio]],
            ]),
            entry(3, title: "Unbegun", status: 1), entry(4, title: "Unknown", status: 99), ["nothing": "of use"],
        ]]])
        let books = try await HardcoverLibraryReader.books(of: 77, session: session, transport: hardcover)
        #expect(books.map(\.title) == ["The Long Road", "The Tide Table", "Unbegun", "Unknown"])
        let road = books[0]
        #expect(road.id == 1 && road.bookId == 1_001 && road.status == .reading && road.rating == 4.5 && road.privacy == 3)
        #expect(road.edition?.isbn13 == "9780000000002" && road.edition?.pages == 400 && road.edition?.isAudiobook == false)
        #expect(road.read?.id == 501 && road.read?.pages == 100 && road.read?.fraction == 0.25)
        #expect(road.updated == Date(timeIntervalSince1970: 1_795_866_217.812))
        let tide = books[1]
        #expect(tide.rating == 3 && tide.edition?.asin == "B000TEST01" && tide.edition?.isbn10 == nil && tide.edition?.isAudiobook == true)
        #expect(tide.read?.seconds == 9_000 && tide.read?.fraction == 0.25)
        #expect(books[2].status == .wantToRead && books[2].read == nil && books[2].rating == nil && books[2].edition == nil)
        // A status this code does not know is no status, and the book is still listed.
        #expect(books[3].status == nil)
        // One question was asked for the library: this user's, a hundred at a time from the start.
        request = try #require(hardcover.asked.last)
        let sent = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect((sent["variables"] as? [String: Int]) == ["user": 77, "limit": 100, "offset": 0])
        #expect((sent["query"] as? String)?.contains("user_books(where: {user_id: {_eq: $user}}") == true)
        #expect(hardcover.asked.count == 2)
    }

    @Test func HC5_aLongLibraryIsReadAPageAtATime() async throws {
        let hardcover = FakeHardcover()
        hardcover.answer(["data": ["user_books": (1...100).map { entry($0, title: "Book \($0)") }]])
        hardcover.answer(["data": ["user_books": (95...130).map { entry($0, title: "Book \($0)") }]])
        let books = try await HardcoverLibraryReader.books(of: 77, session: session, transport: hardcover)
        // A book given twice where two pages meet is listed once.
        #expect(books.count == 130 && Set(books.map(\.id)).count == 130 && hardcover.asked.count == 2)
        let second = try #require(try JSONSerialization.jsonObject(with: hardcover.asked[1].httpBody ?? Data()) as? [String: Any])
        #expect((second["variables"] as? [String: Int])?["offset"] == 100)
    }

    @Test func HC6_whyHardcoverCouldNotBeAskedIsSaidAsWhatItIs() async throws {
        let hardcover = FakeHardcover()
        hardcover.answer(["error": "invalid_token"], status: 401)
        await #expect(throws: HardcoverError.signedOut) { _ = try await HardcoverLibraryReader.account(session: session, transport: hardcover) }
        hardcover.answer(["error": "Too Many Requests"], status: 429)
        await #expect(throws: HardcoverError.busy(429)) { _ = try await HardcoverLibraryReader.account(session: session, transport: hardcover) }
        hardcover.answer(["error": "insufficient_scope", "error_description": "needs read:library"], status: 403)
        await #expect(throws: HardcoverError.refused(403, "needs read:library")) {
            _ = try await HardcoverLibraryReader.books(of: 1, session: session, transport: hardcover)
        }
        hardcover.answer(["errors": [["message": "field not found"]]])
        await #expect(throws: HardcoverError.refused(200, "field not found")) {
            _ = try await HardcoverLibraryReader.books(of: 1, session: session, transport: hardcover)
        }
        hardcover.answer(["data": ["something": "else"]])
        await #expect(throws: HardcoverError.unreadable) { _ = try await HardcoverLibraryReader.books(of: 1, session: session, transport: hardcover) }
        hardcover.answer(["data": ["me": []]])
        await #expect(throws: HardcoverError.unreadable) { _ = try await HardcoverLibraryReader.account(session: session, transport: hardcover) }
        hardcover.fails = true
        await #expect(throws: HardcoverError.notReachable) { _ = try await HardcoverLibraryReader.account(session: session, transport: hardcover) }
    }
}
