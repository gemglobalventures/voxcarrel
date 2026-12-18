import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore

/// A book given up on: did not finish, the fourth read status.
@Suite struct DidNotFinishTests {
    typealias F = LibraryFixture
    let dayA = Date(timeIntervalSince1970: 1_700_000_000)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func add(
        _ f: F, _ title: String, series: String? = nil, number: String? = nil, status: ReadStatus = .unread
    ) throws -> Int64 {
        var metadata = BookMetadata(title: title, authors: ["Tom Clancy"])
        metadata.series = series
        metadata.seriesNumber = number
        var book = Book(metadata: metadata)
        book.readStatus = status
        return try #require(try f.store.insert(book, files: []).id)
    }

    // MARK: The status

    @Test func rankPutsDidNotFinishBesideInProgress() {
        #expect(ReadStatus.allCases.map(\.rank) == [0, 1, 2, 1])
    }

    @Test func markingAnUnreadBookLeavesItsDatesAlone() throws {
        let f = try F()
        let id = try add(f, "Gave Up")
        try f.service.setReadStatus(.didNotFinish, for: [id], on: now)
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .didNotFinish)
        #expect(book.dateStarted == nil && book.dateFinished == nil)
    }

    @Test func markingAFinishedBookKeepsItsFinish() throws {
        let f = try F()
        let id = try add(f, "Read Once")
        try f.service.setReadStatus(.finished, for: [id], on: dayA)
        try f.service.setReadStatus(.didNotFinish, for: [id], on: now)
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .didNotFinish && book.dateFinished == dayA)
    }

    @Test func markingWritesADidNotFinishLine() throws {
        let f = try F()
        let id = try add(f, "Gave Up")
        try f.service.setReadStatus(.inProgress, for: [id], on: dayA)
        try f.service.setReadStatus(.didNotFinish, for: [id], on: now)
        let last = try #require(try f.store.events(forBook: id).max { $0.at < $1.at })
        #expect(last.kind == .didNotFinish && last.at == now)
        #expect(BookEventKind.didNotFinish.rawValue == "didNotFinish")
    }

    @Test func markingTakesTheBookOutOfTheQueue() throws {
        let f = try F()
        let a = try add(f, "A"), b = try add(f, "B"), c = try add(f, "C")
        try f.service.addToUpNext([a, b, c])
        try f.service.setReadStatus(.didNotFinish, for: [b], on: now)
        #expect(try f.store.upNextIds() == [a, c])
    }

    @Test func addingAReadingFinishesADidNotFinishBook() throws {
        let f = try F()
        let id = try add(f, "Came Back To It")
        try f.service.setReadStatus(.didNotFinish, for: [id], on: dayA)
        try f.store.addReading(toBook: id, on: now, basis: .byHand)
        #expect(try f.store.book(id: id)?.readStatus == .finished)
    }

    @Test func removingAnotherReadingLeavesADidNotFinishBookAlone() throws {
        let f = try F()
        let id = try add(f, "Re-read, Given Up")
        let first = try f.store.addReading(toBook: id, on: dayA, basis: .byHand)
        try f.store.addReading(toBook: id, on: dayA.addingTimeInterval(86_400), basis: .byHand)
        try f.service.setReadStatus(.didNotFinish, for: [id], on: now)
        try f.store.removeReading(id: first.id)
        #expect(try f.store.book(id: id)?.readStatus == .didNotFinish)
    }

    // MARK: Up Next

    @Test func aDidNotFinishBookIsNotInProgressInUpNext() throws {
        let f = try F()
        let reading = try add(f, "Reading", status: .inProgress)
        _ = try add(f, "Stopped", status: .didNotFinish)
        #expect(try f.service.upNext(for: nil).inProgress.map(\.id) == [reading])
    }

    @Test func stoppingPartWayThroughASeriesSuggestsNothingNext() throws {
        let f = try F()
        _ = try add(f, "S One", series: "Saga", number: "1", status: .finished)
        _ = try add(f, "S Two", series: "Saga", number: "2", status: .didNotFinish)
        _ = try add(f, "S Three", series: "Saga", number: "3")
        #expect(try f.service.upNext(for: nil).nextInSeries.isEmpty)
    }

    @Test func aDidNotFinishBookQueuedByHandStaysQueued() throws {
        let f = try F()
        let id = try add(f, "Second Try")
        try f.service.setReadStatus(.didNotFinish, for: [id], on: now)
        try f.service.addToUpNext([id])
        #expect(try f.service.upNext(for: nil).queued.map(\.id) == [id])
    }

    // MARK: What 1.0 can read

    /// 1.0 knows three statuses and cannot read a library with any other in it. A book
    /// given up on is kept as in progress with a mark of its own beside it, so that 1.0
    /// reads it as begun and 1.1 as given up on; a library 1.1 brought "didNotFinish"
    /// into before is put that way when opened.
    @Test func aBookGivenUpOnIsKeptAsOneThatOneZeroCanRead() throws {
        let f = try F()
        let id = try add(f, "Gave Up")
        try f.service.setReadStatus(.didNotFinish, for: [id], on: now)
        let row = try f.store.dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT readStatus, gaveUp FROM book WHERE id = ?", arguments: [id])
        }
        #expect(row?["readStatus"] as String? == "inProgress")
        #expect(row?["gaveUp"] as Bool? == true)
        #expect(try f.store.book(id: id)?.readStatus == .didNotFinish)
        #expect(try f.store.books(having: nil, readStatus: .didNotFinish).map(\.id) == [id])
        #expect(try f.store.books(having: nil, readStatus: .inProgress).isEmpty)

        // 1.0 marks it finished, writing only the columns it knows: finished it is.
        try f.store.dbQueue.write { db in try db.execute(sql: "UPDATE book SET readStatus = 'finished' WHERE id = ?", arguments: [id]) }
        #expect(try f.store.book(id: id)?.readStatus == .finished)
        // Marked in progress again in 1.1, it is in progress, not given up on.
        try f.service.setReadStatus(.inProgress, for: [id], on: now)
        #expect(try f.store.book(id: id)?.readStatus == .inProgress)
        #expect(try f.store.dbQueue.read { db in try Bool.fetchOne(db, sql: "SELECT gaveUp FROM book WHERE id = ?", arguments: [id]) } == false)

        // A library opened by an earlier 1.1 build, with the status written as itself.
        try f.store.dbQueue.write { db in
            try db.execute(sql: "UPDATE book SET readStatus = 'didNotFinish', gaveUp = 0 WHERE id = ?", arguments: [id])
        }
        #expect(try f.store.book(id: id)?.readStatus == .didNotFinish)
        let again = try LibraryStore(libraryRoot: f.store.libraryRoot)
        #expect(try again.dbQueue.read { db in try String.fetchOne(db, sql: "SELECT readStatus FROM book WHERE id = ?", arguments: [id]) } == "inProgress")
        #expect(try again.book(id: id)?.readStatus == .didNotFinish)
    }

    /// 1.0 changes the status and leaves the mark alone, for it knows nothing of it: a
    /// book given up on, made unread and then begun again in 1.0, is begun in 1.1, not
    /// given up on again.
    @Test func aStatusChangedInOneZeroTakesTheMarkAway() throws {
        let f = try F()
        let id = try add(f, "Gave Up")
        try f.service.setReadStatus(.didNotFinish, for: [id], on: now)
        for status in ["unread", "inProgress"] {
            try f.store.dbQueue.write { db in
                try db.execute(sql: "UPDATE book SET readStatus = ? WHERE id = ?", arguments: [status, id])
            }
        }
        #expect(try f.store.book(id: id)?.readStatus == .inProgress)
        // Given up on again in 1.1, and changed in 1.0 by a write of all it knows that
        // leaves the status as it was: still given up on.
        try f.service.setReadStatus(.didNotFinish, for: [id], on: now)
        try f.store.dbQueue.write { db in
            try db.execute(sql: "UPDATE book SET readStatus = 'inProgress', rating = 3 WHERE id = ?", arguments: [id])
        }
        #expect(try f.store.book(id: id)?.readStatus == .didNotFinish)
    }
}

