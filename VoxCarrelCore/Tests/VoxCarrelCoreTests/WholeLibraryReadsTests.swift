import Foundation
import Testing
import VoxCarrelFixtures
@testable import VoxCarrelCore

/// The guard against the pattern the release audit was about: a reading of the whole
/// library made once for each book a step touches. Each step here is asked of one book
/// and of twenty in the same library; it must read the library as often either way,
/// and no more than a few times.
@Suite(.serialized) struct WholeLibraryReadsTests {
    private func library(books: Int) throws -> (service: LibraryService, ids: [Int64]) {
        let root = try makeTempDir().appendingPathComponent("Library", isDirectory: true)
        let service = LibraryService(store: try LibraryStore(libraryRoot: root))
        var ids: [Int64] = []
        for index in 0..<books {
            var details = BookMetadata(title: "Book \(index)", authors: ["Author \(index % 7)"])
            details.series = index % 3 == 0 ? "Saga \(index % 5)" : nil
            details.seriesNumber = details.series == nil ? nil : "\(index)"
            details.genres = ["Fantasy"]
            ids.append(try service.store.insert(Book(metadata: details, dateAdded: Date()), files: []).id ?? 0)
        }
        return (service, ids)
    }

    /// The readings `step` makes for one book and for twenty: each in a library of its own.
    private func reads(_ step: (LibraryService, [Int64]) throws -> Void) throws -> (one: Int, twenty: Int) {
        let a = try library(books: 60)
        let one = try WholeLibraryReads.counted { try step(a.service, Array(a.ids.prefix(1))) }
        let b = try library(books: 60)
        let twenty = try WholeLibraryReads.counted { try step(b.service, Array(b.ids.prefix(20))) }
        return (one, twenty)
    }

    /// The counter counts: each reading, and a reading kept for the step only once.
    @Test func WR0_theCounterCountsEveryReading() throws {
        let (service, ids) = try library(books: 5)
        #expect(try WholeLibraryReads.counted { for _ in ids { _ = try service.store.books() } } == 5)
        #expect(try WholeLibraryReads.counted { _ = try service.store.allFiles(); _ = try service.store.books(having: .audio) } == 2)
        #expect(try WholeLibraryReads.counted { try BookScope.readingOnce { for _ in ids { _ = try service.store.books() } } } == 1)
    }

    @Test func WR1_aStatusIsSetWithoutReadingTheLibraryForEachBook() throws {
        let made = try reads { service, ids in try service.setReadStatus(.finished, for: ids) }
        #expect(made.one == made.twenty && made.twenty <= 3, "\(made)")
    }

    @Test func WR2_editsAreSavedWithoutReadingTheLibraryForEachBook() throws {
        let made = try reads { service, ids in
            let edits = try ids.map { id -> BookEdit in
                var edit = BookEdit(book: try #require(try service.store.book(id: id)))
                edit.metadata.title += " (Revised)"
                return edit
            }
            _ = try service.save(edits)
        }
        #expect(made.one == made.twenty && made.twenty <= 3, "\(made)")
    }

    @Test func WR3_upNextIsChangedWithoutReadingTheLibraryForEachBook() throws {
        let made = try reads { service, ids in
            try service.addToUpNext(ids)
            _ = try service.upNext(for: nil, among: nil)
        }
        #expect(made.one == made.twenty && made.twenty <= 3, "\(made)")
    }

    @Test func WR4_editionsAreLinkedWithoutReadingTheLibrary() throws {
        // Two books are the fewest that can be linked.
        let made = try reads { service, ids in try service.linkEditions(ids.count < 2 ? [ids[0], ids[0] + 1] : ids) }
        #expect(made.one == made.twenty && made.twenty <= 3, "\(made)")
    }

    /// The launch check reads the library a few times, however big it is.
    @Test func WR5_theLaunchCheckReadsTheLibraryAFewTimes() throws {
        let small = try library(books: 10)
        let big = try library(books: 80)
        let few = try WholeLibraryReads.counted { _ = try small.service.reconcile() }
        let many = try WholeLibraryReads.counted { _ = try big.service.reconcile() }
        #expect(few == many && many <= 6, "\(few) \(many)")
    }

    /// The series and their missing books, worked out once for the sidebar: with a
    /// stored list for each series, two in the small library and more in the big one.
    @Test func WR6_theSeriesAreReadInOneGo() throws {
        let small = try library(books: 4)
        let big = try library(books: 80)
        for service in [small.service, big.service] {
            for name in try service.store.distinctValues(.series) {
                let editions = (1...4).map { number in
                    SeriesEdition(id: "\(name)-\(number)", title: "\(name) \(number)", number: "\(number)", sort: Double(number), authors: [])
                }
                try service.saveSeriesList(
                    AudibleSeriesList(ref: AudibleSeriesRef(id: name, title: name, number: nil, store: .uk), editions: editions),
                    forSeries: name, now: Date())
            }
        }
        #expect(try small.service.store.distinctValues(.series).count == 2 && big.service.store.distinctValues(.series).count == 5)
        #expect(try !small.service.missingFromSeries().isEmpty)
        let few = try WholeLibraryReads.counted { _ = try small.service.missingFromSeries() }
        let many = try WholeLibraryReads.counted { _ = try big.service.missingFromSeries() }
        #expect(few == many && many <= 3, "\(few) \(many)")
    }
}
