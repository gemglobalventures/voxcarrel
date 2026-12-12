import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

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

    // MARK: Another library

    /// A second library, with six books each read on one day by a past mark; its folder.
    private func otherLibrary(on day: Date) throws -> URL {
        let root = try makeTempDir()
        let store = try LibraryStore(libraryRoot: root)
        try store.setKnowsFilesAgain(false)
        for number in 1...6 {
            var book = Book(
                metadata: BookMetadata(title: "Other \(number)", authors: ["Wren Halloway"]), folderPath: nil,
                needsAttention: false)
            book.externalCopies = [ExternalCopy(kind: .audible, form: .audio, store: "uk")]
            let id = try #require(try store.insert(book, files: []).id)
            try store.addReading(toBook: id, on: day, basis: .recovered)
        }
        return root
    }

    @Test func aNewLibraryHasNothingOfTheLastOne() async throws {
        let h = try await Harness.demo()
        let first = noon(2031, 3, 3)
        let second = noon(2031, 4, 4)
        let titles = h.model.rows.map(\.book.title)
        try read(h, Array(titles[0..<6]), on: first, basis: .recovered)
        try read(h, Array(titles[6..<12]), on: second, basis: .recovered)
        let stats = await stats(h)
        #expect(stats.crowded.count == 2)
        stats.dismiss(stats.crowded[0])
        await stats.markUnknown(try #require(stats.crowded.first))
        #expect(stats.canPutBack)

        let root = try otherLibrary(on: first)
        await h.model.adopt(root)
        await stats.reload()
        #expect(!stats.canPutBack && stats.markedMessage == nil)
        // The day dealt with in the first library is still offered in this one.
        #expect(stats.crowded.count == 1)
        let readings = try LibraryStore(libraryRoot: root).allReadings()
        #expect(readings.count == 6 && readings.allSatisfy { $0.finished != nil })
    }

    @Test func aYearOfHiddenOrWishedBooksIsNotOffered() async throws {
        let h = try await Harness.demo()
        var hidden = Book(metadata: BookMetadata(title: "Out Of Sight", authors: ["Wren Halloway"]), folderPath: nil, needsAttention: false)
        hidden.isHidden = true
        let hiddenId = try #require(try h.store().insert(hidden, files: []).id)
        var wished = Book(metadata: BookMetadata(title: "Moonlit Wish", authors: ["Wren Halloway"]), folderPath: nil, needsAttention: false)
        wished.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: "Goodreads", holding: .wished)]
        let wishedId = try #require(try h.store().insert(wished, files: []).id)
        try h.store().addReading(toBook: hiddenId, on: noon(2033, 1, 1), basis: .byHand)
        try h.store().addReading(toBook: wishedId, on: noon(2034, 1, 1), basis: .byHand)
        // A reading makes a wished book read, not owned; as an older version may leave it, wished still.
        var stillWished = try #require(try h.store().book(id: wishedId))
        stillWished.externalCopies = wished.externalCopies
        try h.store().update(stillWished)
        let stats = await stats(h)
        #expect(!stats.years.contains(2033) && !stats.years.contains(2034))
    }

    @Test func theUndoStaysWhileAnotherDayIsPending() async throws {
        let h = try await Harness.demo()
        let titles = h.model.rows.map(\.book.title)
        try read(h, Array(titles[0..<6]), on: noon(2031, 3, 3), basis: .recovered)
        try read(h, Array(titles[6..<12]), on: noon(2031, 4, 4), basis: .recovered)
        let stats = await stats(h)
        await stats.markUnknown(try #require(stats.crowded.first))
        #expect(stats.crowded.count == 1)
        #expect(stats.markedMessage == "6 dates marked unknown.")
    }

    @Test func theLibraryFiguresOpenTheSidebarsLists() async throws {
        let h = try await Harness.demo()
        let stats = await stats(h)
        stats.showList(.audiobooks)
        await h.model.latestReload?.value
        #expect(h.model.sidebarSelection == .audiobooks)
    }

    @Test func hoursAndPagesOpenOnlyTheirOwnBooks() async throws {
        let h = try await Harness.demo()
        try read(h, h.model.rows.map(\.book.title), on: noon(2031, 3, 3))
        let stats = await stats(h)
        stats.year = 2031
        stats.showListened()
        let listened = try #require(h.model.statisticsPick)
        #expect(listened.title == "Listened to in 2031")
        #expect(!listened.bookIds.isEmpty && listened.bookIds.count == stats.reading.hours.fromBooks)
        stats.showReadOnThePage()
        let pages = try #require(h.model.statisticsPick)
        #expect(pages.title == "Read on the page in 2031")
        #expect(pages.bookIds.count == stats.reading.pages.fromBooks)
        #expect(Set(pages.bookIds).isDisjoint(with: listened.bookIds))
    }

    @Test func cancellingAWaitingChangeNeverLeavesBooksWithNoPick() async throws {
        let h = try await Harness.demo()
        h.model.shown = (.statisticsBooks, "")
        h.model.statisticsPick = nil
        h.model.pending = .browse
        h.model.cancelPending()
        #expect(h.model.sidebarSelection == .statistics)
    }

    @Test func thePageIsReadAgainWhenTheLibraryOpensAgainWhileItIsShown() async throws {
        let h = try await Harness.demo()
        try read(h, sixTitles(h), on: noon(2031, 3, 3))
        h.model.sidebarSelection = .statistics
        await h.model.latestReload?.value
        let before = await stats(h).reading
        // As a backup put back opens the library again, on the page that was shown.
        await h.model.openLibrary()
        await h.model.latestReload?.value
        #expect(h.model.sidebarSelection == .statistics)
        #expect(h.model.statistics.isLoaded)
        #expect(h.model.statistics.reading == before)
    }

    @Test func putBackReturnsToTheYearThatWasShown() async throws {
        let h = try await Harness.demo()
        let titles = h.model.rows.map(\.book.title)
        try read(h, Array(titles[0..<6]), on: noon(2031, 3, 3), basis: .recovered)
        try read(h, [titles[6]], on: noon(2030, 5, 5))
        let stats = await stats(h)
        #expect(stats.year == 2031)
        await stats.markUnknown(try #require(stats.crowded.first))
        #expect(stats.year != 2031)
        await stats.putBack()
        #expect(stats.year == 2031)
    }

    @Test func audiobooksEbooksAndComicsAreTheSidebarsCounts() async throws {
        let h = try await Harness.demo()
        let stats = await stats(h)
        #expect(stats.library.audiobooks == h.model.sidebar.counts[.audiobooks])
        #expect(stats.library.ebooks == h.model.sidebar.counts[.ebooks])
        #expect(stats.library.comics == h.model.sidebar.comicCount)
    }

    @Test func theWordsOfThePage() {
        #expect(StatisticsText.nothingReadIn(2026) == "Nothing read in 2026.")
        #expect(StatisticsText.withNoDate(12) == "and 12 with no date")
        let day = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12))!
        #expect(StatisticsText.dayText(day, locale: Locale(identifier: "en_US")) == "December 2, 2026")
        #expect(StatisticsText.dayText(day, locale: Locale(identifier: "en_GB")) == "2 December 2026")
    }

    @Test func aDateGivenSinceMarkingIsNotCountedAsMarked() async throws {
        let h = try await Harness.demo()
        try read(h, sixTitles(h), on: noon(2026, 3, 3), basis: .recovered)
        let stats = await stats(h)
        await stats.markUnknown(try #require(stats.crowded.first))
        let ids = try #require(stats.marked?.readingIds)
        #expect(stats.markedMessage == "6 dates marked unknown.")
        try h.store().changeReading(id: ids[0], to: noon(2025, 6, 6))
        await stats.reload()
        #expect(stats.markedMessage == "5 dates marked unknown.")
        for id in ids.dropFirst() { try h.store().changeReading(id: id, to: noon(2025, 6, 6)) }
        await stats.reload()
        #expect(stats.markedMessage == nil && !stats.canPutBack)
    }
}
