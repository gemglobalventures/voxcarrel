import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

private let seriesName = "Tidewater Chronicles"

/// Audible and Wikidata asked for a series through the one interface. The demo library
/// has three books of "Tidewater Chronicles", numbered 1 to 3. Nothing reaches the network.
@MainActor
@Suite struct SeriesSourcesTests {
    private typealias Member = FakeCatalogue.Member

    private static let members = [
        Member(asin: "B0SALTROAD", title: "Salt Road", number: "1"),
        Member(asin: "B0DROWNBEL", title: "The Drowned Bell", number: "2"),
        Member(asin: "B0HARBOURG", title: "Harbour of Glass", number: "3"),
        Member(asin: "B0GLASSTID", title: "The Glass Tide", number: "4"),
        Member(asin: "B0LANTERNR", title: "Lantern Reef", number: "5"),
    ]
    private static let search = #"{"search":[{"id":"Q200","label":"Tidewater Chronicles","description":"series of novels"}]}"#
    private static func row(_ series: String, _ book: String, _ label: String, _ ordinal: String?, author: String) -> String {
        let place = ordinal.map { ",\"ordinal\":{\"value\":\"\($0)\"}" } ?? ""
        return "{\"s\":{\"value\":\"http://www.wikidata.org/entity/\(series)\"},\"book\":{\"value\":\"http://www.wikidata.org/entity/\(book)\"},"
            + "\"bookLabel\":{\"value\":\"\(label)\"},\"authorLabel\":{\"value\":\"\(author)\"}\(place)}"
    }
    private static func answer(_ rows: [String]) -> String { "{\"results\":{\"bindings\":[" + rows.joined(separator: ",") + "]}}" }

    private func harness(_ series: [FakeCatalogue.Series]) async throws -> (Harness, LibraryWorker, SeriesQuery) {
        let h = try await Harness.demo(start: false)
        h.model.audibleStore = .us
        h.model.otherAudibleStores = []
        h.lookup.catalogue.set(series)
        await h.model.start()
        let worker = try #require(h.model.worker)
        let books = SeriesRows.booksToAsk(try await worker.seriesCheckBooks(named: seriesName))
        return (h, worker, SeriesRows.query(named: seriesName, asking: books, of: books))
    }

    // MARK: Audible

    @Test func SL1_audibleFindsTheSeriesItsBooksAgreeOn() async throws {
        let (h, worker, query) = try await harness([.init(id: "B0TIDEWATR", title: seriesName, members: Self.members)])
        let source = AudibleSeriesSource(worker: worker)
        #expect(source.source == .audible)

        let found = try await source.find(query)
        guard case .one(let candidate) = found else {
            Issue.record("not one series: \(found)")
            return
        }
        #expect(candidate.source == .audible && candidate.id == "B0TIDEWATR" && candidate.title == seriesName)
        #expect(candidate.store == .us && candidate.choiceId == "us:B0TIDEWATR")
        // Two books that agree are enough: the third is not asked about.
        #expect(candidate.held == 2 && h.lookup.catalogue.bookRequests.count == 2)

        let list = try await source.list(candidate)
        #expect(list.source == .audible && list.id == "B0TIDEWATR" && list.store == .us && list.folds)
        #expect(list.editions.map(\.id) == Self.members.map(\.asin))
    }

    @Test func SL1_audibleOffersSeveralWhenNoneIsClear() async throws {
        let first = Array(Self.members.prefix(3))
        let (_, worker, query) = try await harness([
            .init(id: "B0TIDEWATR", title: seriesName, members: first),
            .init(id: "B0TIDEWAT2", title: "Tidewater (publication order)", members: first),
        ])
        let found = try await AudibleSeriesSource(worker: worker).find(query)
        guard case .several(let candidates) = found else {
            Issue.record("not several: \(found)")
            return
        }
        #expect(Set(candidates.map(\.id)) == ["B0TIDEWATR", "B0TIDEWAT2"])
        #expect(candidates.allSatisfy { $0.held == 3 && $0.numbers == ["1", "2", "3"] })
    }

    @Test func SL1_audibleFindsNoneWhenItListsNoSeries() async throws {
        let (_, worker, query) = try await harness([])
        #expect(try await AudibleSeriesSource(worker: worker).find(query) == .none)
    }

    @Test func SL1_aFailureIsThrown() async throws {
        let (h, worker, query) = try await harness([])
        h.lookup.catalogue.fail(.notReachable)
        await #expect(throws: LookupError.notReachable) { try await AudibleSeriesSource(worker: worker).find(query) }
    }

    // MARK: Wikidata

    @Test func SL2_wikidataFindsTheOnlySeriesAndAlreadyHasItsList() async throws {
        let (h, worker, query) = try await harness([])
        h.lookup.catalogue.setWikidata(search: Self.search, books: Self.answer([
            Self.row("Q200", "Q201", "Salt Road", "1", author: "Ines Calloway"),
            Self.row("Q200", "Q202", "The Drowned Bell", "2", author: "Ines Calloway"),
            Self.row("Q200", "Q204", "The Glass Tide", "4", author: "Ines Calloway"),
        ]))
        let source = WikidataSeriesSource(worker: worker)
        #expect(source.source == .wikidata)

        let found = try await source.find(query)
        guard case .one(let candidate) = found else {
            Issue.record("not one series: \(found)")
            return
        }
        #expect(candidate.source == .wikidata && candidate.id == "Q200" && candidate.choiceId == "wikidata:Q200")
        #expect(candidate.store == nil && candidate.about == "series of novels" && candidate.held == 2)

        let asked = h.lookup.catalogue.wikidataRequests.count
        let list = try await source.list(candidate)
        #expect(list.source == .wikidata && list.id == "Q200" && list.store == nil)
        #expect(list.editions.map(\.id) == ["Q201", "Q202", "Q204"] && list.editions.map(\.number) == ["1", "2", "4"])
        // Its books came with the search: nothing more is asked.
        #expect(h.lookup.catalogue.wikidataRequests.count == asked)
    }

    @Test func SL2_wikidataOffersSeveralWhenNoneIsByTheSeriesAuthorAlone() async throws {
        let (h, worker, query) = try await harness([])
        let two = #"{"search":[{"id":"Q200","label":"Tidewater Chronicles"},{"id":"Q300","label":"Tidewater Chronicles"}]}"#
        h.lookup.catalogue.setWikidata(search: two, books: Self.answer([
            Self.row("Q200", "Q201", "Salt Road", "1", author: "Ines Calloway"),
            Self.row("Q200", "Q202", "The Drowned Bell", "2", author: "Ines Calloway"),
            Self.row("Q300", "Q301", "Another Salt Road", "1", author: "Ines Calloway"),
            Self.row("Q300", "Q302", "Low Water", "2", author: "Ines Calloway"),
        ]))
        let found = try await WikidataSeriesSource(worker: worker).find(query)
        guard case .several(let candidates) = found else {
            Issue.record("not several: \(found)")
            return
        }
        // The one that holds most of the library's titles first.
        #expect(candidates.map(\.id) == ["Q200", "Q300"] && candidates.map(\.held) == [2, 0])
    }

    @Test func SL2_wikidataFindsNoneWhenItKnowsNoSuchSeries() async throws {
        let (h, worker, query) = try await harness([])
        h.lookup.catalogue.setWikidata(search: #"{"search":[]}"#, books: Self.answer([]))
        #expect(try await WikidataSeriesSource(worker: worker).find(query) == .none)
    }

    // A source that knows books by ISBN is told the ISBN of each book asked about.
    @Test func aQueryCarriesEachBooksISBN() {
        var book = SeriesCheckBook(id: 1, title: "Salt Road", author: "Ines Calloway", number: "1", asin: nil)
        book.isbn = "9781641292979"
        let query = SeriesRows.query(named: "Tidewater", asking: [book], of: [book])
        #expect(query.books == [SeriesQueryBook(title: "Salt Road", author: "Ines Calloway", asin: nil, isbn: "9781641292979")])
    }
}
