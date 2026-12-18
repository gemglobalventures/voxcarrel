import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// Whose list a series' link holds and how it came to be, as stored.
@Suite struct SeriesLinkOriginTests {
    typealias F = LibraryFixture

    let now = Date(timeIntervalSinceReferenceDate: 800_000_000.123456)

    @discardableResult
    private func add(_ store: LibraryStore, _ title: String, number: String?, series: String) throws -> Int64 {
        var metadata = BookMetadata(title: title, authors: ["Tom Clancy"])
        metadata.series = series
        metadata.seriesNumber = number
        return try #require(try store.insert(Book(metadata: metadata), files: []).id)
    }

    private static let tidewater = WikidataSeries(
        id: "Q900001", title: "Tidewater", about: nil,
        books: [
            WikidataSeriesBook(id: "Q900002", title: "Low Water", number: "1", authors: ["Ines Calloway"]),
            WikidataSeriesBook(id: "Q900003", title: "Spring Tide", number: "2", authors: ["Ines Calloway"]),
        ])

    private func row(_ store: LibraryStore, _ key: String) throws -> Row {
        try #require(try store.dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM seriesLink WHERE seriesKey = ?", arguments: [key])
        })
    }

    @Test func SS_v32_aListStoredBeforeReadsBackTheSame() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var before: [String: SeriesCompleteness] = [:]
        do {
            let store = try LibraryStore(libraryRoot: root)
            let service = LibraryService(store: store)
            try add(store, "Patriot Games", number: "2", series: "Jack Ryan")
            try add(store, "Low Water", number: "1", series: "Tidewater")
            try service.saveSeriesList(SeriesStoreTests.list(SeriesStoreTests.four), forSeries: "Jack Ryan", now: now)
            try service.saveSeriesList(Self.tidewater, forSeries: "Tidewater", now: now)
            for name in ["Jack Ryan", "Tidewater"] {
                before[name] = try #require(try service.seriesCompleteness(forSeries: name))
            }
            // As a catalogue of the version before holds them.
            try store.dbQueue.write { db in
                try db.execute(sql: """
                    ALTER TABLE seriesLink DROP COLUMN origin; ALTER TABLE seriesLink DROP COLUMN fellFrom;
                    ALTER TABLE seriesEntry DROP COLUMN isbns;
                    DELETE FROM grdb_migrations WHERE identifier = 'v32';
                    """)
            }
            #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) } == false)
        }

        let store = try LibraryStore(libraryRoot: root)
        let service = LibraryService(store: store)
        let ryan = try #require(try service.seriesCompleteness(forSeries: "Jack Ryan"))
        let tide = try #require(try service.seriesCompleteness(forSeries: "Tidewater"))

        #expect(ryan.link.source == .audible && ryan.link.origin == .first && ryan.link.fellFrom == nil)
        #expect(ryan.link.store == .uk)
        // A list from a source other than Audible stays with that source.
        #expect(tide.link.source == .wikidata && tide.link.origin == .chosen && tide.link.fellFrom == nil)

        for (name, now) in [("Jack Ryan", ryan), ("Tidewater", tide)] {
            let was = try #require(before[name])
            #expect(now.ownedCount == was.ownedCount && now.totalCount == was.totalCount)
            #expect(now.missing.map(\.entry) == was.missing.map(\.entry))
            #expect(now.numberDifferences == was.numberDifferences && now.notInList == was.notInList)
            #expect(now.link.sourceSeriesId == was.link.sourceSeriesId)
            #expect(now.link.sourceSeriesTitle == was.link.sourceSeriesTitle && now.link.checkedAt == was.link.checkedAt)
            #expect(now.missing.allSatisfy { $0.entry.isbns.isEmpty })
        }
    }

    @Test func SS_aHardcoverLinkIsStoredWithAStoreOlderVersionsDoNotKnow() throws {
        let f = try F()
        try add(f.store, "Slow Horses", number: "1", series: "Slough House")
        let list = SeriesList(
            source: .hardcover, id: "slough-house", title: "Slough House", store: nil,
            editions: [
                SeriesEdition(id: "slow-horses", title: "Slow Horses", number: "1", sort: 1),
                SeriesEdition(id: "dead-lions", title: "Dead Lions", number: "2", sort: 2),
            ],
            folds: false)
        try f.service.saveSeriesList(list, forSeries: "Slough House", now: now, origin: .first, fellFrom: nil)

        let stored = try row(f.store, "Slough House")
        // No `AudibleStore`: a version that knows no Hardcover reads the series as not checked.
        #expect(stored["store"] as String == "hardcover" && AudibleStore(rawValue: "hardcover") == nil)
        #expect(stored["source"] as String == "hardcover")

        let status = try #require(try f.service.seriesCompleteness(forSeries: "Slough House"))
        #expect(status.link.source == .hardcover && status.link.store == nil)
        #expect(status.link.sourceSeriesId == "slough-house" && status.link.sourceSeriesTitle == "Slough House")
        #expect(status.ownedCount == 1 && status.totalCount == 2)
        #expect(status.missing.map(\.entry.ids) == [["dead-lions"]])
    }

    @Test func SS_originAndFellFromComeBack() throws {
        let f = try F()
        try add(f.store, "Low Water", number: "1", series: "Tidewater")
        let list = SeriesList(
            source: .wikidata, id: "Q900001", title: "Tidewater", store: nil,
            editions: [SeriesEdition(id: "Q900002", title: "Low Water", number: "1", sort: 1)], folds: true)
        let pass = SeriesPass(source: .audible, reason: .notReached)
        try f.service.saveSeriesList(list, forSeries: "Tidewater", now: now, origin: .fallback, fellFrom: pass)

        let status = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        #expect(status.link.origin == .fallback && status.link.fellFrom == pass)
        #expect(try row(f.store, "Tidewater")["fellFrom"] as String? == "audible:notReached")
        #expect(try row(f.store, "Tidewater")["origin"] as String == "fallback")
    }

    @Test func SS_whatWasPassedIsKeptOnlyForAFallback() throws {
        let f = try F()
        try add(f.store, "Low Water", number: "1", series: "Tidewater")
        let list = SeriesList(
            source: .wikidata, id: "Q900001", title: "Tidewater", store: nil,
            editions: [SeriesEdition(id: "Q900002", title: "Low Water", number: "1", sort: 1)], folds: true)
        try f.service.saveSeriesList(
            list, forSeries: "Tidewater", now: now, origin: .chosen, fellFrom: SeriesPass(source: .audible, reason: .refused))

        let status = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        #expect(status.link.origin == .chosen && status.link.fellFrom == nil)
    }

    @Test func SS_anISBNIsStoredWithItsEntry() throws {
        let f = try F()
        try add(f.store, "Low Water", number: "1", series: "Tidewater")
        var second = SeriesEdition(id: "Q900003", title: "Spring Tide", number: "2", sort: 2)
        second.isbn = "9780735215955"
        let list = SeriesList(
            source: .wikidata, id: "Q900001", title: "Tidewater", store: nil,
            editions: [SeriesEdition(id: "Q900002", title: "Low Water", number: "1", sort: 1), second], folds: true)
        try f.service.saveSeriesList(list, forSeries: "Tidewater", now: now, origin: .first, fellFrom: nil)

        let status = try #require(try f.service.seriesCompleteness(forSeries: "Tidewater"))
        #expect(status.missing.map(\.entry.isbns) == [["9780735215955"]])
    }
}
