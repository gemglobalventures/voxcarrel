import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore

/// A reading belongs to a person, and only the owner's move a book's status and dates.
@Suite struct PatronReadingTests {
    typealias F = LibraryFixture

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    private func unreadBook(_ f: F, _ title: String = "Dune") throws -> Int64 {
        try #require(try f.store.insert(Book(metadata: BookMetadata(title: title, authors: ["Frank Herbert"])), files: []).id)
    }

    /// A finished book whose one reading, the owner's, is on `date`, rated 4.
    private func finishedBook(_ f: F, on date: Date) throws -> Int64 {
        var book = Book(metadata: BookMetadata(title: "Dune", authors: ["Frank Herbert"]))
        book.setReadStatus(.finished, on: date)
        book.rating = 4
        return try #require(try f.store.insert(book, files: []).id)
    }

    private func amy(_ f: F) throws -> Int64 { try f.store.addPatron(named: "Amy").id }

    @Test func aReadingAddedForSomeoneCarriesThem() throws {
        let f = try F()
        let id = try finishedBook(f, on: day(2026, 3, 1))
        let amy = try amy(f)
        try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand, for: amy)
        let readings = try f.store.readings(forBook: id)
        #expect(readings.last?.patronId == amy)
        #expect(readings.first?.patronId == nil)
        #expect(try f.store.allReadings().map(\.patronId) == [nil, amy])
    }

    @Test func aLineWrittenAsAnEarlierVersionWritesItIsTheOwners() throws {
        let f = try F()
        let id = try unreadBook(f)
        try f.store.dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO bookEvent (bookId, title, authors, kind, at, basis, detail, batchId)
                    VALUES (?, 'Dune', '[]', 'finished', ?, 'seen', NULL, NULL)
                    """,
                arguments: [id, day(2026, 3, 1)])
        }
        let reading = try #require(try f.store.readings(forBook: id).first)
        #expect(reading.patronId == nil)
    }

    @Test(arguments: ["add", "change", "markUnknown", "remove", "started", "finished"])
    func nothingSomeoneElseDoesChangesTheBook(_ what: String) throws {
        let f = try F()
        let amy = try amy(f)
        for id in [try unreadBook(f), try finishedBook(f, on: day(2026, 3, 1))] {
            let theirs = what == "change" || what == "markUnknown" || what == "remove"
                ? try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand, for: amy) : nil
            let before = try #require(try f.store.book(id: id))
            switch what {
            case "add": try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand, for: amy)
            case "change": try f.store.changeReading(id: try #require(theirs).id, to: day(2026, 9, 1))
            case "markUnknown": try f.store.setDateUnknown(true, forReadings: [try #require(theirs).id])
            case "remove": try f.store.removeReading(id: try #require(theirs).id)
            case "started": try f.store.recordLine(.started, ofBook: id, for: amy, at: day(2026, 6, 1))
            default: try f.store.recordLine(.finished, ofBook: id, for: amy, at: day(2026, 6, 1))
            }
            #expect(try f.store.book(id: id) == before)
        }
    }

    @Test func theOwnersDateIsTheirLatestReadingOnly() throws {
        let f = try F()
        let id = try unreadBook(f)
        try f.store.addReading(toBook: id, on: day(2026, 3, 1), basis: .byHand)
        try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand, for: try amy(f))
        #expect(try f.store.book(id: id)?.dateFinished == day(2026, 3, 1))
    }

    @Test func anUnreadBookStaysUnreadWhenSomeoneElseFinishesIt() throws {
        let f = try F()
        let id = try unreadBook(f)
        let amy = try amy(f)
        try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand, for: amy)
        #expect(try f.store.book(id: id)?.readStatus == .unread)
        #expect(try f.store.readState(ofBook: id, for: amy) == .finished)
    }

    @Test func redatingKeepsThePerson() throws {
        let f = try F()
        let id = try unreadBook(f)
        let amy = try amy(f)
        let theirs = try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .source, for: amy)
        try f.store.changeReading(id: theirs.id, to: day(2026, 7, 1))
        let changed = try #require(try f.store.readings(forBook: id).first { $0.id == theirs.id })
        #expect(changed.patronId == amy && changed.basis == .byHand && changed.finished == day(2026, 7, 1))
    }

    @Test func aPersonsStateFollowsTheirOwnLines() throws {
        let f = try F()
        let id = try unreadBook(f)
        let amy = try amy(f)
        #expect(try f.store.readState(ofBook: id, for: amy) == .unread)
        try f.store.recordLine(.started, ofBook: id, for: amy, at: day(2026, 6, 1))
        #expect(try f.store.readState(ofBook: id, for: amy) == .inProgress)
        try f.store.recordLine(.finished, ofBook: id, for: amy, at: day(2026, 6, 9))
        #expect(try f.store.readState(ofBook: id, for: amy) == .finished)
        #expect(try f.store.book(id: id)?.readStatus == .unread)
    }

    @Test func startedIsWrittenOnceAndFinishedOnce() throws {
        let f = try F()
        let id = try unreadBook(f)
        let amy = try amy(f)
        #expect(try f.store.recordLine(.started, ofBook: id, for: amy, at: day(2026, 6, 1)))
        #expect(try !f.store.recordLine(.started, ofBook: id, for: amy, at: day(2026, 6, 2)))
        #expect(try f.store.events(forBook: id).filter { $0.kind == .started }.count == 1)
        #expect(try f.store.recordLine(.finished, ofBook: id, for: amy, at: day(2026, 6, 9)))
        #expect(try !f.store.recordLine(.finished, ofBook: id, for: amy, at: day(2026, 6, 10)))
        #expect(try f.store.readings(forBook: id).count == 1)
    }

    @Test func aFinishedBookOpenedAgainStaysFinished() throws {
        let f = try F()
        let id = try unreadBook(f)
        let amy = try amy(f)
        try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand, for: amy)
        #expect(try !f.store.recordLine(.started, ofBook: id, for: amy, at: day(2026, 7, 1)))
        #expect(try !f.store.events(forBook: id).contains { $0.kind == .started })
        #expect(try f.store.readState(ofBook: id, for: amy) == .finished)
    }

    @Test func twoPeoplesStatesAreApart() throws {
        let f = try F()
        let id = try unreadBook(f)
        let amy = try amy(f)
        let ben = try f.store.addPatron(named: "Ben").id
        try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand, for: amy)
        #expect(try f.store.readStates(for: amy) == [id: .finished])
        #expect(try f.store.readStates(for: ben)[id] == nil)
        #expect(try f.store.readState(ofBook: id, for: ben) == .unread)
    }

    @Test func aMergedEntrysReadingsFollowToTheBookThatHoldsThem() throws {
        let f = try F()
        let amy = try amy(f)
        let a = try unreadBook(f, "Dune Ebook")
        let b = try unreadBook(f)
        try f.store.addReading(toBook: a, on: day(2026, 6, 1), basis: .byHand, for: amy)
        try f.store.deleteBook(id: a)
        try f.store.recordEvents([
            BookEvent(bookId: b, title: "Dune", kind: .merged, at: Date(), detail: ["from": String(a)])
        ])
        #expect(try f.store.readState(ofBook: b, for: amy) == .finished)
        #expect(try f.store.readStates(for: amy) == [b: .finished])
    }

    /// A finish reported with a day before their start (a device whose clock is behind)
    /// still finishes the book for them, so a later report writes nothing more.
    @Test func aFinishDatedBeforeTheStartStillFinishes() throws {
        let f = try F()
        let id = try unreadBook(f)
        let amy = try amy(f)
        try f.store.recordLine(.started, ofBook: id, for: amy, at: day(2026, 6, 10))
        #expect(try f.store.recordLine(.finished, ofBook: id, for: amy, at: day(2026, 6, 1)))
        #expect(try f.store.readState(ofBook: id, for: amy) == .finished)
        #expect(try !f.store.recordLine(.finished, ofBook: id, for: amy, at: day(2026, 6, 2)))
        #expect(try f.store.readings(forBook: id).count == 1)
    }

    /// The owner's own id is the owner: a reading added under it is theirs, as one with no person.
    @Test func theOwnersIdIsTheOwner() throws {
        let f = try F()
        let id = try unreadBook(f)
        let owner = try #require(try f.store.patrons().first { $0.isOwner }).id
        let reading = try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand, for: owner)
        #expect(reading.patronId == nil)
        #expect(try f.store.readings(forBook: id).map(\.patronId) == [nil])
        #expect(try f.store.book(id: id)?.readStatus == .finished)
        #expect(try f.store.checkedPatronId(owner) == nil)
        #expect(try f.store.checkedPatronId(nil) == nil)
    }

    /// A removed person's readings are kept and read, but nothing new is written for them,
    /// nor for an id the library does not have.
    @Test(arguments: [true, false])
    func noNewReadingForARemovedOrUnknownPerson(_ removed: Bool) throws {
        let f = try F()
        let id = try unreadBook(f)
        let amy = try amy(f)
        let kept = try f.store.addReading(toBook: id, on: day(2026, 6, 1), basis: .byHand, for: amy)
        let who: Int64
        if removed {
            try f.store.removePatron(id: amy)
            who = amy
        } else {
            who = amy + 100
        }
        let events = try f.store.events(forBook: id)
        #expect(throws: LibraryError.self) { try f.store.checkedPatronId(who) }
        #expect(throws: LibraryError.self) {
            try f.store.addReading(toBook: id, on: day(2026, 7, 1), basis: .byHand, for: who)
        }
        #expect(throws: LibraryError.self) { try f.store.recordLine(.started, ofBook: id, for: who, at: day(2026, 7, 1)) }
        #expect(throws: LibraryError.self) { try f.store.recordLine(.finished, ofBook: id, for: who, at: day(2026, 7, 1)) }
        #expect(throws: LibraryError.self) {
            try f.service.bringInReadingHistory(
                [ReadingHistoryItem(title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2026, 8, 1)])],
                from: .goodreads, apply: true, for: who)
        }
        #expect(try f.store.events(forBook: id) == events)
        #expect(try f.store.readings(forBook: id) == [kept])
    }

    /// The owner's lines are the book's status: they are not written as someone else's.
    @Test func noLineIsRecordedForTheOwnerAsSomeoneElse() throws {
        let f = try F()
        let id = try unreadBook(f)
        let owner = try #require(try f.store.patrons().first { $0.isOwner }).id
        let events = try f.store.events(forBook: id)
        #expect(throws: LibraryError.self) { try f.store.recordLine(.finished, ofBook: id, for: owner, at: day(2026, 7, 1)) }
        #expect(try f.store.events(forBook: id) == events)
    }
}
