import Foundation
import Testing

@testable import VoxCarrelCore

/// HS: Hardcover asked which series a library series is, and what books it holds. The
/// two fixtures are Hardcover's own answers for "Slough House".
@Suite struct HardcoverSeriesTests {
    let session = HardcoverSession(accessToken: "key-of-a-test", refreshToken: nil, expiresAt: nil)

    static func fixture(_ name: String) throws -> Any {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    }

    /// Hardcover's answer to a search that found these series.
    static func found(_ series: [(id: String, name: String, author: String?, books: Int)]) -> [String: Any] {
        let hits = series.map { one -> [String: Any] in
            var document: [String: Any] = ["id": one.id, "name": one.name, "slug": WikidataSeriesProvider.key(one.name), "books_count": one.books]
            if let author = one.author { document["author_name"] = author }
            return ["document": document]
        }
        return ["data": ["search": ["results": ["found": hits.count, "hits": hits]]]]
    }

    /// Hardcover's answer for the books of a series: each a place, a title and how many read it.
    static func books(_ rows: [(place: Double?, title: String, readers: Int)]) -> [String: Any] {
        let rows = rows.enumerated().map { index, row -> [String: Any] in
            let book: [String: Any] = [
                "id": 100 + index, "title": row.title, "slug": WikidataSeriesProvider.key(row.title), "users_count": row.readers,
                "contributions": [["contribution": "Author", "author": ["name": "Ines Calloway"]]],
            ]
            return ["position": row.place as Any? ?? NSNull(), "details": NSNull(), "book": book]
        }
        return ["data": ["book_series": rows]]
    }

    static func sent(_ request: URLRequest) -> (query: String, variables: [String: Any]) {
        let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
        return (body?["query"] as? String ?? "", body?["variables"] as? [String: Any] ?? [:])
    }

    func source(_ hardcover: FakeHardcover) -> HardcoverSeriesSource { HardcoverSeriesSource(session: session, transport: hardcover) }

    func sloughHouse() async throws -> (list: SeriesList, hardcover: FakeHardcover) {
        let hardcover = FakeHardcover()
        hardcover.answer(try Self.fixture("hardcover-series-books"))
        let candidate = SeriesCandidate(source: .hardcover, id: "6427", title: "Slough House")
        return (try await source(hardcover).list(candidate), hardcover)
    }

    @Test func HS_findsBySeriesName() async throws {
        let hardcover = FakeHardcover()
        hardcover.answer(try Self.fixture("hardcover-series-search"))
        let found = try await source(hardcover).find(SeriesQuery(name: "slough house", books: [SeriesQueryBook(title: "Slow Horses")]))
        #expect(found == .one(SeriesCandidate(source: .hardcover, id: "6427", title: "Slough House", about: "Mick Herron")))
        // One question, to Hardcover's own address, with the session's key.
        let asked = try #require(hardcover.asked.first)
        #expect(hardcover.asked.count == 1 && asked.url == HardcoverLibraryReader.address)
        #expect(asked.value(forHTTPHeaderField: "Authorization") == "Bearer key-of-a-test")
        #expect(Self.sent(asked).variables["q"] as? String == "slough house")
    }

    // Hardcover's search is loose: only a series of the very name, that has books, is the series.
    @Test func HS_aSeriesOfAnotherNameOrWithNoBooksIsNotIt() async throws {
        let hardcover = FakeHardcover()
        hardcover.answer(Self.found([
            ("1", "Tidewater #1", "Ines Calloway", 4), ("2", "Tidewater", "Ines Calloway", 0), ("3", "The Tidewater Companion", nil, 2),
        ]))
        #expect(try await source(hardcover).find(SeriesQuery(name: "Tidewater", books: [])) == SeriesFinding.none)
        #expect(hardcover.asked.count == 1)
    }

    @Test func HS_severalByOneNameAreNarrowedByABook() async throws {
        let two = Self.found([("11", "Tidewater", "A. N. Other", 2), ("12", "Tidewater", "Ines Calloway", 3)])
        let others = Self.books([(1, "Low Water", 5), (2, "Spring Tide", 5)])
        let ours = Self.books([(1, "Salt Road", 5), (2, "The Drowned Bell", 5), (3, "Harbour of Glass", 5)])

        var hardcover = FakeHardcover()
        for answer in [two, others, ours] { hardcover.answer(answer) }
        var found = try await source(hardcover).find(SeriesQuery(name: "Tidewater", books: [SeriesQueryBook(title: "The Drowned Bell")]))
        guard case .one(let one) = found else { Issue.record("not one: \(found)"); return }
        #expect(one.id == "12" && one.held == 1 && one.known?.editions.map(\.title) == ["Salt Road", "The Drowned Bell", "Harbour of Glass"])
        #expect(hardcover.asked.dropFirst().map { Self.sent($0).variables["series"] as? Int } == [11, 12])

        // A book that is in neither: the owner says which.
        hardcover = FakeHardcover()
        for answer in [two, others, ours] { hardcover.answer(answer) }
        found = try await source(hardcover).find(SeriesQuery(name: "Tidewater", books: [SeriesQueryBook(title: "Lantern Reef")]))
        guard case .several(let several) = found else { Issue.record("not several: \(found)"); return }
        #expect(several.map(\.id) == ["11", "12"] && several.map(\.about) == ["A. N. Other", "Ines Calloway"])
        #expect(several.allSatisfy { $0.known != nil && $0.held == 0 })
    }

    @Test func HS_halfNumbersAreKeptAsWritten() async throws {
        let list = try await sloughHouse().list
        #expect(list.editions.first { $0.title == "The List" }?.number == "2.5")
        #expect(list.editions.prefix(4).map(\.number) == ["1", "2", "2.5", "3"])
        #expect(list.editions.prefix(4).map(\.sort) == [1, 2, 2.5, 3])
    }

    // Translations and omnibus editions are left out by the question itself; of what
    // is still at one place, the one most read is the work.
    @Test func HS_oneEntryAWork() async throws {
        let (list, hardcover) = try await sloughHouse()
        #expect(list.editions.count == 13)
        #expect(list.editions.filter { $0.title == "London Rules" }.map(\.id) == ["london-rules"])
        let sent = Self.sent(try #require(hardcover.asked.first))
        #expect(sent.query.contains("canonical_id: {_is_null: true}") && sent.query.contains("compilation: {_eq: false}"))
        #expect(sent.variables["series"] as? Int == 6427)
    }

    // Of two copies of a work at one place, the one most read is kept, whichever comes first.
    @Test func HS_ofTwoAtOnePlaceTheMostReadIsKept() async throws {
        let hardcover = FakeHardcover()
        hardcover.answer(Self.books([(1, "Salt Road (German)", 2), (1, "Salt Road", 300), (2, "The Drowned Bell", 40), (2, "Drowned Bell, The", 3)]))
        let candidate = SeriesCandidate(source: .hardcover, id: "12", title: "Tidewater")
        #expect(try await source(hardcover).list(candidate).editions.map(\.title) == ["Salt Road", "The Drowned Bell"])
    }

    // A long series comes a page at a time: each page is asked for until one is short.
    @Test func HS_aLongSeriesIsReadPageByPage() async throws {
        let hardcover = FakeHardcover()
        hardcover.answer(Self.books((1...100).map { (Double($0), "Book \($0)", 5) }))
        hardcover.answer(Self.books((101...130).map { (Double($0), "Book \($0)", 5) }))
        let candidate = SeriesCandidate(source: .hardcover, id: "12", title: "Tidewater")
        let list = try await source(hardcover).list(candidate)
        #expect(list.editions.count == 130 && list.editions.last?.number == "130")
        #expect(hardcover.asked.map { Self.sent($0).variables["offset"] as? Int } == [0, 100])
        #expect(hardcover.asked.map { Self.sent($0).variables["limit"] as? Int } == [100, 100])
    }

    @Test func HS_anEntryCarriesItsSlugAndISBN() async throws {
        let first = try #require(try await sloughHouse().list.editions.first)
        #expect(first.id == "slow-horses" && first.title == "Slow Horses" && first.authors == ["Mick Herron"])
        #expect(first.isbn == "9781641292979" && first.otherISBNs == ["9781569479018", "9781445005164"])
        #expect(first.releaseDate == Date(timeIntervalSince1970: 1_275_350_400))
    }

    // A book with no place is not listed beside books that have one; where none has, all are.
    @Test func HS_aBookWithNoPlaceIsLeftOutBesideThoseThatHaveOne() async throws {
        var hardcover = FakeHardcover()
        hardcover.answer(Self.books([(1, "Salt Road", 5), (nil, "Tidewater: The Complete Saga", 1), (2, "The Drowned Bell", 5)]))
        let candidate = SeriesCandidate(source: .hardcover, id: "12", title: "Tidewater")
        #expect(try await source(hardcover).list(candidate).editions.map(\.title) == ["Salt Road", "The Drowned Bell"])

        hardcover = FakeHardcover()
        hardcover.answer(Self.books([(nil, "Salt Road", 5), (nil, "The Drowned Bell", 5)]))
        let unnumbered = try await source(hardcover).list(candidate)
        #expect(unnumbered.editions.map(\.title) == ["Salt Road", "The Drowned Bell"] && unnumbered.editions.map(\.number) == [nil, nil])
    }

    // What Hardcover answers to a key it no longer knows.
    @Test func HS_aSignInThatNoLongerWorksIsSignedOut() async throws {
        let hardcover = FakeHardcover()
        hardcover.answer(["error": "invalid_token", "error_description": "Token is not associated with a user"], status: 401)
        await #expect(throws: HardcoverError.signedOut) {
            _ = try await source(hardcover).find(SeriesQuery(name: "Slough House", books: []))
        }
        #expect(SeriesCheck.reason(for: HardcoverError.signedOut) == .needsLinking)
    }

    @Test func HS_listDoesNotFold() async throws {
        let list = try await sloughHouse().list
        #expect(list.folds == false && list.source == .hardcover && list.id == "6427" && list.title == "Slough House" && list.store == nil)
    }
}
