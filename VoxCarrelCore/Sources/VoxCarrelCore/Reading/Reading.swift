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
    /// Who read it; nil for the owner.
    public var patronId: Int64?

    public init(
        id: Int64, bookId: Int64, finished: Date?, basis: BookEvent.Basis, list: String? = nil, patronId: Int64? = nil
    ) {
        self.id = id
        self.bookId = bookId
        self.finished = finished
        self.basis = basis
        self.list = list
        self.patronId = patronId
    }
}

extension BookEvent {
    /// The detail key that marks a line whose date is not known; its value is "1". The line
    /// still has an `at`, which is never to be shown or counted.
    public static let dateUnknownKey = "dateUnknown"
    /// The detail key naming the list an imported date came from.
    public static let listKey = "list"
    /// The detail key naming the person a line is about, by id as decimal text; absent for the owner.
    public static let patronKey = "patron"

    public var dateIsUnknown: Bool { detail[Self.dateUnknownKey] == "1" }
    /// The person the line is about; nil for the owner, and for text that is no number.
    public var patronId: Int64? { detail[Self.patronKey].flatMap { Int64($0) } }
}

extension Reading {
    fileprivate init?(_ event: BookEvent, heldBy bookId: Int64) {
        guard event.kind == .finished, let id = event.id else { return nil }
        self.init(
            id: id, bookId: bookId, finished: event.dateIsUnknown ? nil : event.at, basis: event.basis,
            list: event.detail[BookEvent.listKey], patronId: event.patronId)
    }

    /// Oldest first; those with no known date after the rest, in the order they were written.
    /// `owner` says which book holds a line now: lines of an entry merged into another belong to the other.
    fileprivate static func ordered(_ events: [BookEvent], owner: (Int64) -> Int64) -> [Reading] {
        events.compactMap { Reading($0, heldBy: owner($0.bookId)) }.sorted {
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
        try dbQueue.read { db in
            Reading.ordered(try Self.events(forBook: bookId, in: db), owner: try Self.owners(in: db))
        }
    }

    /// Every reading of every book that is still in the library, in the same order; each
    /// is the reading of the book that holds it now, after any merge.
    public func allReadings() throws -> [Reading] {
        try dbQueue.read { db in
            let owner = try Self.owners(in: db)
            let present = Set(try Int64.fetchAll(db, sql: "SELECT id FROM book"))
            let lines = try Row.fetchAll(
                db, sql: "SELECT * FROM bookEvent WHERE kind = ? ORDER BY at, id", arguments: [BookEventKind.finished.rawValue]
            ).map(Self.event(from:)).filter { present.contains(owner($0.bookId)) }
            return Reading.ordered(lines, owner: owner)
        }
    }

    /// Adds a reading to a book. A nil date is a reading whose date is not known. A reading
    /// for someone other than the owner (`patronId`) leaves the book as it is; the owner's
    /// own id is the owner (`checkedPatronId(_:)`), and a removed or unknown person is refused.
    @discardableResult
    public func addReading(
        toBook bookId: Int64, on date: Date?, basis: BookEvent.Basis, list: String? = nil, for patronId: Int64? = nil
    ) throws -> Reading {
        try dbQueue.write { db in
            let patronId = try Self.checkedPatronId(patronId, in: db)
            guard let book = try Book.fetchOne(db, key: bookId) else { throw LibraryError.bookNotFound(bookId) }
            var detail: [String: String] = [:]
            if date == nil { detail[BookEvent.dateUnknownKey] = "1" }
            if let list { detail[BookEvent.listKey] = list }
            if let patronId { detail[BookEvent.patronKey] = String(patronId) }
            try Self.record(
                [
                    BookEvent(
                        bookId: bookId, title: book.title, authors: book.authors, kind: .finished,
                        at: date ?? Date(), basis: basis, detail: detail)
                ], in: db)
            let id = db.lastInsertedRowID
            if patronId == nil { try Self.settle(bookId: bookId, finishing: true, in: db) }
            return Reading(
                id: id, bookId: bookId, finished: date, basis: basis, list: list, patronId: patronId)
        }
    }

    /// Puts a new date on a reading, at the owner's word: it is then known, and by hand.
    public func changeReading(id: Int64, to date: Date?) throws {
        try dbQueue.write { db in
            guard var event = try Self.finishedLine(id, in: db) else { return }
            event.at = date ?? event.at
            event.basis = .byHand
            // A date the person has put there is no longer the list's.
            event.detail[BookEvent.listKey] = nil
            if date == nil {
                event.detail[BookEvent.dateUnknownKey] = "1"
            } else {
                event.detail[BookEvent.dateUnknownKey] = nil
            }
            try Self.rewrite(event, in: db)
            if event.patronId == nil { try Self.settle(bookId: try Self.owners(in: db)(event.bookId), in: db) }
        }
    }

    /// Takes a reading away. The book stays finished: the person removes a date, not the fact.
    public func removeReading(id: Int64) throws {
        try dbQueue.write { db in
            guard let event = try Self.finishedLine(id, in: db) else { return }
            try db.execute(sql: "DELETE FROM bookEvent WHERE id = ?", arguments: [id])
            if event.patronId == nil { try Self.settle(bookId: try Self.owners(in: db)(event.bookId), in: db) }
        }
    }

    /// Marks readings as having no known date, or puts the date back: `dates` gives the day
    /// to restore for a reading when `unknown` is false. A reading not in `dates` keeps the
    /// `at` it has.
    public func setDateUnknown(_ unknown: Bool, forReadings ids: [Int64], restoring dates: [Int64: Date] = [:]) throws {
        try dbQueue.write { db in
            var books: Set<Int64> = []
            let owner = try Self.owners(in: db)
            for id in ids {
                guard var event = try Self.finishedLine(id, in: db) else { continue }
                if unknown {
                    event.detail[BookEvent.dateUnknownKey] = "1"
                } else {
                    // A line given a date since it was marked (by hand, or by an import) keeps it.
                    guard event.dateIsUnknown else { continue }
                    // Without a date to put back, the stored one is not to be trusted: it stays unknown.
                    guard let date = dates[id] else { continue }
                    event.detail[BookEvent.dateUnknownKey] = nil
                    event.at = date
                }
                try Self.rewrite(event, in: db)
                if event.patronId == nil { books.insert(owner(event.bookId)) }
            }
            for bookId in books.sorted() { try Self.settle(bookId: bookId, in: db) }
        }
    }

    /// How far someone other than the owner has got with a book, from their own lines of its history.
    public func readState(ofBook bookId: Int64, for patronId: Int64) throws -> ReadStatus {
        try dbQueue.read { db in try Self.readState(ofBook: bookId, for: patronId, in: db) }
    }

    /// The same for every book they have a line for; a book not in it is unread.
    public func readStates(for patronId: Int64) throws -> [Int64: ReadStatus] {
        try dbQueue.read { db in
            let owner = try Self.owners(in: db)
            let lines = try Row.fetchAll(
                db, sql: "SELECT * FROM bookEvent WHERE kind IN (?, ?)",
                arguments: [BookEventKind.started.rawValue, BookEventKind.finished.rawValue]
            ).map(Self.event(from:)).filter { $0.patronId == patronId }
            return Dictionary(grouping: lines) { owner($0.bookId) }.mapValues(Self.readState(from:))
        }
    }

    /// Writes a started or finished line for someone other than the owner, basis `.seen`:
    /// started only while the book is unread for them, finished unless it is finished for
    /// them already. The book is left as it is. True when a line was written.
    ///
    /// A finished line is never dated before their latest start: a report from a device whose
    /// clock is behind still finishes the book for them, so later reports write nothing more.
    ///
    /// - Throws: `LibraryError.invalidDetails` for the owner's id (their lines follow the
    ///   book's status), a removed person or an id the library does not have.
    @discardableResult
    public func recordLine(_ kind: BookEventKind, ofBook bookId: Int64, for patronId: Int64, at date: Date) throws -> Bool {
        try dbQueue.write { db in
            guard let patronId = try Self.checkedPatronId(patronId, in: db) else {
                throw LibraryError.invalidDetails("The owner's reading follows the book's status")
            }
            let lines = try Self.events(forBook: bookId, in: db).filter { $0.patronId == patronId }
            let state = Self.readState(from: lines)
            switch kind {
            case .started where state == .unread, .finished where state != .finished: break
            default: return false
            }
            guard let book = try Book.fetchOne(db, key: bookId) else { throw LibraryError.bookNotFound(bookId) }
            var at = date
            if kind == .finished, let started = lines.filter({ $0.kind == .started }).map(\.at).max() {
                at = max(at, started)
            }
            try Self.record(
                [
                    BookEvent(
                        bookId: bookId, title: book.title, authors: book.authors, kind: kind, at: at, basis: .seen,
                        detail: [BookEvent.patronKey: String(patronId)])
                ], in: db)
            return true
        }
    }

    private static func readState(ofBook bookId: Int64, for patronId: Int64, in db: Database) throws -> ReadStatus {
        readState(from: try events(forBook: bookId, in: db).filter { $0.patronId == patronId })
    }

    /// One person's state from their lines of one book: unread with no started or finished
    /// line, in progress when the latest started line is later than every finished line of
    /// known date, finished otherwise. A finished line of unknown date is earlier than any start.
    private static func readState(from lines: [BookEvent]) -> ReadStatus {
        let started = lines.filter { $0.kind == .started }.map(\.at).max()
        let finished = lines.filter { $0.kind == .finished }
        guard started != nil || !finished.isEmpty else { return .unread }
        guard let started else { return .finished }
        let known = finished.filter { !$0.dateIsUnknown }.map(\.at)
        return known.allSatisfy { started > $0 } ? .inProgress : .finished
    }

    /// Which book holds the lines written under an id now: the id itself, or the book an
    /// entry was merged into, followed to the end.
    private static func owners(in db: Database) throws -> (Int64) -> Int64 {
        var into: [Int64: Int64] = [:]
        for row in try Row.fetchAll(
            db, sql: "SELECT bookId, detail FROM bookEvent WHERE kind = ?", arguments: [BookEventKind.merged.rawValue])
        {
            if let from = Self.detail(row["detail"])["from"].flatMap(Int64.init) { into[from] = row["bookId"] }
        }
        return { id in
            var id = id
            var seen: Set<Int64> = [id]
            while let next = into[id], seen.insert(next).inserted { id = next }
            return id
        }
    }

    private static func finishedLine(_ id: Int64, in db: Database) throws -> BookEvent? {
        try Row.fetchOne(
            db, sql: "SELECT * FROM bookEvent WHERE id = ? AND kind = ?", arguments: [id, BookEventKind.finished.rawValue]
        ).map(Self.event(from:))
    }

    /// Rewrites the date, basis and detail of one history line.
    private static func rewrite(_ event: BookEvent, in db: Database) throws {
        guard let id = event.id else { return }
        try rewriteLine(id: id, at: event.at, basis: event.basis.rawValue, detail: event.detail, in: db)
    }

    /// Rewrites the date, basis and detail of the finished line with this id; any other
    /// line is left as it is.
    static func rewriteLine(id: Int64, at: Date, basis: String, detail: [String: String], in db: Database) throws {
        let text = detail.isEmpty ? nil : (try? JSONEncoder().encode(detail)).map { String(decoding: $0, as: UTF8.self) }
        try db.execute(
            sql: "UPDATE bookEvent SET at = ?, basis = ?, detail = ? WHERE id = ? AND kind = ?",
            arguments: [at, basis, text, id, BookEventKind.finished.rawValue])
    }

    /// The finished line with this id, as it is now.
    func finishedLine(_ id: Int64) throws -> BookEvent? {
        try dbQueue.read { db in try Self.finishedLine(id, in: db) }
    }

    /// Makes the book agree with the owner's readings, without a history line of its own: its
    /// date is the latest known reading, and an unread book that has a reading is finished. Where
    /// the reader is with a book being read again is theirs: it stays in progress. A book
    /// that has none is left as it is, but for the date. A reading just added (`finishing`)
    /// also finishes a book given up on; other changes to readings leave that status alone.
    private static func settle(bookId: Int64, finishing: Bool = false, in db: Database) throws {
        let readings = Reading.ordered(try events(forBook: bookId, in: db), owner: { _ in bookId })
            .filter { $0.patronId == nil }
        let latest = readings.compactMap(\.finished).max()
        try Book.filter(key: bookId).updateAll(db, Column("dateFinished").set(to: latest))
        guard !readings.isEmpty, var book = try Book.fetchOne(db, key: bookId) else { return }
        let before = book
        if book.readStatus == .unread || (finishing && book.readStatus == .didNotFinish) { book.readStatus = .finished }
        if book != before { try book.update(db) }
    }
}
