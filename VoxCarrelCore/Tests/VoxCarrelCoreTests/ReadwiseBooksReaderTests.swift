import Foundation
import Testing

@testable import VoxCarrelCore

/// Reading Readwise Books: every book and every session, or nothing.
@Suite struct ReadwiseBooksReaderTests {
    private func book(_ id: Int, _ title: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "title": title, "author": "An Author", "status": "finished", "product": NSNull()]
            .merging(more) { $1 }
    }

    private func session(_ id: Int, _ more: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "book_id": 1, "started_at": "2026-12-01T20:00:00Z", "ended_at": "2026-12-01T20:30:00Z", "paused_seconds": 0]
            .merging(more) { $1 }
    }

    private func page(_ results: [[String: Any]], next: String? = nil) -> [String: Any] {
        ["results": results, "next": next ?? NSNull()]
    }

    private func read(_ transport: FakeHardcover, waits: @escaping (TimeInterval) async -> Void = { _ in }) async throws -> ReadwiseBooksRead {
        try await ReadwiseBooksReader.read(key: .signIn("KEY"), transport: transport, wait: waits)
    }

    @Test func bothListsAreReadPageByPageWithTheKey() async throws {
        let transport = FakeHardcover()
        transport.answer(page([book(1, "One")], next: "https://readwise.io/books/api/v1/books?limit=1000&cursor=abc"))
        transport.answer(page([book(2, "Two")]))
        transport.answer(page([session(7)]))
        let found = try await read(transport)
        #expect(found.books.map(\.title) == ["One", "Two"] && found.books.map(\.id) == ["1", "2"])
        #expect(found.sessions.map(\.id) == ["7"] && found.sessions.first?.bookId == "1")
        #expect(transport.asked.compactMap { $0.url?.absoluteString } == [
            "https://readwise.io/books/api/v1/books?limit=1000",
            "https://readwise.io/books/api/v1/books?limit=1000&cursor=abc",
            "https://readwise.io/books/api/v1/sessions?limit=1000&include_deleted=true",
        ])
        #expect(transport.asked.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer KEY" })
    }

    @Test(arguments: ["https://example.com/books?cursor=a", "http://readwise.io/books/api/v1/books?cursor=a", "https://readwise.io/elsewhere"])
    func theKeyFollowsNoAddressOutsideTheBooksAPI(next: String) async throws {
        let transport = FakeHardcover()
        transport.answer(page([book(1, "One")], next: next))
        await #expect(throws: ReadwiseError.unreadable) { _ = try await read(transport) }
        #expect(transport.asked.count == 1)
    }

    @Test func aListThatNeverEndsIsGivenUp() async throws {
        let transport = FakeHardcover()
        let same = "https://readwise.io/books/api/v1/books?limit=1000&cursor=same"
        for _ in 0..<3 { transport.answer(page([book(1, "One")], next: same)) }
        await #expect(throws: ReadwiseError.unreadable) { _ = try await read(transport) }
    }

    @Test func aPageThatFailsGivesNothing() async throws {
        let transport = FakeHardcover()
        transport.answer(page([book(1, "One")], next: "https://readwise.io/books/api/v1/books?cursor=abc"))
        transport.answer([:] as [String: Any], status: 404)
        await #expect(throws: ReadwiseError.unreadable) { _ = try await read(transport) }
    }

    @Test func aServerInTroubleIsAskedOnceMore() async throws {
        let transport = FakeHardcover()
        transport.answer([:] as [String: Any], status: 503)
        transport.answer(page([book(1, "One")]))
        transport.answer(page([]))
        var waits = 0
        #expect(try await read(transport) { _ in waits += 1 }.books.count == 1 && waits == 1)
        for _ in 0..<2 { transport.answer([:] as [String: Any], status: 500) }
        await #expect(throws: ReadwiseError.busy) { _ = try await read(transport) }
    }

    /// A network's own page in between is not Readwise refusing the sign-in.
    @Test func aRefusalThatIsNotReadwisesIsNoRefusal() async throws {
        let transport = FakeHardcover()
        transport.answer(text: "<html>Sign in to this network</html>", status: 403)
        await #expect(throws: ReadwiseError.unreadable) { _ = try await read(transport) }
        transport.answer(text: "<html>Sign in to this network</html>", status: 403)
        await #expect(throws: ReadwiseError.unreadable) {
            _ = try await ReadwiseReader.books(key: .signIn("KEY"), transport: transport, wait: { _ in })
        }
    }

    @Test func whatCannotBeReadIsCountedAndADeletedSessionNeedsNoDay() async throws {
        let transport = FakeHardcover()
        transport.answer(page([book(1, "One"), ["id": 3, "title": NSNull(), "status": "finished"], book(4, "Four", ["finished_reading_at": "someday"])]))
        transport.answer(page([
            session(1), session(2, ["started_at": "not a time"]), session(3, ["ended_at": "not a time"]),
            session(4, ["is_deleted": true, "started_at": NSNull()]),
        ]))
        let found = try await read(transport)
        #expect(found.books.map(\.id) == ["1", "4"] && found.sessions.map(\.id) == ["1", "4"])
        // The book with no title, its day that is none, and two sessions.
        #expect(found.unread == 4)
    }

    @Test func askedToSlowDownItWaitsAndThenGivesUp() async throws {
        let transport = FakeHardcover()
        transport.answer([:] as [String: Any], status: 429)
        transport.answer(page([book(1, "One")]))
        transport.answer(page([]))
        var waits = 0
        #expect(try await read(transport) { _ in waits += 1 }.books.count == 1)
        #expect(waits == 1)
        for _ in 0..<10 { transport.answer([:] as [String: Any], status: 429) }
        await #expect(throws: ReadwiseError.busy) { _ = try await read(transport) }
    }

    @Test func anAccountWithoutReadwiseBooksIsToldFromARefusal() async throws {
        let transport = FakeHardcover()
        transport.answer(["error": ["code": "forbidden", "message": "x"]], status: 403)
        await #expect(throws: ReadwiseError.noBooks) { _ = try await read(transport) }
        transport.answer(["error": ["code": "insufficient_scope"]], status: 403)
        await #expect(throws: ReadwiseError.refused) { _ = try await read(transport) }
        transport.answer([:] as [String: Any], status: 401)
        await #expect(throws: ReadwiseError.refused) { _ = try await read(transport) }
        transport.fails = true
        await #expect(throws: ReadwiseError.notReachable) { _ = try await read(transport) }
    }

    @Test func aBookIsReadWithItsDatesRatingAndEdition() async throws {
        let transport = FakeHardcover()
        transport.answer(page([
            book(1, "Middlemarch", [
                "author": "George Eliot and A Reader", "started_reading_at": "2026-08-02T19:40:00Z",
                "finished_reading_at": "2026-09-11T21:05:00.250Z", "rating": 4.5,
                "product": ["isbn": "9780141439549", "asin": "B00ABCDEFG"],
            ]),
            book(2, "Unmatched", ["author": NSNull(), "status": "want_to_read"]),
            ["id": 3, "title": NSNull(), "status": "finished"], ["title": "No id", "status": "finished"],
        ]))
        transport.answer(page([]))
        let books = try await read(transport).books
        #expect(books.map(\.id) == ["1", "2"])
        let first = try #require(books.first)
        #expect(first.authors == ["George Eliot", "A Reader"] && first.isbn == "9780141439549" && first.asin == "B00ABCDEFG")
        #expect(first.rating == 4.5 && first.shelf == "finished")
        #expect(first.started == Date(timeIntervalSince1970: 1_785_699_600) && first.finished != nil)
        #expect(books[1].authors.isEmpty && books[1].isbn == nil && books[1].rating == nil)
    }

    @Test func timeIsByTheClockLessPauses() async throws {
        let transport = FakeHardcover()
        transport.answer(page([]))
        transport.answer(page([
            session(1, ["paused_seconds": 120, "total_time_seconds": 3600, "format": "audiobook"]),
            session(2, ["paused_seconds": 9999]), session(3, ["ended_at": NSNull()]),
            session(4, ["is_deleted": true]), session(5, ["started_at": "not a time"]),
        ]))
        let sessions = try await read(transport).sessions
        #expect(sessions.map(\.id) == ["1", "2", "3", "4"])
        // 30 minutes less 2, whatever Readwise's own total says.
        #expect(sessions.map(\.seconds) == [1680, 0, 0, 1800])
        #expect(sessions[0].format == "audiobook" && sessions[2].end == nil && sessions[3].isDeleted)
    }
}
