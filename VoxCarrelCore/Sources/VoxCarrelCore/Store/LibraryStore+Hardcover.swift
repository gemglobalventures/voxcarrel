import Foundation
import GRDB

/// A book's tie to the owner's Hardcover library, kept in the catalogue so that every
/// Mac the library is opened on sees the same: whether the book is kept in step there,
/// which book and entry it is there, and how it stood on both sides when the two were
/// last put in step. The sign-in itself is never kept here.
public struct HardcoverTie: Codable, Equatable, Sendable {
    public var bookId: Int64
    /// The owner has asked for this book to be kept in step.
    public var tracked: Bool
    public var hardcoverBookId: Int?
    /// The entry of the owner's library there, once the book is in it.
    public var userBookId: Int?
    public var editionId: Int?
    /// How both sides stood when last in step; nil until they have been.
    public var before: HardcoverPlan.Before?
    public var syncedAt: Date?

    public init(
        bookId: Int64, tracked: Bool = false, hardcoverBookId: Int? = nil, userBookId: Int? = nil, editionId: Int? = nil,
        before: HardcoverPlan.Before? = nil, syncedAt: Date? = nil
    ) {
        self.bookId = bookId
        self.tracked = tracked
        self.hardcoverBookId = hardcoverBookId
        self.userBookId = userBookId
        self.editionId = editionId
        self.before = before
        self.syncedAt = syncedAt
    }
}

extension LibraryStore {
    private static func link(from row: Row) -> HardcoverTie {
        var before: HardcoverPlan.Before?
        if let here = (row["hereStatus"] as String?).flatMap(ReadStatus.init(rawValue:)) {
            before = HardcoverPlan.Before(
                here: here, hereRating: row["hereRating"] ?? 0,
                there: (row["thereStatus"] as Int?).flatMap(HardcoverStatus.init(rawValue:)), thereRating: row["thereRating"])
        }
        return HardcoverTie(
            bookId: row["bookId"], tracked: row["tracked"], hardcoverBookId: row["hardcoverBookId"],
            userBookId: row["userBookId"], editionId: row["editionId"], before: before, syncedAt: row["syncedAt"])
    }

    /// Every book's tie to Hardcover, by the book's id. A book with none is not there.
    public func hardcoverTies() throws -> [Int64: HardcoverTie] {
        try dbQueue.read { db in
            var found: [Int64: HardcoverTie] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT * FROM hardcoverLink") {
                let link = Self.link(from: row)
                found[link.bookId] = link
            }
            return found
        }
    }

    static func hardcoverTie(ofBook bookId: Int64, in db: Database) throws -> HardcoverTie? {
        try Row.fetchOne(db, sql: "SELECT * FROM hardcoverLink WHERE bookId = ?", arguments: [bookId]).map(link(from:))
    }

    /// Keeps a book's tie, in place of any it had. A book that is not in the library has none kept.
    public func saveHardcoverTie(_ link: HardcoverTie) throws {
        try dbQueue.write { db in try Self.saveHardcoverTie(link, in: db) }
    }

    static func saveHardcoverTie(_ link: HardcoverTie, in db: Database) throws {
        guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM book WHERE id = ?)", arguments: [link.bookId]) == true
        else { return }
        try db.execute(
            sql: """
                INSERT INTO hardcoverLink
                    (bookId, tracked, hardcoverBookId, userBookId, editionId, hereStatus, hereRating, thereStatus, thereRating, syncedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(bookId) DO UPDATE SET tracked = excluded.tracked, hardcoverBookId = excluded.hardcoverBookId,
                    userBookId = excluded.userBookId, editionId = excluded.editionId, hereStatus = excluded.hereStatus,
                    hereRating = excluded.hereRating, thereStatus = excluded.thereStatus, thereRating = excluded.thereRating,
                    syncedAt = excluded.syncedAt
                """,
            arguments: [
                link.bookId, link.tracked, link.hardcoverBookId, link.userBookId, link.editionId, link.before?.here.rawValue,
                link.before?.hereRating, link.before?.there?.rawValue, link.before?.thereRating, link.syncedAt,
            ])
    }

    /// Says for these books whether they are to be kept in step with Hardcover. What
    /// else is known of their ties is left as it is.
    public func setHardcoverTracked(_ tracked: Bool, bookIds: [Int64]) throws {
        try dbQueue.write { db in
            for id in bookIds {
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM book WHERE id = ?)", arguments: [id]) == true
                else { continue }
                try db.execute(
                    sql: """
                        INSERT INTO hardcoverLink (bookId, tracked) VALUES (?, ?)
                        ON CONFLICT(bookId) DO UPDATE SET tracked = excluded.tracked
                        """,
                    arguments: [id, tracked])
            }
        }
    }

    /// Forgets which entries the books are on Hardcover and how they last stood there,
    /// as when another account is connected: the owner's choice of which books to keep
    /// in step is left.
    public func forgetHardcoverEntries() throws {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    UPDATE hardcoverLink SET hardcoverBookId = NULL, userBookId = NULL, editionId = NULL, hereStatus = NULL,
                        hereRating = NULL, thereStatus = NULL, thereRating = NULL, syncedAt = NULL
                    """)
            try db.execute(sql: "DELETE FROM hardcoverLink WHERE tracked = 0")
        }
    }
}
