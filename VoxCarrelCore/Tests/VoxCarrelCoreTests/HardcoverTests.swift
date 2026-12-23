import Foundation
import GRDB
import Testing
import VoxCarrelFixtures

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

    func answer(text: String, status: Int = 200) {
        lock.withLock { answers.append((Data(text.utf8), status)) }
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
                "latest": [["id": 501, "started_at": "2026-11-01", "finished_at": NSNull()]],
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
        // The latest read and its days, where Hardcover gives one; none where it does not.
        #expect(road.latest == HardcoverReadDays(id: 501, started: "2026-11-01", finished: nil) && books[2].latest == nil)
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

    @Test func HC7_booksAreMatchedByANumberTheyShareOrByTitleWithAnAuthor() {
        func theirs(_ id: Int, _ title: String, _ authors: [String], asin: String? = nil, isbn13: String? = nil, isbn10: String? = nil, readASIN: String? = nil)
            -> HardcoverOwnedBook
        {
            let edition = HardcoverEdition(id: id * 10, isbn13: isbn13, isbn10: isbn10, asin: asin)
            let read = readASIN.map { HardcoverRead(id: id, edition: HardcoverEdition(id: id * 10 + 1, asin: $0)) }
            return HardcoverOwnedBook(id: id, bookId: id + 1_000, title: title, authors: authors, status: .reading, edition: edition, read: read)
        }
        func mine(_ id: Int64, _ title: String, _ authors: [String], isbn: String? = nil, asin: String? = nil) -> HardcoverLocalBook {
            HardcoverLocalBook(id: id, title: title, authors: authors, isbn: isbn, asin: asin)
        }
        let hardcover = [
            theirs(1, "Completely Different Name", ["X"], asin: "b000test01"),
            theirs(2, "Another Name Again", ["Y"], isbn13: "9780306406157"),
            theirs(3, "The Long Road: A Novel", ["Ann B. Author"]),
            theirs(4, "Twice Told", ["Ann Author"]), theirs(5, "Twice Told", ["Ann Author"]),
            theirs(6, "Common Title", ["Someone Else"]),
            theirs(7, "Heard Edition", ["Z"], readASIN: "B000READ01"),
            theirs(8, "Ten Digits", ["W"], isbn10: "0-306-40615-2"),
        ]
        let local = [
            mine(10, "Whatever It Is Called Here", ["Q"], asin: "B000TEST01"),
            // A ten-digit ISBN here is the same book as the thirteen-digit one there.
            mine(11, "Named Otherwise", ["R"], isbn: "0306406152"),
            mine(12, "Long Road (Unabridged)", ["Author, Ann"]),
            mine(13, "Twice Told", ["Ann Author"]),
            mine(14, "Common Title", ["Ann Author"]),
            mine(15, "Heard Edition Here", ["Z"], asin: "B000READ01"),
            mine(16, "No Author", []), mine(17, "", ["Ann Author"]),
        ]
        let result = HardcoverMatching.match(local: local, hardcover: hardcover)
        #expect(result.matches[10]?.id == 1 && result.ways[10] == .asin)
        // One book there is matched to one book here: the ISBN is taken by the first, and not again.
        #expect(result.matches[11]?.id == 2 && result.ways[11] == .isbn)
        #expect(result.matches[12]?.id == 3 && result.ways[12] == .titleAndAuthor)
        // Two books there with the title and author: neither is guessed at. Another author's book of the title: not it.
        #expect(result.matches[13] == nil && result.matches[14] == nil)
        // The edition being read counts as well as the one chosen.
        #expect(result.matches[15]?.id == 7)
        #expect(result.matches[16] == nil && result.matches[17] == nil && result.matches.count == 4)
        #expect(HardcoverMatching.match(local: [], hardcover: hardcover).matches.isEmpty)
        #expect(HardcoverMatching.match(local: local, hardcover: []).matches.isEmpty)
        // The pieces.
        #expect(HardcoverMatching.isbn13("0-306-40615-2") == "9780306406157" && HardcoverMatching.isbn13("978-0-306-40615-7") == "9780306406157")
        #expect(HardcoverMatching.isbn13("080442957X") == "9780804429573" && HardcoverMatching.isbn13("12345") == nil && HardcoverMatching.isbn13(nil) == nil)
        #expect(HardcoverMatching.key(ofTitle: "The Long Road: A Novel") == "longroad" && HardcoverMatching.key(ofTitle: "A  Long-Road (Book 2)") == "longroad")
        #expect(HardcoverMatching.familyName("Ann B. Author") == "author" && HardcoverMatching.familyName("Author, Ann") == "author")
        #expect(HardcoverMatching.familyName("Ursula K. Le Guin") == "guin" && HardcoverMatching.familyName("") == "")
        #expect(HardcoverMatching.asin(" b000test01 ") == "B000TEST01" && HardcoverMatching.asin("short") == nil)
        // Who wrote a book is read from what Hardcover keeps of its credits, whatever else is there.
        #expect(HardcoverLibraryReader.names(in: [["author": ["name": "Ann Author"], "contribution": NSNull()], ["author": ["name": " Ann Author "]], ["name": "Bob"], ["other": 1]]) == ["Ann Author", "Bob"])
        #expect(HardcoverLibraryReader.names(in: "not a list").isEmpty && HardcoverLibraryReader.names(in: nil).isEmpty)
    }

    private func sent(_ request: URLRequest) throws -> (query: String, variables: [String: Any]) {
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        return (body["query"] as? String ?? "", body["variables"] as? [String: Any] ?? [:])
    }

    @Test func HC8_aBookIsFoundOnHardcoverByItsNumberOrByItsName() async throws {
        let hardcover = FakeHardcover()
        let edition: [String: Any] = ["id": 80, "book_id": 8, "title": "The Long Road (paperback)", "book": ["title": "The Long Road", "cached_contributors": [["author": ["name": "Ann Author"]]]]]
        hardcover.answer(["data": ["editions": [edition, ["id": 81, "book_id": 8, "title": "again", "book": NSNull()]]]])
        hardcover.answer(["data": ["editions": [["id": 90, "book_id": 9, "title": "The Long Road (audio)", "book": NSNull()]]]])
        let found = try await HardcoverChanges.find(isbn: "0-306-40615-2", asin: "b000test01", session: session, transport: hardcover)
        // By the ISBN as thirteen digits, then by the Audible ID; a book given twice is listed once.
        #expect(found == [
            HardcoverFound(bookId: 8, editionId: 80, title: "The Long Road", authors: ["Ann Author"]),
            HardcoverFound(bookId: 9, editionId: 90, title: "The Long Road (audio)"),
        ])
        var first = try sent(hardcover.asked[0])
        #expect(first.query.contains("editions(where: {isbn_13: {_eq: $value}}") && first.variables["value"] as? String == "9780306406157")
        first = try sent(hardcover.asked[1])
        #expect(first.query.contains("editions(where: {asin: {_eq: $value}}") && first.variables["value"] as? String == "B000TEST01")
        // Neither number: nothing is asked.
        #expect(try await HardcoverChanges.find(isbn: "nonsense", asin: nil, session: session, transport: hardcover).isEmpty)
        #expect(hardcover.asked.count == 2)

        // By name: Hardcover's own search, and then the books it named, in its order.
        hardcover.answer(["data": ["search": ["ids": ["12", 11, "x"]]]])
        hardcover.answer(["data": ["books": [
            ["id": 11, "title": "Second", "cached_contributors": [], "release_year": 2010, "users_count": 70, "editions_count": 4],
            ["id": 12, "title": "First", "cached_contributors": [["author": ["name": "Bo"]]], "release_year": NSNull(), "users_count": 0],
        ]]])
        let named = try await HardcoverChanges.search("  long road author ", session: session, transport: hardcover)
        // Each with what tells like-named books apart, where Hardcover says it.
        #expect(named == [
            HardcoverFound(bookId: 12, editionId: nil, title: "First", authors: ["Bo"], readers: 0),
            HardcoverFound(bookId: 11, editionId: nil, title: "Second", year: 2010, readers: 70, editions: 4),
        ])
        #expect(try sent(hardcover.asked[2]).variables["words"] as? String == "long road author")
        #expect((try sent(hardcover.asked[3]).variables["ids"] as? [Int]) == [12, 11])
        // Nothing found, or nothing asked: no second question.
        hardcover.answer(["data": ["search": ["ids": []]]])
        #expect(try await HardcoverChanges.search("zzz", session: session, transport: hardcover).isEmpty)
        #expect(try await HardcoverChanges.search("   ", session: session, transport: hardcover).isEmpty)
        #expect(hardcover.asked.count == 5)
        // None of these changes anything.
        #expect(try hardcover.asked.allSatisfy { !(try sent($0).query.contains("mutation")) })
    }

    @Test func HC9_eachChangeSaysOnlyWhatItChangesAndARefusalIsARefusal() async throws {
        let hardcover = FakeHardcover()
        hardcover.answer(["data": ["insert_user_book": ["id": 4_321, "error": NSNull()]]])
        let entry = try await HardcoverChanges.add(
            bookId: 8, editionId: 80, status: .reading, rating: 4, privacy: 3, session: session, transport: hardcover)
        #expect(entry == 4_321)
        var made = try sent(hardcover.asked[0])
        #expect(made.query.contains("mutation Add($object: UserBookCreateInput!)") && made.query.contains("insert_user_book(object: $object)"))
        let added = try #require(made.variables["object"] as? [String: Any])
        #expect(added["book_id"] as? Int == 8 && added["edition_id"] as? Int == 80 && added["status_id"] as? Int == 2)
        #expect(added["rating"] as? Double == 4 && added["privacy_setting_id"] as? Int == 3 && added.count == 5)
        // What is not given is not sent.
        hardcover.answer(["data": ["insert_user_book": ["id": 4_322]]])
        _ = try await HardcoverChanges.add(bookId: 9, editionId: nil, status: .wantToRead, session: session, transport: hardcover)
        #expect(Set((try sent(hardcover.asked[1]).variables["object"] as? [String: Any] ?? [:]).keys) == ["book_id", "status_id"])

        hardcover.answer(["data": ["update_user_book": ["id": 4_321, "error": NSNull()]]])
        try await HardcoverChanges.update(entry: 4_321, status: .read, session: session, transport: hardcover)
        made = try sent(hardcover.asked[2])
        #expect(made.query.contains("update_user_book(id: $id, object: $object)") && made.variables["id"] as? Int == 4_321)
        #expect((made.variables["object"] as? [String: Any])?.keys.sorted() == ["status_id"])
        hardcover.answer(["data": ["update_user_book": ["id": 4_321]]])
        try await HardcoverChanges.update(entry: 4_321, rating: 3.5, session: session, transport: hardcover)
        #expect(((try sent(hardcover.asked[3]).variables["object"] as? [String: Any])?["rating"] as? Double) == 3.5)
        // Nothing to change: nothing is asked.
        try await HardcoverChanges.update(entry: 4_321, session: session, transport: hardcover)
        try await HardcoverChanges.progress(read: 501, session: session, transport: hardcover)
        #expect(hardcover.asked.count == 4)

        hardcover.answer(["data": ["update_user_book_read": ["id": 501, "error": NSNull()]]])
        try await HardcoverChanges.progress(read: 501, seconds: 9_000, session: session, transport: hardcover)
        made = try sent(hardcover.asked[4])
        #expect(made.query.contains("update_user_book_read(id: $id, object: $object)") && made.variables["id"] as? Int == 501)
        #expect((made.variables["object"] as? [String: Int]) == ["progress_seconds": 9_000])

        // Hardcover says it would not: that is a refusal with its reason, whatever the status of the answer.
        hardcover.answer(["data": ["update_user_book": ["id": NSNull(), "error": "Not your book"]]])
        await #expect(throws: HardcoverError.refused(200, "Not your book")) {
            try await HardcoverChanges.update(entry: 1, status: .read, session: session, transport: hardcover)
        }
        hardcover.answer(["data": ["insert_user_book": ["error": "Book not found"]]])
        await #expect(throws: HardcoverError.refused(200, "Book not found")) {
            _ = try await HardcoverChanges.add(bookId: 0, editionId: nil, status: .read, session: session, transport: hardcover)
        }
        hardcover.answer(["data": ["insert_user_book": ["error": NSNull()]]])
        await #expect(throws: HardcoverError.unreadable) {
            _ = try await HardcoverChanges.add(bookId: 1, editionId: nil, status: .read, session: session, transport: hardcover)
        }
        hardcover.answer(["data": [:]])
        await #expect(throws: HardcoverError.unreadable) { try await HardcoverChanges.progress(read: 1, pages: 2, session: session, transport: hardcover) }
    }

    @Test func HC19_aRecordingIsChosenByItsLengthAndAReadIsGivenItsDates() async throws {
        let hardcover = FakeHardcover()
        hardcover.answer(["data": ["editions": [
            ["id": 1, "audio_seconds": 30_000], ["id": 2, "audio_seconds": 21_420], ["id": 3, "audio_seconds": "21000"], ["id": 4, "audio_seconds": NSNull()],
        ]]])
        // The recording nearest in length to the one in this library.
        #expect(try await HardcoverChanges.audiobookEdition(of: 8, near: 21_437, session: session, transport: hardcover) == 2)
        var made = try sent(hardcover.asked[0])
        #expect(made.query.contains("reading_format_id: {_eq: 2}") && made.variables["book"] as? Int == 8)
        hardcover.answer(["data": ["editions": []]])
        #expect(try await HardcoverChanges.audiobookEdition(of: 8, near: 100, session: session, transport: hardcover) == nil)

        // What an entry is once it is there: its read, the edition Hardcover has it on, and an audiobook's length.
        hardcover.answer(["data": ["user_books": [["edition_id": 33, "edition": ["audio_seconds": 21_420, "reading_format_id": 2], "user_book_reads": [["id": 7]]]]]])
        #expect(try await HardcoverChanges.added(entry: 21, session: session, transport: hardcover) == HardcoverChanges.Added(read: 7, edition: 33, audioSeconds: 21_420))
        // A printed edition has no length to listen through; an entry with nothing known says nothing.
        hardcover.answer(["data": ["user_books": [["edition_id": 34, "edition": ["audio_seconds": NSNull(), "reading_format_id": 1], "user_book_reads": []]]]])
        #expect(try await HardcoverChanges.added(entry: 21, session: session, transport: hardcover) == HardcoverChanges.Added(read: nil, edition: 34, audioSeconds: nil))
        hardcover.answer(["data": ["user_books": []]])
        #expect(try await HardcoverChanges.added(entry: 21, session: session, transport: hardcover) == HardcoverChanges.Added())

        hardcover.answer(["data": ["user_books": [["user_book_reads": [["id": 7_905_778]]]]]])
        #expect(try await HardcoverChanges.latestRead(entry: 21, session: session, transport: hardcover) == 7_905_778)
        hardcover.answer(["data": ["user_books": [["user_book_reads": []]]]])
        #expect(try await HardcoverChanges.latestRead(entry: 21, session: session, transport: hardcover) == nil)
        hardcover.answer(["data": ["user_books": []]])
        #expect(try await HardcoverChanges.latestRead(entry: 21, session: session, transport: hardcover) == nil)

        // The dates this library has, as days by the calendar given; only those given are sent.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let began = Date(timeIntervalSince1970: 1_795_600_000)   // 25 November 2026
        hardcover.answer(["data": ["update_user_book_read": ["id": 5, "error": NSNull()]]])
        try await HardcoverChanges.dates(read: 5, started: began, finished: began.addingTimeInterval(86_400 * 2), calendar: utc, session: session, transport: hardcover)
        made = try sent(try #require(hardcover.asked.last))
        #expect(made.variables["id"] as? Int == 5 && (made.variables["object"] as? [String: String]) == ["started_at": "2026-11-25", "finished_at": "2026-11-27"])
        hardcover.answer(["data": ["update_user_book_read": ["id": 5]]])
        try await HardcoverChanges.dates(read: 5, started: began, finished: nil, calendar: utc, session: session, transport: hardcover)
        #expect(((try sent(try #require(hardcover.asked.last)).variables["object"] as? [String: String])?.keys.sorted()) == ["started_at"])
        let asked = hardcover.asked.count
        try await HardcoverChanges.dates(read: 5, started: nil, finished: nil, session: session, transport: hardcover)
        #expect(hardcover.asked.count == asked)
        hardcover.answer(["data": ["update_user_book_read": ["error": "Not your read"]]])
        await #expect(throws: HardcoverError.refused(200, "Not your read")) {
            try await HardcoverChanges.dates(read: 5, started: began, finished: nil, calendar: utc, session: session, transport: hardcover)
        }
        #expect(HardcoverChanges.day(Date(timeIntervalSince1970: 0), calendar: utc) == "1970-01-01")
    }

    @Test func HC20_whatWouldChangeIsWorkedOutFromBothSidesAndHowTheyLastStood() {
        typealias Plan = HardcoverPlan
        func there(_ status: HardcoverStatus?, rating: Double? = nil) -> HardcoverOwnedBook {
            HardcoverOwnedBook(id: 1, bookId: 2, title: "T", status: status, rating: rating)
        }
        func here(_ status: ReadStatus, _ rating: Int = 0) -> Plan.Here { Plan.Here(status: status, rating: rating) }

        // Not on Hardcover: added as it stands here, with its rating where it has one.
        #expect(Plan.changes(here: here(.inProgress, 4), there: nil) == [.add(status: .reading, rating: 4)])
        #expect(Plan.changes(here: here(.unread), there: nil) == [.add(status: .wantToRead, rating: nil)])
        // The same on both sides: nothing.
        #expect(Plan.changes(here: here(.finished, 4), there: there(.read, rating: 4)).isEmpty)
        #expect(Plan.changes(here: here(.unread), there: there(.wantToRead)).isEmpty)
        // Paused there is begun here; four and a half there is the five stars here.
        #expect(Plan.changes(here: here(.inProgress, 5), there: there(.paused, rating: 4.5)).isEmpty)

        // Never put in step before: the side further along is followed, and nothing read is marked unread.
        #expect(Plan.changes(here: here(.finished), there: there(.reading)) == [.statusThere(from: .reading, to: .read)])
        #expect(Plan.changes(here: here(.unread), there: there(.read)) == [.statusHere(from: .unread, to: .finished)])
        #expect(Plan.changes(here: here(.inProgress), there: there(.wantToRead)) == [.statusThere(from: .wantToRead, to: .reading)])
        // Did not finish there: it reaches a book unread or begun here, never a finished one.
        #expect(Plan.changes(here: here(.inProgress), there: there(.didNotFinish)) == [.statusHere(from: .inProgress, to: .didNotFinish)])
        #expect(Plan.changes(here: here(.unread), there: there(.didNotFinish)) == [.statusHere(from: .unread, to: .didNotFinish)])
        #expect(Plan.changes(here: here(.finished), there: there(.didNotFinish)) == [.statusThere(from: .didNotFinish, to: .read)])
        #expect(Plan.changes(here: here(.didNotFinish), there: there(.didNotFinish)).isEmpty)
        // Ignored there: left alone.
        #expect(Plan.changes(here: here(.unread), there: there(.ignored)).isEmpty)

        // Put in step before: the side that has moved since is followed, even backwards.
        let before = Plan.Before(here: .finished, hereRating: 4, there: .read, thereRating: 4)
        #expect(Plan.changes(here: here(.inProgress, 4), there: there(.read, rating: 4), before: before) == [.statusThere(from: .read, to: .reading)])
        #expect(Plan.changes(here: here(.finished, 4), there: there(.reading, rating: 4), before: before) == [.statusHere(from: .finished, to: .inProgress)])
        // Both moved, to different places: the further along again.
        let begun = Plan.Before(here: .unread, hereRating: 0, there: .wantToRead, thereRating: nil)
        #expect(Plan.changes(here: here(.inProgress), there: there(.read), before: begun) == [.statusHere(from: .inProgress, to: .finished)])
        // Moved there to something this library has no word for: nothing here.
        #expect(Plan.changes(here: here(.unread), there: there(.ignored), before: begun).isEmpty)
        // Marked did not finish on Hardcover after finishing: that is the owner's word, so it comes here.
        #expect(Plan.changes(here: here(.finished, 4), there: there(.didNotFinish, rating: 4), before: before) == [.statusHere(from: .finished, to: .didNotFinish)])
        // And the other way: given up on here, Hardcover is told.
        let reading = Plan.Before(here: .inProgress, hereRating: 0, there: .reading, thereRating: nil)
        #expect(Plan.changes(here: here(.didNotFinish), there: there(.reading), before: reading) == [.statusThere(from: .reading, to: .didNotFinish)])
        #expect(Plan.there(for: .didNotFinish) == .didNotFinish && Plan.here(for: .didNotFinish) == .didNotFinish)
        #expect(Plan.here(for: .ignored) == nil)

        // Ratings: one side without takes the other's; a half is rounded here and never below one star.
        #expect(Plan.changes(here: here(.finished, 3), there: there(.read)) == [.ratingThere(from: nil, to: 3)])
        #expect(Plan.changes(here: here(.finished), there: there(.read, rating: 3.5)) == [.ratingHere(from: 0, to: 4)])
        #expect(Plan.changes(here: here(.finished), there: there(.read, rating: 0.5)) == [.ratingHere(from: 0, to: 1)])
        // Both rated differently and never in step: neither is changed, and it is said.
        #expect(Plan.changes(here: here(.finished, 2), there: there(.read, rating: 5)) == [.ratingsDiffer(here: 2, there: 5)])
        // In step before: the one that was changed since is followed.
        #expect(Plan.changes(here: here(.finished, 2), there: there(.read, rating: 4), before: before) == [.ratingThere(from: 4, to: 2)])
        #expect(Plan.changes(here: here(.finished, 4), there: there(.read, rating: 1.5), before: before) == [.ratingHere(from: 4, to: 2)])
        #expect(Plan.changes(here: here(.finished, 2), there: there(.read, rating: 5), before: before) == [.ratingsDiffer(here: 2, there: 5)])
        // A status and a rating at once.
        #expect(Plan.changes(here: here(.finished, 5), there: there(.reading)) == [.statusThere(from: .reading, to: .read), .ratingThere(from: nil, to: 5)])
        // The two ways across.
        #expect(ReadStatus.allCases.map(Plan.there(for:)) == [.wantToRead, .reading, .read, .didNotFinish])
        #expect(HardcoverStatus.allCases.map(Plan.here(for:)) == [.unread, .inProgress, .finished, .inProgress, .didNotFinish, nil])
    }

    @Test func HC21_aBooksTieToHardcoverIsKeptInTheCatalogueAndGoesWithTheBook() throws {
        let root = try makeTempDir()
        let store = try LibraryStore(libraryRoot: root)
        let one = try store.insert(Book(metadata: BookMetadata(title: "One", authors: ["A"])), files: []).id!
        let two = try store.insert(Book(metadata: BookMetadata(title: "Two", authors: ["B"])), files: []).id!
        #expect(try store.hardcoverTies().isEmpty)

        // Ticked: kept in step, with nothing yet known of where it is there.
        try store.setHardcoverTracked(true, bookIds: [one, 9_999])
        #expect(try store.hardcoverTies() == [one: HardcoverTie(bookId: one, tracked: true)])
        // The whole tie, with how both sides stood; and kept again in its place.
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        var link = HardcoverTie(
            bookId: one, tracked: true, hardcoverBookId: 8, userBookId: 4_321, editionId: 80,
            before: HardcoverPlan.Before(here: .inProgress, hereRating: 4, there: .reading, thereRating: 4.5), syncedAt: when)
        try store.saveHardcoverTie(link)
        #expect(try store.hardcoverTies()[one] == link)
        link.before = HardcoverPlan.Before(here: .finished, hereRating: 5, there: nil, thereRating: nil)
        try store.saveHardcoverTie(link)
        #expect(try store.hardcoverTies()[one]?.before == link.before && (try store.hardcoverTies().count) == 1)
        // Unticking leaves what else is known; a book that is not in the library has nothing kept.
        try store.setHardcoverTracked(false, bookIds: [one])
        #expect(try store.hardcoverTies()[one]?.tracked == false && (try store.hardcoverTies()[one]?.userBookId) == 4_321)
        try store.saveHardcoverTie(HardcoverTie(bookId: 9_999, tracked: true))
        #expect(try store.hardcoverTies()[9_999] == nil)

        // Another account: which entries they were is forgotten, the owner's ticks are not.
        try store.setHardcoverTracked(true, bookIds: [two])
        try store.saveHardcoverTie(HardcoverTie(bookId: two, tracked: true, hardcoverBookId: 9, userBookId: 5))
        try store.forgetHardcoverEntries()
        #expect(try store.hardcoverTies() == [two: HardcoverTie(bookId: two, tracked: true)])

        // It is the catalogue's own: there after the library is opened again, and gone with its book.
        let again = try LibraryStore(libraryRoot: root)
        #expect(try again.hardcoverTies()[two]?.tracked == true)
        try again.dbQueue.write { db in try db.execute(sql: "DELETE FROM book WHERE id = ?", arguments: [two]) }
        #expect(try again.hardcoverTies().isEmpty)
    }

    @Test func HC22_aCatalogueFromBeforeTheTieIsGivenItAndLosesNothing() throws {
        let root = try makeTempDir()
        do {
            // A catalogue as the version before left it: everything but the last change.
            let store = try LibraryStore(libraryRoot: root)
            var details = BookMetadata(title: "Kept", authors: ["An Author"])
            details.genres = ["History"]
            var book = Book(metadata: details)
            book.rating = 4
            book.readStatus = .finished
            try store.insert(book, files: [])
            try store.dbQueue.write { db in
                try db.execute(sql: "DROP TABLE hardcoverLink; DELETE FROM grdb_migrations WHERE identifier = 'v27';")
            }
            #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) } == false)
        }
        // Opened by this version: the change is made, and the book is as it was.
        let store = try LibraryStore(libraryRoot: root)
        #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) })
        let book = try #require(try store.books().first)
        #expect(book.title == "Kept" && book.rating == 4 && book.readStatus == .finished && book.genres == ["History"])
        #expect(try store.hardcoverTies().isEmpty)
        try store.setHardcoverTracked(true, bookIds: [try #require(book.id)])
        #expect(try store.hardcoverTies().count == 1)
        // The changes are applied in the order they are written down, each once.
        let names: [String] = LibraryStore.migrator.migrations
        #expect(names.contains("v27") && Set(names).count == names.count && names.first == "v1")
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
