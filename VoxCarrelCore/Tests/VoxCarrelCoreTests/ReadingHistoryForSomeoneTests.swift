import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// A reading history brought in for someone other than the owner: their readings are added
/// and nothing more, and only their own readings are looked at.
@Suite struct ReadingHistoryForSomeoneTests {
    typealias F = LibraryFixture

    /// A day as the export reader gives it: at noon, in the calendar in use.
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    private func add(_ f: F) throws -> Int64 {
        var book = Book(metadata: F.meta("Dune", "Frank Herbert"), folderPath: nil, needsAttention: false)
        book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
        return try #require(try f.store.insert(book, files: []).id)
    }

    private func amy(_ f: F) throws -> Int64 { try f.store.addPatron(named: "Amy").id }

    @discardableResult
    private func bringIn(
        _ f: F, _ items: [ReadingHistoryItem], for patronId: Int64?, apply: Bool = true
    ) throws -> ReadingHistoryReport {
        try f.service.bringInReadingHistory(items, from: .goodreads, apply: apply, for: patronId)
    }

    private func dune(_ days: [Date]? = nil) -> ReadingHistoryItem {
        ReadingHistoryItem(
            title: "Dune", authors: ["Frank Herbert"], pageCount: 320, shelf: .read,
            readOn: days ?? [day(2026, 1, 12)], rating: 5)
    }

    @Test func itAddsTheirReadingsAndLeavesTheBookAlone() throws {
        let f = try F()
        let id = try add(f)
        let amy = try amy(f)
        let before = try f.store.book(id: id)
        let report = try bringIn(f, [dune()], for: amy)
        #expect(report.matched.map(\.title) == ["Dune"])
        let readings = try f.store.readings(forBook: id)
        #expect(readings.map(\.patronId) == [amy])
        #expect(readings.map(\.list) == ["Goodreads"])
        #expect(readings.map(\.finished) == [day(2026, 1, 12)])
        #expect(try f.store.book(id: id) == before)
    }

    @Test func theOwnersReadingThatDayDoesNotStandInForTheirs() throws {
        let f = try F()
        let id = try add(f)
        let amy = try amy(f)
        let mine = try f.store.addReading(toBook: id, on: day(2026, 1, 12), basis: .byHand)
        try bringIn(f, [dune()], for: amy)
        let readings = try f.store.readings(forBook: id)
        #expect(readings.filter { $0.patronId == amy }.map(\.finished) == [day(2026, 1, 12)])
        #expect(readings.filter { $0.patronId == nil } == [mine])
    }

    @Test func aSecondRunAddsNothingForEitherPerson() throws {
        let f = try F()
        let id = try add(f)
        let amy = try amy(f)
        try bringIn(f, [dune()], for: nil)
        try bringIn(f, [dune()], for: amy)
        let readings = try f.store.readings(forBook: id)
        let book = try f.store.book(id: id)
        #expect(try bringIn(f, [dune()], for: nil).changesNothing)
        #expect(try bringIn(f, [dune()], for: amy).changesNothing)
        #expect(try f.store.readings(forBook: id) == readings)
        #expect(readings.map(\.patronId) == [nil, amy])
        #expect(try f.store.book(id: id) == book)
    }

    @Test func beingReadIsLeftOutAndListed() throws {
        let f = try F()
        let id = try add(f)
        let amy = try amy(f)
        let before = try f.store.book(id: id)
        let report = try bringIn(f, [ReadingHistoryItem(
            title: "Dune", authors: ["Frank Herbert"], shelf: .reading, started: day(2026, 2, 1))], for: amy)
        #expect(report.skipped.map(\.title) == ["Dune"])
        #expect(report.changesNothing)
        #expect(try !f.store.events(forBook: id).contains { $0.kind == .started })
        #expect(try f.store.book(id: id) == before)
    }

    @Test func wantedIsLeftOutAndListedSinceUpNextIsTheOwners() throws {
        let f = try F()
        _ = try add(f)
        let amy = try amy(f)
        let report = try bringIn(f, [ReadingHistoryItem(title: "Dune", authors: ["Frank Herbert"], shelf: .wanted)], for: amy)
        #expect(report.skipped.map(\.note) == ["Want to read: left out when bringing in for someone else"])
        #expect(report.changesNothing)
        #expect(try f.store.upNextIds().isEmpty)
    }

    @Test func didNotFinishIsLeftOutAndListedSinceItIsTheOwners() throws {
        let f = try F()
        let id = try add(f)
        let amy = try amy(f)
        let report = try bringIn(f, [ReadingHistoryItem(title: "Dune", authors: ["Frank Herbert"], shelf: .didNotFinish)], for: amy)
        #expect(report.skipped.map(\.note) == ["Did not finish: left out when bringing in for someone else"])
        #expect(report.changesNothing)
        #expect(try f.store.book(id: id)?.readStatus != .didNotFinish)
    }

    @Test func onlyTheirOwnUndatedReadingTakesTheDate() throws {
        let f = try F()
        let id = try add(f)
        let amy = try amy(f)
        let mine = try f.store.addReading(toBook: id, on: nil, basis: .byHand)
        let theirs = try f.store.addReading(toBook: id, on: nil, basis: .byHand, for: amy)
        try bringIn(f, [dune()], for: amy)
        let readings = try f.store.readings(forBook: id)
        #expect(readings.count == 2)
        #expect(readings.first { $0.id == theirs.id }?.finished == day(2026, 1, 12))
        #expect(readings.first { $0.id == theirs.id }?.patronId == amy)
        #expect(readings.first { $0.id == mine.id } == mine)
    }

    @Test func undoTakesTheirReadingsBackAndRestoresARedatedOne() throws {
        let f = try F()
        let id = try add(f)
        let amy = try amy(f)
        try f.store.addReading(toBook: id, on: day(2025, 3, 1), basis: .byHand)
        let theirs = try f.store.addReading(toBook: id, on: nil, basis: .recovered, for: amy)
        let eventsBefore = try f.store.events(forBook: id)
        let bookBefore = try f.store.book(id: id)
        try bringIn(f, [dune([day(2026, 1, 12), day(2026, 5, 2)])], for: amy)
        #expect(try f.store.readings(forBook: id).count == 3)
        #expect(try f.service.undoLast() == "Bring in reading history")
        #expect(try f.store.events(forBook: id) == eventsBefore)
        #expect(try f.store.book(id: id) == bookBefore)
        let back = try #require(try f.store.readings(forBook: id).first { $0.id == theirs.id })
        #expect(back.finished == nil && back.basis == .recovered && back.patronId == amy)
    }

    /// The owner finishes the book after an import for someone else: undoing the import
    /// takes back only that person's readings, and the owner's status and date stay.
    @Test func undoLeavesTheOwnersStatusAsItIsNow() throws {
        let f = try F()
        let id = try add(f)
        let amy = try amy(f)
        try bringIn(f, [dune()], for: amy)
        try f.service.setReadStatus(.finished, for: [id], on: day(2026, 6, 1))
        let finished = try #require(try f.store.book(id: id))
        #expect(finished.readStatus == .finished)
        #expect(try f.service.undoLast() == "Bring in reading history")
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .finished)
        #expect(book.dateFinished == finished.dateFinished)
        #expect(book.dateStarted == finished.dateStarted)
        #expect(try !f.store.readings(forBook: id).contains { $0.patronId == amy })
    }

    /// A crowded day is one person's: three readings of the owner's and three of Amy's on one
    /// day make no crowded day for either, so an export for one of them takes the place of none
    /// of their readings that day, whichever of them it is for.
    @Test(arguments: [true, false])
    func readingsOfTwoPeopleOnOneDayAreNotACrowdedDay(_ forAmy: Bool) throws {
        let f = try F()
        let amy = try amy(f)
        let crowded = day(2026, 12, 2)
        for n in 1...6 {
            var book = Book(metadata: F.meta("Book \(n)", "Ann Author"), folderPath: nil, needsAttention: false)
            book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
            let id = try #require(try f.store.insert(book, files: []).id)
            try f.store.addReading(toBook: id, on: crowded, basis: .recovered, for: n <= 3 ? nil : amy)
        }
        let before = try f.store.allReadings()
        let items = (1...6).map {
            ReadingHistoryItem(title: "Book \($0)", authors: ["Ann Author"], shelf: .read, readOn: [day(2020 + $0, 3, $0)])
        }
        try bringIn(f, items, for: forAmy ? amy : nil)
        let after = try f.store.allReadings()
        for reading in before {
            #expect(after.first { $0.id == reading.id } == reading)
        }
        #expect(after.count == before.count + 6)
    }

    @Test func aDryRunForSomeoneWritesNothing() throws {
        let f = try F()
        let id = try add(f)
        let amy = try amy(f)
        let eventsBefore = try f.store.events(forBook: id)
        let report = try bringIn(f, [dune()], for: amy, apply: false)
        #expect(report.matched.count == 1)
        #expect(try f.store.events(forBook: id) == eventsBefore)
        #expect(try f.store.lastBatch() == nil)
    }
}
