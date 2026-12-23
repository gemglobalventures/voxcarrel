import Foundation
import Testing
import VoxCarrelFixtures
@testable import VoxCarrelCore

@testable import VoxCarrelAppCore

/// Bringing in Readwise Books in the app: read, shown, then brought in as one operation.
@MainActor
@Suite struct ReadwiseBooksSessionTests {
    private let year = Calendar.current.component(.year, from: .now)

    private func connected(titles: [String] = ["Walden"]) async throws -> (Harness, [Int64]) {
        let s = try await ReadwiseSignInTests.setup()
        await s.h.model.connectReadwise()
        let store = try s.h.store()
        let ids = try titles.map { title in
            var book = Book(metadata: BookMetadata(title: title, authors: ["An Author"]), folderPath: nil, needsAttention: false)
            book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
            return try #require(try store.insert(book, files: []).id)
        }
        await s.h.model.reloadAll()
        books(s.h)
        return (s.h, ids)
    }

    /// Readwise's answers: Walden, finished on 5 January, and sessions of 40 minutes.
    private func books(_ h: Harness, sessions: Int = 2) {
        h.audible.answer("/books/api/v1/books", with: [
            "results": [[
                "id": 1, "title": "Walden", "author": "An Author", "status": "finished", "rating": 4,
                "finished_reading_at": "\(year)-01-05T12:30:00Z", "product": NSNull(),
            ] as [String: Any]], "next": NSNull(),
        ] as [String: Any])
        h.audible.answer("/books/api/v1/sessions", with: [
            "results": (0..<sessions).map { index in
                [
                    "id": 10 + index, "book_id": 1, "started_at": "\(year)-01-0\(3 + index)T12:00:00Z",
                    "ended_at": "\(year)-01-0\(3 + index)T12:40:00Z", "paused_seconds": 0,
                ] as [String: Any]
            }, "next": NSNull(),
        ] as [String: Any])
    }

    private func open(_ h: Harness) async throws -> ReadwiseBooksSession {
        h.model.beginReadwiseBooks()
        let session = try #require(h.model.readwiseBooks)
        await session.reading?.value
        return session
    }

    private func report(_ session: ReadwiseBooksSession) -> ReadwiseBooksReport? {
        if case .review(let report) = session.stage { return report }
        return nil
    }

    @Test func itIsShownFirstThenBroughtInAndUndone() async throws {
        let (h, ids) = try await connected()
        let session = try await open(h)
        #expect(report(session)?.matched.map(\.title) == ["Walden"])
        #expect(try h.store().readingSessions().isEmpty && h.model.readwiseBooksLastRead == nil)
        #expect(h.model.windowSheet(progressDue: true) != nil && !h.model.canBringInHeldList)
        await session.confirm()
        #expect(session.stage == .done)
        #expect(try h.store().readingSessions().count == 2 && h.store().readings(forBook: ids[0]).count == 1)
        #expect(h.model.readwiseBooksLastRead != nil)
        session.cancel()
        #expect(h.model.readwiseBooks == nil)
        await h.model.undo()
        #expect(try h.store().readingSessions().isEmpty && h.store().allReadings().isEmpty)
    }

    @Test func aReadingHadAlreadyIsKnownSoOneTakenAwayLaterStaysAway() async throws {
        let (h, ids) = try await connected()
        books(h, sessions: 0)
        // A reading history brought in first says what Readwise Books says.
        let finished = try #require(ISO8601DateFormatter().date(from: "\(year)-01-05T12:30:00Z"))
        let store = try h.store()
        var book = try #require(try store.book(id: ids[0]))
        book.setReadStatus(.finished, on: finished)
        book.rating = 4
        try store.update(book)
        await h.model.reloadAll()
        let first = try await open(h)
        #expect(report(first)?.changesNothing == true)
        first.cancel()
        let line = try #require(try store.readings(forBook: ids[0]).first?.id)
        try store.removeReading(id: line)
        let again = try await open(h)
        #expect(report(again)?.changesNothing == true)
        #expect(try store.readings(forBook: ids[0]).isEmpty)
        again.cancel()
    }

    @Test func closingWhileItReadsChangesNothing() async throws {
        let (h, _) = try await connected()
        let gate = Gate()
        h.audible.gate = gate
        h.model.beginReadwiseBooks()
        let session = try #require(h.model.readwiseBooks)
        session.cancel()
        await gate.release()
        await session.reading?.value
        #expect(h.model.readwiseBooks == nil && session.stage == .reading)
    }

    @Test func anAnswerIsWorkedOutWithoutAskingReadwiseAgain() async throws {
        let (h, ids) = try await connected(titles: ["Walden", "Walden"])
        let session = try await open(h)
        #expect(report(session)?.toChoose.map(\.readwiseId) == ["1"] && report(session)?.matched.isEmpty == true)
        let asked = h.audible.asked.count
        await session.choose(ids[1], for: "1")
        #expect(report(session)?.toChoose.isEmpty == true && report(session)?.matched.count == 1 && h.audible.asked.count == asked)
        await session.confirm()
        #expect(try h.store().readingSessions(forBook: ids[1]).count == 2)
    }

    @Test func aBookBroughtInCanBeSaidToBeAnother() async throws {
        let (h, ids) = try await connected(titles: ["Walden", "Walden"])
        var session = try await open(h)
        await session.choose(ids[1], for: "1")
        #expect(report(session)?.matched.first?.sources.first?.current == ids[1])
        await session.confirm()
        session.cancel()
        session = try await open(h)
        #expect(report(session)?.settled.map(\.readwiseId) == ["1"] && !session.canBringIn)
        await session.choose(ids[0], for: "1")
        #expect(session.canBringIn)
        await session.confirm()
        #expect(try h.store().readingSessions(forBook: ids[0]).count == 2 && h.store().readingSessions(forBook: ids[1]).isEmpty)
    }

    @Test func highlightsBroughtInBeforeThisWasKeptAreNotDenied() async throws {
        let (h, _) = try await connected()
        #expect(!h.model.readwiseHighlightsLine.contains("Not brought in"))
    }

    @Test func eachProblemIsSaidAsDrawn() async throws {
        let (h, _) = try await connected()
        h.audible.answer("/books/api/v1/books", with: ["error": ["code": "forbidden"]], status: 403)
        var session = try await open(h)
        #expect(session.stage == .failed(.noBooks))
        session.cancel()
        h.audible.fails = true
        session = try await open(h)
        #expect(session.stage == .failed(.notReachable))
        // Try Again asks again, in the same sheet.
        h.audible.fails = false
        books(h)
        session.retry()
        await session.reading?.value
        #expect(report(session) != nil)
        session.cancel()
        // Refused: the sign-in has ended, and is forgotten.
        h.audible.answer("/books/api/v1/books", with: [:] as [String: String], status: 401)
        session = try await open(h)
        #expect(session.stage == .failed(.signedOut) && !h.model.isReadwiseConnected)
        session.cancel()
        session = try await open(h)
        #expect(session.stage == .failed(.notConnected))
    }

    @Test func statisticsShowTheTimeOfTheOwnerOnly() async throws {
        let (h, _) = try await connected()
        let session = try await open(h)
        await session.confirm()
        session.cancel()
        let maya = try h.store().addPatron(named: "Maya")
        let stats = h.model.statistics
        await stats.reload()
        #expect(stats.year == year && stats.timeSpent?.sessions == 2 && stats.timeSpent?.seconds == 4800)
        stats.who = .patron(try #require(maya.id))
        #expect(stats.timeSpent == nil)
        stats.who = .everyone
        #expect(stats.timeSpent == nil)
        stats.who = .owner
        stats.year = nil
        #expect(stats.timeSpent?.bars.map(\.key) == [year])
    }

    @Test func aYearWithSessionsAndNoReadingIsOffered() async throws {
        let (h, ids) = try await connected()
        let session = try await open(h)
        await session.confirm()
        session.cancel()
        let store = try h.store()
        for reading in try store.readings(forBook: ids[0]) { try store.removeReading(id: reading.id) }
        await h.model.statistics.reload()
        #expect(h.model.statistics.years == [year] && h.model.statistics.timeSpent?.sessions == 2)
    }

    @Test func theBookSaysTheTimeSpentOnIt() async throws {
        let (h, _) = try await connected()
        #expect(h.model.timeSpentOnSelected == nil)
        let session = try await open(h)
        await session.confirm()
        session.cancel()
        _ = try await h.select("Walden")
        let said = try #require(h.model.timeSpentOnSelected)
        #expect(said.total == "1 h 20 min in 2 sessions")
        #expect(said.when.hasSuffix(", from Readwise Books") && said.when.contains(" to "))
    }

    @Test func theWordsOfCounts() {
        #expect(ReadwiseText.read(books: 12, sessions: 41) == "12 books and 41 sessions read. Nothing changes until you press Bring In.")
        #expect(ReadwiseText.read(books: 1, sessions: 1).hasPrefix("1 book and 1 session read."))
        #expect(ReadwiseText.timeSpent(seconds: 27_600, sessions: 11) == "7 h 40 min in 11 sessions")
        #expect(ReadwiseText.timeSpent(seconds: 20, sessions: 1) == "under a minute in 1 session")
    }

    @Test func anotherLibraryClosesTheReviewAndIsLeftAsItWas() async throws {
        let (h, ids) = try await connected(titles: ["Walden", "Walden"])
        let session = try await open(h)
        await session.choose(ids[1], for: "1")
        let other = try makeTempDir()
        do {
            let store = try LibraryStore(libraryRoot: other)
            for title in ["Emma", "Kim"] {
                try store.insert(Book(metadata: BookMetadata(title: title, authors: ["B"]), folderPath: nil, needsAttention: false), files: [])
            }
        }
        await h.model.chooseLibrary(other)
        #expect(h.model.readwiseBooks == nil)
        await session.confirm()
        let store = try LibraryStore(libraryRoot: other)
        #expect(try store.readingSessions().isEmpty && store.allReadings().isEmpty)
    }

    @Test func aRefusedKeyIsRenewedOnceBeforeItIsTakenAsEnded() async throws {
        let (h, _) = try await connected()
        h.audible.refusedOnce = ["rw_at_one"]
        h.audible.answer("/o/token", with: ["access_token": "rw_at_two", "refresh_token": "rw_rt_two", "expires_in": 26_265_600])
        let session = try await open(h)
        #expect(report(session)?.matched.count == 1)
        #expect(h.model.isSignedInToReadwise && h.model.readwiseProblem == nil)
        #expect(h.audible.asked.last?.value(forHTTPHeaderField: "Authorization") == "Bearer rw_at_two")
    }

    @Test func aRefusalWhileReadwiseCannotRenewKeepsTheSignIn() async throws {
        let (h, _) = try await connected()
        h.audible.refusedOnce = ["rw_at_one"]
        h.audible.answer("/o/token", with: [:] as [String: String], status: 503)
        let session = try await open(h)
        #expect(session.stage == .failed(.busy) && h.model.isSignedInToReadwise)
    }

    @Test func whatCouldNotBeReadIsSaid() {
        #expect(ReadwiseText.notRead(0) == nil)
        #expect(ReadwiseText.notRead(1) == "1 entry or date in Readwise Books could not be read.")
        #expect(ReadwiseText.notRead(3) == "3 entries or dates in Readwise Books could not be read.")
    }

    /// A network that answers everything with a refusal of its own does not end the sign-in.
    @Test func onlyReadwiseSayingSoEndsTheSignIn() async throws {
        let (h, _) = try await connected()
        h.audible.refusedOnce = ["rw_at_one"]
        h.audible.answer("/o/token", with: [:] as [String: String], status: 401)
        let session = try await open(h)
        #expect(session.stage == .failed(.unreadable) && h.model.isSignedInToReadwise)
    }
}
