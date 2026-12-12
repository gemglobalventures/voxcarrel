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
}
