import Foundation
import Testing
@testable import VoxCarrelCore

/// The times a book was finished are read from, and written to, its history.
@Suite struct ReadingTests {
    typealias F = LibraryFixture

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    /// A finished book, with no files, whose one reading is on `date`.
    private func finishedBook(_ f: F, on date: Date) throws -> Int64 {
        var book = Book(metadata: BookMetadata(title: "Dune", authors: ["Frank Herbert"]))
        book.setReadStatus(.finished, on: date)
        return try #require(try f.store.insert(book, files: []).id)
    }

    private func finishedLines(_ f: F, _ id: Int64) throws -> Int {
        try f.store.events(forBook: id).filter { $0.kind == .finished }.count
    }

    @Test func aFinishedBookHasOneReading() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        let readings = try f.store.readings(forBook: id)
        #expect(readings.count == 1)
        #expect(readings.first?.finished == day(2026, 3, 1))
    }

    @Test func addingASecondReadingIsAReRead() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand)
        #expect(try f.store.readings(forBook: id).count == 2)
        #expect(try f.store.book(id: id)?.dateFinished == day(2026, 6, 1))
    }

    @Test func anUnknownDateIsKeptButHasNoDate() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        let added = try f.store.addReading(toBook: id, on: nil, basis: .source, list: "Goodreads")
        #expect(added.finished == nil && added.list == "Goodreads")
        let readings = try f.store.readings(forBook: id)
        #expect(readings.last?.finished == nil)
        let line = try #require(try f.store.events(forBook: id).first { $0.id == added.id })
        #expect(line.detail["dateUnknown"] == "1" && line.dateIsUnknown)
    }

    @Test func unknownDatesDoNotMoveTheBooksDate() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        try f.store.addReading(toBook: id, on: nil, basis: .source)
        #expect(try f.store.book(id: id)?.dateFinished == day(2026, 3, 1))
    }

    @Test func changingAReadingMakesItByHand() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        let reading = try #require(try f.store.readings(forBook: id).first)
        try f.store.changeReading(id: reading.id, to: day(2025, 12, 31))
        let changed = try #require(try f.store.readings(forBook: id).first)
        #expect(changed.basis == .byHand && changed.finished == day(2025, 12, 31))
        #expect(try f.store.book(id: id)?.dateFinished == day(2025, 12, 31))
    }

    @Test func removingTheOnlyReadingLeavesTheBookFinishedWithNoDate() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        let reading = try #require(try f.store.readings(forBook: id).first)
        try f.store.removeReading(id: reading.id)
        #expect(try f.store.readings(forBook: id).isEmpty)
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .finished && book.dateFinished == nil)
    }

    @Test func markingUnknownAndPuttingBack() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        let reading = try #require(try f.store.readings(forBook: id).first)
        try f.store.setDateUnknown(true, forReadings: [reading.id])
        #expect(try f.store.readings(forBook: id).first?.finished == nil)
        #expect(try f.store.book(id: id)?.dateFinished == nil)
        try f.store.setDateUnknown(false, forReadings: [reading.id], restoring: [reading.id: day(2026, 3, 1)])
        #expect(try f.store.readings(forBook: id).first?.finished == day(2026, 3, 1))
        #expect(try f.store.book(id: id)?.dateFinished == day(2026, 3, 1))
    }

    @Test func theseAddNoExtraHistoryLines() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        func agree() throws {
            #expect(try finishedLines(f, id) == (try f.store.readings(forBook: id).count))
        }
        try agree()
        let added = try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand)
        try agree()
        try f.store.changeReading(id: added.id, to: day(2026, 7, 1))
        try agree()
        try f.store.setDateUnknown(true, forReadings: [added.id])
        try agree()
        try f.store.removeReading(id: added.id)
        try agree()
        #expect(try finishedLines(f, id) == 1)
    }

    @Test func aDateChangedByHandNoLongerNamesTheList() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        let imported = try f.store.addReading(toBook: id, on: day(2026, 4, 1), basis: .source, list: "Goodreads")
        try f.store.changeReading(id: imported.id, to: day(2026, 4, 2))
        let changed = try #require(try f.store.readings(forBook: id).first { $0.id == imported.id })
        #expect(changed.list == nil && changed.basis == .byHand)
    }

    @Test func aRecoveredDateIsKnown() throws {
        let f = try F()
        var book = Book(metadata: BookMetadata(title: "Dune", authors: ["Frank Herbert"]))
        book.setReadStatus(.unread)
        let id = try #require(try f.store.insert(book, files: []).id)
        try f.store.recordEvents([
            BookEvent(bookId: id, title: "Dune", kind: .finished, at: day(2024, 5, 5), basis: .recovered)
        ])
        #expect(try f.store.readings(forBook: id).first?.finished == day(2024, 5, 5))
    }

    /// Two books, the second merged into the first as the history records it; the second's
    /// reading is then held by the first.
    private func merged(_ f: F) throws -> (keeper: Int64, gone: Int64) {
        let keeper = try finishedBook(f, on: day(2026, 3, 1))
        let gone = try finishedBook(f, on: day(2026, 8, 1))
        try f.store.deleteBook(id: gone)
        try f.store.recordEvents([
            BookEvent(bookId: keeper, title: "Dune", kind: .merged, at: Date(), detail: ["from": String(gone)])
        ])
        return (keeper, gone)
    }

    @Test func aReadingFromAMergedEntryReportsTheSurvivingBook() throws {
        let f = try F()
        let (keeper, _) = try merged(f)
        let readings = try f.store.readings(forBook: keeper)
        #expect(readings.count == 2 && readings.allSatisfy { $0.bookId == keeper })
        #expect(try f.store.allReadings().allSatisfy { $0.bookId == keeper })
        #expect(try f.store.allReadings().count == 2)
    }

    @Test func changingOrRemovingAMergedReadingSettlesTheSurvivingBook() throws {
        let f = try F()
        let (keeper, _) = try merged(f)
        let later = try #require(try f.store.readings(forBook: keeper).last)
        #expect(later.finished == day(2026, 8, 1))
        try f.store.changeReading(id: later.id, to: day(2026, 9, 9))
        #expect(try f.store.book(id: keeper)?.dateFinished == day(2026, 9, 9))
        try f.store.removeReading(id: later.id)
        #expect(try f.store.book(id: keeper)?.dateFinished == day(2026, 3, 1))
        let first = try #require(try f.store.readings(forBook: keeper).first)
        try f.store.setDateUnknown(true, forReadings: [first.id])
        #expect(try f.store.book(id: keeper)?.dateFinished == nil)
    }

    @Test func allReadingsOmitsADeletedBooksReadings() throws {
        let f = try F()
        let kept = try finishedBook(f, on: day(2026, 3, 1))
        let gone = try finishedBook(f, on: day(2026, 4, 1))
        try f.store.deleteBook(id: gone)
        #expect(try f.store.allReadings().map(\.bookId) == [kept])
    }

    @Test func anUnknownDateStaysUnknownWithoutADateToRestore() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        let added = try f.store.addReading(toBook: id, on: nil, basis: .source)
        try f.store.setDateUnknown(false, forReadings: [added.id])
        #expect(try f.store.readings(forBook: id).last?.finished == nil)
    }

    @Test func addingAReadingToAnUnreadBookFinishesIt() throws {
        let f = try F()
        let id = try #require(try f.store.insert(Book(metadata: BookMetadata(title: "Dune", authors: ["F"])), files: []).id)
        try f.store.addReading(toBook: id, on: day(2026, 3, 1), basis: .byHand)
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .finished && book.dateFinished == day(2026, 3, 1))
    }

    @Test func aBookBeingReadAgainStaysInProgressWhenAReadingChanges() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        try f.store.setReadStatus(.inProgress, for: [id], on: day(2026, 4, 1))
        let reading = try #require(try f.store.readings(forBook: id).first)
        try f.store.changeReading(id: reading.id, to: day(2026, 2, 1))
        #expect(try f.store.book(id: id)?.readStatus == .inProgress)
        try f.store.setDateUnknown(true, forReadings: [reading.id])
        #expect(try f.store.book(id: id)?.readStatus == .inProgress)
        try f.store.addReading(toBook: id, on: day(2026, 5, 1), basis: .byHand)
        #expect(try f.store.book(id: id)?.readStatus == .inProgress)
        try f.store.removeReading(id: reading.id)
        #expect(try f.store.book(id: id)?.readStatus == .inProgress)
    }

    private func wishedBook(_ f: F) throws -> Int64 {
        var book = Book(metadata: BookMetadata(title: "Kim", authors: ["Rudyard Kipling"]))
        book.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: "Goodreads", holding: .wished)]
        return try #require(try f.store.insert(book, files: []).id)
    }

    @Test func aWishedBookGivenAReadingIsReadNotOwned() throws {
        let f = try F()
        let id = try wishedBook(f)
        try f.store.addReading(toBook: id, on: day(2026, 3, 1), basis: .byHand)
        let book = try #require(try f.store.book(id: id))
        #expect(book.notOwned == .readNotOwned)
        #expect(book.externalCopies.first?.itemId == Holding.readNotOwnedMark)
        #expect(book.readStatus == .finished)
    }

    @Test func aWishedBookMarkedReadOrBeingReadIsReadNotOwned() throws {
        let f = try F()
        let finished = try wishedBook(f), reading = try wishedBook(f), unread = try wishedBook(f)
        try f.store.setReadStatus(.finished, for: [finished], on: day(2026, 3, 1))
        try f.store.setReadStatus(.inProgress, for: [reading], on: day(2026, 3, 1))
        try f.store.setReadStatus(.unread, for: [unread], on: day(2026, 3, 1))
        #expect(try f.store.book(id: finished)?.notOwned == .readNotOwned)
        #expect(try f.store.book(id: reading)?.notOwned == .readNotOwned)
        #expect(try f.store.book(id: unread)?.notOwned == .wished)
    }
}
