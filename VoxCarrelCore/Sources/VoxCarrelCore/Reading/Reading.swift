import Foundation
import GRDB

/// One time a book was read to the end: a "finished" line of the book's history, seen as a
/// reading. A re-read is a second one. Its date may be unknown, when the person says they
/// read the book but not when.
public struct Reading: Equatable, Identifiable, Sendable {
    /// The id of the history line.
    public var id: Int64
    public var bookId: Int64
    /// When it was finished; nil when the date is unknown.
    public var finished: Date?
    public var basis: BookEvent.Basis
    /// Where an imported date came from ("Goodreads", "StoryGraph").
    public var list: String?

    public init(id: Int64, bookId: Int64, finished: Date?, basis: BookEvent.Basis, list: String? = nil) {
        self.id = id
        self.bookId = bookId
        self.finished = finished
        self.basis = basis
        self.list = list
    }
}

extension BookEvent {
    /// The detail key that marks a line whose date is not known; its value is "1". The line
    /// still has an `at`, which is never to be shown or counted.
    public static let dateUnknownKey = "dateUnknown"
    /// The detail key naming the list an imported date came from.
    public static let listKey = "list"

    public var dateIsUnknown: Bool { detail[Self.dateUnknownKey] == "1" }
}

extension Reading {
    fileprivate init?(_ event: BookEvent) {
        guard event.kind == .finished, let id = event.id else { return nil }
        self.init(
            id: id, bookId: event.bookId, finished: event.dateIsUnknown ? nil : event.at, basis: event.basis,
            list: event.detail[BookEvent.listKey])
    }

    /// Oldest first; those with no known date after the rest, in the order they were written.
    fileprivate static func ordered(_ events: [BookEvent]) -> [Reading] {
        events.compactMap(Reading.init).sorted {
            switch ($0.finished, $1.finished) {
            case let (a?, b?): return a == b ? $0.id < $1.id : a < b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return $0.id < $1.id
            }
        }
    }
}

extension LibraryStore {
    /// The times a book was finished, oldest first, with those of unknown date last.
    public func readings(forBook bookId: Int64) throws -> [Reading] {
        Reading.ordered(try events(forBook: bookId))
    }

    /// Every reading of every book, in the same order.
    public func allReadings() throws -> [Reading] {
        Reading.ordered(try events())
    }

    /// Adds a reading to a book. A nil date is a reading whose date is not known.
    @discardableResult
    public func addReading(
        toBook bookId: Int64, on date: Date?, basis: BookEvent.Basis, list: String? = nil
    ) throws -> Reading {
        try dbQueue.write { db in
            guard let book = try Book.fetchOne(db, key: bookId) else { throw LibraryError.bookNotFound(bookId) }
            var detail: [String: String] = [:]
            if date == nil { detail[BookEvent.dateUnknownKey] = "1" }
            if let list { detail[BookEvent.listKey] = list }
            try Self.record(
                [
                    BookEvent(
                        bookId: bookId, title: book.title, authors: book.authors, kind: .finished,
                        at: date ?? Date(), basis: basis, detail: detail)
                ], in: db)
            let id = db.lastInsertedRowID
            try Self.settle(bookId: bookId, in: db)
            return Reading(
                id: id, bookId: bookId, finished: date, basis: basis, list: list)
        }
    }

    /// Puts a new date on a reading, at the owner's word: it is then known, and by hand.
    public func changeReading(id: Int64, to date: Date?) throws {
        try dbQueue.write { db in
            guard var event = try Self.finishedLine(id, in: db) else { return }
            event.at = date ?? event.at
            event.basis = .byHand
            if date == nil {
                event.detail[BookEvent.dateUnknownKey] = "1"
            } else {
                event.detail[BookEvent.dateUnknownKey] = nil
            }
            try Self.rewrite(event, in: db)
            try Self.settle(bookId: event.bookId, in: db)
        }
    }

    /// Takes a reading away. The book stays finished: the person removes a date, not the fact.
    public func removeReading(id: Int64) throws {
        try dbQueue.write { db in
            guard let event = try Self.finishedLine(id, in: db) else { return }
            try db.execute(sql: "DELETE FROM bookEvent WHERE id = ?", arguments: [id])
            try Self.settle(bookId: event.bookId, in: db)
        }
    }

    /// Marks readings as having no known date, or puts the date back: `dates` gives the day
    /// to restore for a reading when `unknown` is false. A reading not in `dates` keeps the
    /// `at` it has.
    public func setDateUnknown(_ unknown: Bool, forReadings ids: [Int64], restoring dates: [Int64: Date] = [:]) throws {
        try dbQueue.write { db in
            var books: Set<Int64> = []
            for id in ids {
                guard var event = try Self.finishedLine(id, in: db) else { continue }
                if unknown {
                    event.detail[BookEvent.dateUnknownKey] = "1"
                } else {
                    event.detail[BookEvent.dateUnknownKey] = nil
                    if let date = dates[id] { event.at = date }
                }
                try Self.rewrite(event, in: db)
                books.insert(event.bookId)
            }
            for bookId in books.sorted() { try Self.settle(bookId: bookId, in: db) }
        }
    }

    private static func finishedLine(_ id: Int64, in db: Database) throws -> BookEvent? {
        try Row.fetchOne(
            db, sql: "SELECT * FROM bookEvent WHERE id = ? AND kind = ?", arguments: [id, BookEventKind.finished.rawValue]
        ).map(Self.event(from:))
    }

    /// Rewrites the date, basis and detail of one history line.
    private static func rewrite(_ event: BookEvent, in db: Database) throws {
        let detail = event.detail.isEmpty
            ? nil : (try? JSONEncoder().encode(event.detail)).map { String(decoding: $0, as: UTF8.self) }
        try db.execute(
            sql: "UPDATE bookEvent SET at = ?, basis = ?, detail = ? WHERE id = ?",
            arguments: [event.at, event.basis.rawValue, detail, event.id])
    }

    /// Makes the book agree with its readings, without a history line of its own: its date
    /// is the latest known reading, and it is finished while it has any reading. A book that
    /// has none is left as it is, but for the date.
    private static func settle(bookId: Int64, in db: Database) throws {
        let readings = Reading.ordered(try events(forBook: bookId, in: db))
        let latest = readings.compactMap(\.finished).max()
        try Book.filter(key: bookId).updateAll(db, Column("dateFinished").set(to: latest))
        if !readings.isEmpty {
            try Book.filter(key: bookId).updateAll(db, Column("readStatus").set(to: ReadStatus.finished.rawValue))
        }
    }
}
