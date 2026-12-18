import Foundation
import GRDB
import Testing
import VoxCarrelFixtures
@testable import VoxCarrelCore

/// One rule for which series a book is in: the name trimmed, its spaces made single,
/// and case and accents set aside. Every list of series and every series' books keep it.
@Suite struct SeriesNameTests {
    @Test func SN1_theKeySetsAsideCaseAccentsAndSpaces() {
        #expect(SeriesName.key("The Expanse") == SeriesName.key("  the  expanse "))
        #expect(SeriesName.key("Les Misérables") == SeriesName.key("les miserables"))
        #expect(SeriesName.key("The Expanse") != SeriesName.key("Expanse"))
        #expect(SeriesName.key("   ") == nil && SeriesName.key(nil) == nil)
        #expect(SeriesName.tidy("  The   Expanse ") == "The Expanse")
    }

    private func library() throws -> LibraryService {
        let root = try makeTempDir().appendingPathComponent("Library", isDirectory: true)
        let service = LibraryService(store: try LibraryStore(libraryRoot: root))
        func add(_ title: String, _ series: String?, _ number: String? = nil) throws {
            var details = BookMetadata(title: title, authors: ["James Corey"])
            details.series = series
            details.seriesNumber = number
            _ = try service.store.insert(Book(metadata: details, dateAdded: Date()), files: [])
        }
        try add("Leviathan Wakes", "The Expanse", "1")
        try add("Caliban's War", "The Expanse", "2")
        try add("Abaddon's Gate", "the expanse ", "3")
        try add("Dune", "Dune", "1")
        try add("Alone", nil)
        return service
    }

    @Test func SN2_theSidebarListsOneSeriesThatOpensAllItsBooks() throws {
        let service = try library()
        // Shown by the spelling most of its books have.
        #expect(try service.store.distinctValues(.series) == ["Dune", "The Expanse"])
        for asked in ["The Expanse", "the expanse", "THE EXPANSE  "] {
            #expect(try service.store.books(where: .series, equals: asked).count == 3, "\(asked)")
        }
        #expect(try service.librarySeriesBooks(named: "the expanse ").count == 3)
        #expect(try SeriesReading(store: service.store, wholeLibrary: true).books(ofSeries: "The Expanse").count == 3)
    }

    @Test func SN3_statisticsCountsTheSeriesOnce() throws {
        let service = try library()
        let books = try service.store.books()
        let figures = LibraryFigures.make(books: books, formats: [:], audioBookIds: [], ebookBookIds: [], comicBookIds: [])
        #expect(figures.series == 2)
    }

    /// Lists stored under one spelling are found by any, and are left as they were
    /// stored, so that an earlier version of the app still finds them; saving a list
    /// again keeps one list for the series.
    @Test func SN4_storedListsAreFoundByAnySpelling() throws {
        let root = try makeTempDir().appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            let queue = try DatabaseQueue(path: root.appendingPathComponent(LibraryStore.databaseFileName).path)
            try LibraryStore.migrator.migrate(queue, upTo: "v32")
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO seriesLink (seriesKey, seriesName, audibleSeriesId, audibleSeriesTitle, store, checkedAt)
                    VALUES ('The Expanse', 'The Expanse', 'B0OLD', 'Old', 'us', 1),
                           ('Dune', 'Dune', 'B0DUNE', 'Dune', 'us', 3);
                    """)
            }
        }
        let store = try LibraryStore(libraryRoot: root)
        #expect(try store.seriesListKeys() == ["Dune", "The Expanse"])
        #expect(try store.seriesList(key: "the expanse ")?.link.audibleSeriesId == "B0OLD")
        #expect(try store.seriesList(key: "Dune")?.link.audibleSeriesId == "B0DUNE")
        try store.deleteSeriesList(key: "THE EXPANSE")
        #expect(try store.seriesList(key: "The Expanse") == nil)
    }

    /// A list is stored under the spelling the series' books have, exactly: 1.0.x, which
    /// matches series exactly, would otherwise take it for a list of no book and delete it.
    @Test func SN_aListIsStoredUnderTheBooksOwnSpelling() throws {
        let root = try makeTempDir().appendingPathComponent("Library", isDirectory: true)
        let service = LibraryService(store: try LibraryStore(libraryRoot: root))
        for index in 1...3 {
            var details = BookMetadata(title: "Book \(index)", authors: ["Ann"])
            details.series = index == 3 ? "the  saga" : "The Saga "
            details.seriesNumber = "\(index)"
            _ = try service.store.insert(Book(metadata: details, dateAdded: Date()), files: [])
        }
        let editions = (1...4).map { SeriesEdition(id: "B\($0)", title: "Book \($0)", number: "\($0)", sort: Double($0), authors: ["Ann"]) }
        try service.saveSeriesList(
            AudibleSeriesList(ref: AudibleSeriesRef(id: "S", title: "The Saga", number: nil, store: .uk), editions: editions),
            forSeries: "The Saga", now: Date())
        #expect(try service.store.seriesListKeys() == ["The Saga "])
    }
}

