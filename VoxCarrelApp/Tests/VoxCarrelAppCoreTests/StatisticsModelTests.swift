import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// The Statistics page's figures: which year it opens on, how a figure opens its books, and
/// the offer about many books finished on one day.
@MainActor
@Suite struct StatisticsModelTests {
    private func noon(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    /// Gives these books (by title) a reading each on the day, as a past mark would.
    @discardableResult
    private func read(
        _ h: Harness, _ titles: [String], on day: Date, basis: BookEvent.Basis = .byHand
    ) throws -> [Int64] {
        try titles.map { title in
            try h.store().addReading(toBook: try h.id(title), on: day, basis: basis).id
        }
    }

    private func stats(_ h: Harness) async -> StatisticsModel {
        let stats = h.model.statistics
        await stats.reload()
        return stats
    }

    /// Titles of the first six demo books, for a day on which they are all marked finished.
    private func sixTitles(_ h: Harness) -> [String] {
        Array(h.model.rows.map(\.book.title).prefix(6))
    }

    @Test func itOpensOnTheNewestYearWithReadings() async throws {
        let h = try await Harness.demo()
        let titles = sixTitles(h)
        // Later than any date the demo's own readings have.
        try read(h, [titles[0]], on: noon(2029, 5, 1))
        try read(h, [titles[1]], on: noon(2031, 3, 1))
        let stats = await stats(h)
        #expect(stats.year == 2031)
        #expect(stats.years.prefix(2) == [2031, 2029])
    }

    @Test func withNoReadingsItIsAllTime() async throws {
        let h = try await Harness.empty()
        var book = Book(metadata: BookMetadata(title: "Harbour Lights", authors: ["Ines Calloway"]), folderPath: nil, needsAttention: false)
        book.externalCopies = [ExternalCopy(kind: .audible, form: .audio, store: "uk")]
        _ = try h.store().insert(book, files: [])
        let stats = await stats(h)
        #expect(stats.year == nil)
        #expect(stats.reading.books == 0)
        #expect(stats.library.books > 0)
    }

    @Test func changingTheYearChangesTheFigures() async throws {
        let h = try await Harness.demo()
        let titles = sixTitles(h)
        try read(h, [titles[0]], on: noon(2029, 5, 1))
        try read(h, [titles[1], titles[2]], on: noon(2031, 3, 1))
        let stats = await stats(h)
        #expect(stats.reading.books == 2)
        stats.year = 2029
        #expect(stats.reading.books == 1)
        stats.year = nil
        #expect(stats.reading.books == stats.reading.byYear.map(\.books).reduce(0, +) + stats.reading.withNoDate)
        #expect(stats.reading.byYear.suffix(2) == [YearCount(year: 2029, books: 1), YearCount(year: 2031, books: 2)])
    }

    @Test func showOpensThoseBooks() async throws {
        let h = try await Harness.demo()
        let titles = sixTitles(h)
        try read(h, Array(titles.prefix(4)), on: noon(2031, 3, 1))
        let stats = await stats(h)
        let counted = try #require(stats.reading.byAuthor.first)
        stats.show(counted)
        await h.model.latestReload?.value
        #expect(h.model.sidebarSelection == .statisticsBooks)
        #expect(h.model.statisticsPick == StatisticsPick(title: counted.name, bookIds: counted.bookIds))
        #expect(Set(h.model.rows.map(\.id)) == Set(counted.bookIds))
        #expect(h.model.windowTitle == counted.name)
    }

    @Test func showOpensAReadNotOwnedBookWhileTheSwitchIsOff() async throws {
        let h = try await Harness.demo()
        var book = Book(metadata: BookMetadata(title: "Borrowed Years", authors: ["Wren Halloway"]), folderPath: nil, needsAttention: false)
        book.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: "StoryGraph", holding: .readNotOwned)]
        let id = try #require(try h.store().insert(book, files: []).id)
        try h.store().addReading(toBook: id, on: noon(2026, 2, 2), basis: .byHand)
        await h.model.reloadAll()
        #expect(!h.model.showsBooksWithoutFiles)
        let stats = await stats(h)
        let counted = try #require(stats.reading.byAuthor.first { $0.name == "Wren Halloway" })
        #expect(counted.bookIds == [id])
        stats.show(counted)
        await h.model.latestReload?.value
        #expect(h.model.rows.map(\.id) == [id])
    }

    @Test func selectingAnotherListClearsThePick() async throws {
        let h = try await Harness.demo()
        try read(h, [sixTitles(h)[0]], on: noon(2031, 3, 1))
        let stats = await stats(h)
        stats.show(try #require(stats.reading.byAuthor.first))
        await h.model.latestReload?.value
        h.model.sidebarSelection = .audiobooks
        await h.model.latestReload?.value
        #expect(h.model.statisticsPick == nil)
    }

    @Test func withNoPickTheBooksFallBackToStatistics() async throws {
        let h = try await Harness.demo()
        h.model.sidebarSelection = .statisticsBooks
        await h.model.latestReload?.value
        #expect(h.model.sidebarSelection == .statistics)
        #expect(h.model.rows.isEmpty)
        #expect(h.model.booksContent == .statistics)
    }

    @Test func markingACrowdedDayUnknown() async throws {
        let h = try await Harness.demo()
        let titles = sixTitles(h)
        let day = noon(2026, 3, 3)
        try read(h, titles, on: day, basis: .recovered)
        let stats = await stats(h)
        #expect(stats.crowded.count == 1)
        let before = stats.reading.books
        await stats.markUnknown(try #require(stats.crowded.first))
        #expect(stats.reading.books == before - 6)
        stats.year = nil
        #expect(stats.reading.withNoDate == 6)
        #expect(stats.crowded.isEmpty && stats.canPutBack)
    }

    @Test func putBackRestoresTheDates() async throws {
        let h = try await Harness.demo()
        let day = noon(2026, 3, 3)
        try read(h, sixTitles(h), on: day, basis: .recovered)
        let stats = await stats(h)
        let before = stats.reading
        await stats.markUnknown(try #require(stats.crowded.first))
        await stats.putBack()
        #expect(stats.reading == before)
        #expect(stats.crowded.isEmpty)
        #expect(!stats.canPutBack)
    }

    @Test func theyWereIsRemembered() async throws {
        let h = try await Harness.demo()
        try read(h, sixTitles(h), on: noon(2026, 3, 3), basis: .recovered)
        let stats = await stats(h)
        stats.dismiss(try #require(stats.crowded.first))
        #expect(stats.crowded.isEmpty)
        let again = StatisticsModel(model: h.model)
        await again.reload()
        #expect(again.crowded.isEmpty)
    }

    @Test func readNotOwnedBooksAreNotInTheLibraryFigures() async throws {
        let h = try await Harness.demo()
        let owned = await stats(h).library.books
        var book = Book(metadata: BookMetadata(title: "Borrowed Years", authors: ["Wren Halloway"]), folderPath: nil, needsAttention: false)
        book.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: "StoryGraph", holding: .readNotOwned)]
        let id = try #require(try h.store().insert(book, files: []).id)
        try h.store().addReading(toBook: id, on: noon(2026, 2, 2), basis: .byHand)
        let stats = await stats(h)
        #expect(stats.library.books == owned)
        #expect(stats.reading.byAuthor.contains { $0.name == "Wren Halloway" })
    }
}
