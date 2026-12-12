import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// A reading history brought in from Goodreads or StoryGraph: matched, filled, added, and
/// taken back whole by one undo.
@Suite struct ReadingHistoryImportTests {
    typealias F = LibraryFixture

    /// A day as the export reader gives it: at noon, in the calendar in use.
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    /// Reads as the lists a person sees do: without the books that are not owned.
    private func shown<T>(_ body: () throws -> T) rethrows -> T {
        try BookScope.$withNotOwned.withValue(false, operation: body)
    }

    @discardableResult
    private func add(_ f: F, _ title: String, _ author: String, change: (inout Book) -> Void = { _ in }) throws -> Int64 {
        var book = Book(metadata: F.meta(title, author), folderPath: nil, needsAttention: false)
        book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
        change(&book)
        return try #require(try f.store.insert(book, files: []).id)
    }

    private func bringIn(_ f: F, _ items: [ReadingHistoryItem], apply: Bool = true) throws -> ReadingHistoryReport {
        try f.service.bringInReadingHistory(items, from: .goodreads, apply: apply)
    }

    private func dune(rating: Int = 5) -> ReadingHistoryItem {
        ReadingHistoryItem(
            title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2026, 1, 12)], rating: rating)
    }

    private func finishedLines(_ f: F, _ id: Int64) throws -> [BookEvent] {
        try f.store.events(forBook: id).filter { $0.kind == .finished }
    }

    @Test func aDryRunWritesNothing() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        let eventsBefore = try f.store.events(forBook: id)
        let report = try bringIn(f, [dune(), ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .read)], apply: false)
        #expect(report.matched.map(\.title) == ["Dune"])
        #expect(report.newRead.map(\.title) == ["Kim"])
        #expect(try f.store.books().count == 1)
        #expect(try f.store.book(id: id)?.rating == 0)
        #expect(try f.store.events(forBook: id) == eventsBefore)
        #expect(try f.store.lastBatch() == nil)
    }

    @Test func aMatchedBookGainsItsReadingAndRating() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        try bringIn(f, [dune()])
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .finished)
        #expect(book.dateFinished == day(2026, 1, 12))
        #expect(book.rating == 5)
        let readings = try f.store.readings(forBook: id)
        #expect(readings.count == 1)
        #expect(readings.first?.basis == .source)
        #expect(readings.first?.list == "Goodreads")
    }

    @Test func aRatingAlreadySetIsKept() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert") { $0.rating = 3 }
        try bringIn(f, [dune(rating: 5)])
        #expect(try f.store.book(id: id)?.rating == 3)
    }

    @Test func aKnownDateAlreadySetIsKept() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        let mine = try f.store.addReading(toBook: id, on: day(2026, 1, 10), basis: .byHand)
        try bringIn(f, [dune()])
        let readings = try f.store.readings(forBook: id)
        #expect(readings.count == 2)
        #expect(readings.first == mine)
        #expect(readings.last?.finished == day(2026, 1, 12))
    }

    @Test func exactlyOneLinePerReading() throws {
        let f = try F()
        try bringIn(f, [dune()])
        let id = try #require(try f.store.books().first?.id)
        let lines = try finishedLines(f, id)
        #expect(lines.count == 1)
        #expect(lines.first?.basis == .source)
    }

    @Test func anUnownedReadBookComesInWithoutFiles() throws {
        let f = try F()
        try bringIn(f, [dune()])
        let book = try #require(try f.store.books().first)
        #expect(book.notOwned == .readNotOwned)
        #expect(try f.store.files(bookId: #require(book.id)).isEmpty)
        #expect(try shown { try f.store.books() }.isEmpty)
    }

    @Test func aWantedRowIsAWishedBook() throws {
        let f = try F()
        let report = try bringIn(f, [ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .wanted)])
        #expect(report.newWished.map(\.title) == ["Kim"])
        let book = try #require(try f.store.books().first)
        #expect(book.notOwned == .wished)
        #expect(try f.store.readings(forBook: #require(book.id)).isEmpty)
    }

    @Test func readThreeTimesOneDate() throws {
        let f = try F()
        try bringIn(f, [ReadingHistoryItem(
            title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2026, 1, 12)], timesRead: 3)])
        let id = try #require(try f.store.books().first?.id)
        let readings = try f.store.readings(forBook: id)
        #expect(readings.count == 3)
        #expect(readings.filter { $0.finished == nil }.count == 2)
    }

    @Test func didNotFinishIsSkipped() throws {
        let f = try F()
        let report = try bringIn(f, [ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .didNotFinish)])
        #expect(report.skipped.map(\.title) == ["Kim"])
        #expect(try f.store.books().isEmpty)
    }

    @Test func bringingItInTwiceAddsNothing() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        let items = [
            dune(),
            ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .read, timesRead: 2),
            ReadingHistoryItem(title: "Emma", authors: ["Jane Austen"], shelf: .wanted),
            ReadingHistoryItem(title: "Ulysses", authors: ["James Joyce"], shelf: .reading),
        ]
        let first = try bringIn(f, items)
        #expect(!first.changesNothing)
        let books = try f.store.books().count
        let readings = try f.store.allReadings().count
        let second = try bringIn(f, items)
        #expect(second.changesNothing)
        #expect(second.nothingNew == items.count)
        #expect(try f.store.books().count == books)
        #expect(try f.store.allReadings().count == readings)
        #expect(try f.store.readings(forBook: id).count == 1)
    }

    @Test func aTitleThatFitsTwoBooksIsLeft() throws {
        let f = try F()
        let one = try add(f, "Kim", "Rudyard Kipling")
        let two = try add(f, "Kim", "Rudyard Kipling") { $0.externalCopies = [ExternalCopy(kind: .audible, form: .audio)] }
        let before = try [f.store.book(id: one), f.store.book(id: two)]
        let report = try bringIn(f, [ReadingHistoryItem(
            title: "Kim", authors: ["Rudyard Kipling"], shelf: .read, readOn: [day(2026, 1, 12)], rating: 4)])
        #expect(report.notMatched.map(\.title) == ["Kim"])
        #expect(report.matched.isEmpty && report.newRead.isEmpty)
        #expect(try [f.store.book(id: one), f.store.book(id: two)] == before)
        #expect(try f.store.allReadings().isEmpty)
        #expect(try f.store.books().count == 2)
    }

    @Test func undoTakesAllOfItBack() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        let eventsBefore = try f.store.events(forBook: id)
        try bringIn(f, [
            dune(),
            ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .read, readOn: [day(2025, 5, 1)]),
            ReadingHistoryItem(title: "Emma", authors: ["Jane Austen"], shelf: .wanted),
        ])
        #expect(try f.service.undoLabel() == "Bring in reading history")
        #expect(try f.service.undoLast() == "Bring in reading history")
        #expect(try f.store.books().map(\.id) == [id])
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .unread)
        #expect(book.dateFinished == nil && book.dateStarted == nil)
        #expect(book.rating == 0)
        #expect(try f.store.readings(forBook: id).isEmpty)
        #expect(try f.store.events(forBook: id) == eventsBefore)
        #expect(try f.store.allReadings().isEmpty)
    }

    @Test func undoOfAnotherOperationStillLeavesReadingAlone() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("Dune", "Frank Herbert"))], F.meta("Dune", "Frank Herbert"))
        let result = try f.service.importItems([
            ImportItem(
                candidate: f.candidate([try f.makeEPUB("b.epub")], F.meta("Dune", "Frank Herbert")),
                target: .existing(bookId: id))
        ])
        _ = try f.importedId(try #require(result.outcomes.first))
        #expect(try f.snapshot().restoresReading == false)
        var book = try #require(try f.store.book(id: id))
        book.setReadStatus(.finished, on: day(2026, 1, 12))
        try f.store.update(book)
        try f.service.undoLast()
        let after = try #require(try f.store.book(id: id))
        #expect(after.readStatus == .finished)
        #expect(after.dateFinished == day(2026, 1, 12))
    }

    @Test func filesArrivingLaterKeepTheHistory() throws {
        let f = try F()
        try bringIn(f, [dune(rating: 5)])
        let id = try #require(try f.store.books().first?.id)
        let candidate = f.candidate([try f.makeM4B("dune.m4b", tags: F.meta("Dune", "Frank Herbert"))], F.meta("Dune", "Frank Herbert"))
        // The book import's review offers the book that is already there, as for one held elsewhere.
        let match = try #require(try f.service.existingMatch(for: candidate))
        #expect(match.id == id)
        let result = try f.service.importItems([ImportItem(candidate: candidate, target: .existing(bookId: id))])
        _ = try f.importedId(try #require(result.outcomes.first))
        #expect(try f.store.books().count == 1)
        let book = try #require(try f.store.book(id: id))
        #expect(book.notOwned == nil)
        #expect(book.externalCopies.isEmpty)
        #expect(book.rating == 5)
        #expect(book.readStatus == .finished)
        #expect(try f.store.readings(forBook: id).map(\.finished) == [day(2026, 1, 12)])
        #expect(try shown { try f.store.books() }.map(\.id) == [id])
    }

    @Test func aWishedBookThatIsReadIsReadNotOwnedAndUndoWishesItAgain() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert") {
            $0.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: "StoryGraph", holding: .wished)]
        }
        try bringIn(f, [dune()])
        #expect(try f.store.book(id: id)?.notOwned == .readNotOwned)
        #expect(try f.store.readings(forBook: id).count == 1)
        try f.service.undoLast()
        let book = try #require(try f.store.book(id: id))
        #expect(book.notOwned == .wished)
        #expect(book.readStatus == .unread)
        #expect(try f.store.readings(forBook: id).isEmpty)
    }

    @Test func aBookBeingReadStaysBeingRead() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert") { $0.setReadStatus(.inProgress, on: day(2026, 2, 1)) }
        try bringIn(f, [ReadingHistoryItem(
            title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2025, 6, 1)])])
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .inProgress)
        #expect(book.dateStarted == day(2026, 2, 1))
        #expect(book.dateFinished == day(2025, 6, 1))
        #expect(try f.store.readings(forBook: id).map(\.finished) == [day(2025, 6, 1)])
    }

    @Test func aFinishedBookKeepsItsLatestDate() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert") { $0.setReadStatus(.finished, on: day(2026, 3, 1)) }
        try bringIn(f, [
            ReadingHistoryItem(title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2025, 1, 5)]),
            ReadingHistoryItem(title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2026, 6, 1)]),
        ])
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .finished)
        #expect(book.dateFinished == day(2026, 6, 1))
        #expect(try f.store.readings(forBook: id).map(\.finished) == [day(2025, 1, 5), day(2026, 3, 1), day(2026, 6, 1)])
    }

    @Test func theSameNewTitleTwiceIsOneBook() throws {
        let f = try F()
        let report = try bringIn(f, [
            ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .read, readOn: [day(2025, 1, 5)]),
            ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .read, readOn: [day(2026, 6, 1)]),
        ])
        #expect(report.newRead.map(\.title) == ["Kim"])
        let books = try f.store.books()
        #expect(books.count == 1)
        #expect(try f.store.readings(forBook: #require(books.first?.id)).count == 2)
    }

    @Test func aLooseMatchIsLeft() throws {
        let f = try F()
        let id = try add(f, "Kim", "Rudyard Kipling")
        let before = try f.store.book(id: id)
        let report = try bringIn(f, [ReadingHistoryItem(
            title: "Kim: A Novel of India", authors: ["Rudyard Kipling"], shelf: .read, readOn: [day(2026, 1, 12)])])
        #expect(report.notMatched.map(\.title) == ["Kim: A Novel of India"])
        #expect(report.newRead.isEmpty && report.matched.isEmpty)
        #expect(try f.store.book(id: id) == before)
        #expect(try f.store.books().count == 1)
    }

    @Test func aMatchedBooksFilesKeepTheirIds() throws {
        let f = try F()
        let id = try f.importNew(
            [try f.makeMP3Parts(folder: "dune", tags: F.meta("Dune", "Frank Herbert"))].flatMap { $0 },
            F.meta("Dune", "Frank Herbert"))
        let ids = try f.store.files(bookId: id).map(\.id)
        #expect(ids.count == 2)
        try bringIn(f, [dune()])
        #expect(try f.store.book(id: id)?.rating == 5)
        #expect(try f.store.files(bookId: id).map(\.id) == ids)
        try f.service.undoLast()
        #expect(try f.store.book(id: id)?.rating == 0)
        #expect(try f.store.files(bookId: id).map(\.id) == ids)
    }
}
