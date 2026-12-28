import Foundation
import GRDB

/// A mark or bookmark of someone other than the owner, made on one of their devices. Kept
/// apart from the library's highlights, which are the owner's: nothing that shows, counts
/// or sends highlights reads these.
public struct PatronMark: Equatable, Identifiable, Sendable {
    public var id: Int64?
    public var patronId: Int64
    public var bookId: Int64
    public var source: HighlightSource
    /// What the source calls it.
    public var sourceId: String
    public var text: String
    public var note: String?
    public var location: Double?
    public var endLocation: Double?
    public var locationKind: HighlightLocationKind?
    public var madeAt: Date?
    public var tags: [String]

    public init(
        patronId: Int64, bookId: Int64, source: HighlightSource, sourceId: String, text: String, note: String? = nil,
        location: Double? = nil, endLocation: Double? = nil, locationKind: HighlightLocationKind? = nil,
        madeAt: Date? = nil, tags: [String] = []
    ) {
        self.id = nil
        self.patronId = patronId
        self.bookId = bookId
        self.source = source
        self.sourceId = sourceId
        self.text = text
        self.note = note
        self.location = location
        self.endLocation = endLocation
        self.locationKind = locationKind
        self.madeAt = madeAt
        self.tags = tags
    }
}

extension PatronMark: Codable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "patronMark"

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension LibraryService {
    /// Makes one person's marks of a book from one source exactly these, as sent. No other person's, and no highlight, is touched.
    /// A mark of theirs from the source kept on another book is moved to this one. Done
    /// again with the same list, it changes nothing.
    /// - Throws: `LibraryError.bookNotFound`; `invalidDetails` for the owner, whose marks
    ///   are the library's highlights, and for a person the library does not have.
    @discardableResult
    public func keepMarks(_ given: [IncomingHighlight], from source: HighlightSource, ofBook bookId: Int64, for patronId: Int64) throws
        -> HighlightsReport
    {
        guard try store.book(id: bookId) != nil else { throw LibraryError.bookNotFound(bookId) }
        guard let patron = try store.patron(id: patronId), !patron.isOwner else {
            throw LibraryError.invalidDetails("Marks are kept here only for someone other than the owner")
        }
        var report = HighlightsReport()
        try store.dbQueue.write { db in
            var had: [String: PatronMark] = [:]
            for mark in try PatronMark.fetchAll(
                db, sql: "SELECT * FROM patronMark WHERE patronId = ? AND bookId = ? AND source = ?",
                arguments: [patronId, bookId, source.rawValue]) {
                had[mark.sourceId] = mark
            }
            // What a merge brought is not in the phone's set, and stays.
            let brought = try BroughtMarks.ids(in: .marks, db)
            var again: [Int64] = []
            var seen = Set<String>()
            for incoming in given where !incoming.isDeleted && seen.insert(incoming.sourceId).inserted {
                var mark = PatronMark(
                    patronId: patronId, bookId: bookId, source: source, sourceId: incoming.sourceId, text: incoming.text,
                    note: incoming.note, location: incoming.location, endLocation: incoming.endLocation,
                    locationKind: incoming.locationKind, madeAt: incoming.madeAt, tags: incoming.tags)
                if let before = had.removeValue(forKey: incoming.sourceId) {
                    mark.id = before.id
                    if let id = before.id, brought.contains(id) { again.append(id) }
                    if mark == before {
                        report.unchanged += 1
                    } else {
                        try mark.update(db)
                        report.changed += 1
                    }
                } else {
                    try db.execute(
                        sql: "DELETE FROM patronMark WHERE patronId = ? AND source = ? AND sourceId = ?",
                        arguments: [patronId, source.rawValue, incoming.sourceId])
                    try mark.insert(db)
                    report.added += 1
                }
            }
            for gone in had.values {
                guard let id = gone.id, !brought.contains(id) else { continue }
                try db.execute(sql: "DELETE FROM patronMark WHERE id = ?", arguments: [id])
                report.removed += 1
            }
            try BroughtMarks.remove(again, from: .marks, db)
        }
        return report
    }

    /// One person's marks of a book, from every source, in the order of the book.
    public func marks(ofBook bookId: Int64, for patronId: Int64) throws -> [PatronMark] {
        try store.dbQueue.read { db in
            try PatronMark.fetchAll(db, sql: """
                SELECT * FROM patronMark WHERE bookId = ? AND patronId = ? AND \(HighlightSource.isKnown)
                ORDER BY location IS NULL, location, madeAt IS NULL, madeAt, id
                """, arguments: [bookId, patronId])
        }
    }

    /// Every person's marks of a book, by person and then in the order of the book.
    public func marksOfOthers(ofBook bookId: Int64) throws -> [PatronMark] {
        try store.dbQueue.read { db in
            try PatronMark.fetchAll(db, sql: """
                SELECT * FROM patronMark WHERE bookId = ? AND \(HighlightSource.isKnown)
                ORDER BY patronId, location IS NULL, location, madeAt IS NULL, madeAt, id
                """, arguments: [bookId])
        }
    }
}
