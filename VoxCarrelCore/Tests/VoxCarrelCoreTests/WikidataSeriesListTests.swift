import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// WL1–WL2: Wikidata's list of a series kept for a series of the library.
@Suite struct WikidataSeriesListTests {
    typealias F = LibraryFixture

    private func imported(_ f: F, _ title: String, number: String) throws -> Int64 {
        var tags = BookMetadata(title: title, authors: ["Ines Calloway"])
        tags.series = "Tidewater"
        tags.seriesNumber = number
        let file = try f.makeM4B("\(title).m4b", tags: tags)
        let result = try f.service.importItems([ImportItem(candidate: f.candidate([file], tags))])
        return try f.importedId(result.outcomes[0])
    }

    private var list: WikidataSeries {
        WikidataSeries(id: "Q200", title: "Tidewater Chronicles", about: "series of novels", books: [
            WikidataSeriesBook(id: "Q201", title: "Salt Road", number: "1", authors: ["Ines Calloway"]),
            WikidataSeriesBook(id: "Q202", title: "The Drowned Bell", number: "2", authors: ["Ines Calloway"]),
            WikidataSeriesBook(id: "Q203", title: "Harbour of Glass", number: "3", authors: ["Ines Calloway"]),
            WikidataSeriesBook(id: "Q205", title: "A Tidewater Companion", number: nil, authors: ["Ines Calloway"]),
        ])
    }

    // WL1: the list is kept as Wikidata's; the library's books are matched to it by
    // title; what it lacks is missing, in order, the unnumbered one last; a book the
    // owner numbers otherwise is said to be numbered differently.
    @Test func WL1_wikidatasListIsKeptAndMatchedByTitle() throws {
        let f = try F()
        let salt = try imported(f, "Salt Road", number: "1")
        let harbour = try imported(f, "Harbour of Glass", number: "4")
        #expect(try f.service.seriesCompleteness(forSeries: "Tidewater") == nil)
        try f.service.saveSeriesList(list, forSeries: "Tidewater", now: Date(timeIntervalSince1970: 1_800_000_000))
        let state = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        #expect(state.link.source == .wikidata && state.link.sourceSeriesId == "Q200")
        #expect(state.link.sourceSeriesTitle == "Tidewater Chronicles")
        #expect(state.ownedCount == 2 && state.totalCount == 4)
        #expect(state.missing.map(\.entry.preferred.title) == ["The Drowned Bell", "A Tidewater Companion"])
        #expect(state.missing.map(\.entry.number) == ["2", nil] && state.missing.map(\.entry.preferred.id) == ["Q202", "Q205"])
        #expect(state.numberDifferences == [harbour: "3"] && state.notInList.isEmpty)
        _ = salt
        // The owner's numbers can be made the list's, as with any source.
        #expect(try f.service.editsUsingAudibleNumbers(forSeries: "Tidewater").map(\.metadata.seriesNumber) == ["3"])
    }

    // WL2: a list from another source takes the place of the one kept, and an entry
    // hidden under one source's list is not kept hidden by its number under another's.
    @Test func WL2_oneSourceTakesThePlaceOfAnother() throws {
        let f = try F()
        _ = try imported(f, "Salt Road", number: "1")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let audible = AudibleSeriesList(
            ref: AudibleSeriesRef(id: "B0SERIES01", title: "Tidewater", number: nil, store: .us),
            editions: [
                SeriesEdition(id: "B000000001", title: "Salt Road", number: "1", sort: 1),
                SeriesEdition(id: "B000000002", title: "The Drowned Bell", number: "2", sort: 2),
            ])
        try f.service.saveSeriesList(audible, forSeries: "Tidewater", now: now)
        var state = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        #expect(state.link.source == .audible && state.missing.count == 1)
        try f.service.setMissingEntry(id: state.missing[0].id, hidden: true)

        try f.service.saveSeriesList(list, forSeries: "Tidewater", now: now)
        state = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        #expect(state.link.source == .wikidata && state.missing.count == 3 && state.missing.allSatisfy { !$0.isHidden })
        try f.service.unlinkSeries(named: "Tidewater")
        #expect(try f.service.seriesCompleteness(forSeries: "Tidewater") == nil)
        #expect(SeriesSource.wikidata.title == "Wikidata" && SeriesSource.audible.title == "Audible")
    }

    // WL3: Wikidata's books are kept one for one, two that share a number included;
    // one with no number takes its place after the numbered, and keeps its first date.
    @Test func WL3_twoBooksWithOneNumberAreBothKept() throws {
        let f = try F()
        _ = try imported(f, "Salt Road", number: "1")
        let day = Date(timeIntervalSince1970: 1_300_000_000)
        let series = WikidataSeries(id: "Q200", title: "Tidewater Chronicles", about: nil, books: [
            WikidataSeriesBook(id: "Q201", title: "Salt Road", number: "1", authors: ["Ines Calloway"]),
            WikidataSeriesBook(id: "Q202", title: "The Drowned Bell", number: "2", authors: ["Ines Calloway"]),
            WikidataSeriesBook(id: "Q203", title: "Harbour of Glass", number: "2", authors: ["Ines Calloway"]),
            WikidataSeriesBook(id: "Q205", title: "A Tidewater Companion", number: nil, authors: [], firstDate: day),
        ])
        let list = SeriesList(series)
        #expect(!list.folds && list.source == .wikidata)
        #expect(list.editions.map(\.sort) == [1, 2, 2, 1_000_003] && list.editions[3].releaseDate == day)
        try f.service.saveSeriesList(series, forSeries: "Tidewater", now: Date(timeIntervalSince1970: 1_800_000_000))
        let state = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        #expect(state.ownedCount == 1 && state.totalCount == 4)
        #expect(Set(state.missing.map(\.entry.preferred.id)) == ["Q202", "Q203", "Q205"])
    }

    // WL4: a list that knows its books by ISBN finds the library's book by its own
    // ISBN, whatever the two call it; the ISBN is kept with the stored entry.
    @Test func WL4_aBookIsMatchedToAListByItsISBN() throws {
        let f = try F()
        var tags = BookMetadata(title: "Tom Clancy Oath of Office", authors: ["Marc Cameron"])
        tags.series = "Tidewater"
        tags.isbn = "978-0-7352-1595-5"
        let file = try f.makeM4B("Oath.m4b", tags: tags)
        let id = try f.importedId(try f.service.importItems([ImportItem(candidate: f.candidate([file], tags))]).outcomes[0])
        #expect(try f.service.librarySeriesBooks(named: "Tidewater").map(\.isbn) == ["978-0-7352-1595-5"])

        let list = SeriesList(
            source: .hardcover, id: "jack-ryan", title: "Jack Ryan", store: nil,
            editions: [
                SeriesEdition(id: "oath-of-office", title: "Oath of Office", number: "19", sort: 19, isbn: "0735215952"),
                SeriesEdition(id: "code-of-honor", title: "Code of Honor", number: "20", sort: 20, isbn: "9780525541721"),
            ], folds: false)
        try f.service.saveSeriesList(list, forSeries: "Tidewater", now: Date(timeIntervalSince1970: 1_800_000_000), origin: .first, fellFrom: nil)
        let state = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        #expect(state.link.source == .hardcover && state.ownedCount == 1 && state.notInList.isEmpty)
        #expect(state.missing.map(\.entry.preferred.id) == ["code-of-honor"] && state.missing.first?.entry.isbns == ["9780525541721"])
        _ = id
    }

    // WL5: of two books of Wikidata's list that share a number, hiding one does not
    // hide the other when the series is checked again.
    @Test func WL5_hidingOneOfTwoBooksWithOneNumberLeavesTheOtherShown() throws {
        let f = try F()
        _ = try imported(f, "Salt Road", number: "1")
        let series = WikidataSeries(id: "Q200", title: "Tidewater Chronicles", about: nil, books: [
            WikidataSeriesBook(id: "Q201", title: "Salt Road", number: "1", authors: ["Ines Calloway"]),
            WikidataSeriesBook(id: "Q202", title: "The Drowned Bell", number: "2", authors: ["Ines Calloway"]),
            WikidataSeriesBook(id: "Q203", title: "Harbour of Glass", number: "2", authors: ["Ines Calloway"]),
        ])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try f.service.saveSeriesList(series, forSeries: "Tidewater", now: now)
        var state = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        let bell = try #require(state.missing.first { $0.entry.preferred.id == "Q202" })
        try f.service.setMissingEntry(id: bell.id, hidden: true)

        try f.service.saveSeriesList(series, forSeries: "Tidewater", now: now)
        state = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        #expect(state.missing.filter(\.isHidden).map(\.entry.preferred.id) == ["Q202"])
        #expect(state.missing.filter { !$0.isHidden }.map(\.entry.preferred.id) == ["Q203"])
    }

    // WL6: Hardcover may come to know a work by another copy of it. A book that was
    // hidden stays hidden when the book at its place has a new id and the old is gone.
    @Test func WL6_aHiddenBookStaysHiddenWhenItsPlaceHasANewId() throws {
        let f = try F()
        _ = try imported(f, "Salt Road", number: "1")
        func list(_ second: String) -> SeriesList {
            SeriesList(source: .hardcover, id: "12", title: "Tidewater", store: nil, editions: [
                SeriesEdition(id: "salt-road", title: "Salt Road", number: "1", sort: 1),
                SeriesEdition(id: second, title: "The Drowned Bell", number: "2", sort: 2),
                SeriesEdition(id: "harbour-of-glass", title: "Harbour of Glass", number: "3", sort: 3),
            ], folds: false)
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try f.service.saveSeriesList(list("the-drowned-bell"), forSeries: "Tidewater", now: now, origin: .first, fellFrom: nil)
        var state = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        let bell = try #require(state.missing.first { $0.entry.preferred.id == "the-drowned-bell" })
        try f.service.setMissingEntry(id: bell.id, hidden: true)

        try f.service.saveSeriesList(list("the-drowned-bell-2019"), forSeries: "Tidewater", now: now, origin: .first, fellFrom: nil)
        state = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        #expect(state.missing.filter(\.isHidden).map(\.entry.preferred.id) == ["the-drowned-bell-2019"])
        #expect(state.missing.filter { !$0.isHidden }.map(\.entry.preferred.id) == ["harbour-of-glass"])
    }
}
