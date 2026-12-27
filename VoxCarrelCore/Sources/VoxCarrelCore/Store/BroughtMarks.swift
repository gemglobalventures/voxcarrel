import Foundation
import GRDB

/// The marks a merge brought to a book from an entry that is gone.
///
/// A phone sends all the marks it has of a book as one set, which takes the place of the
/// last. What it had of the entry that went is not in the set it has of the kept book, and
/// must not be taken away with it: so the rows of such marks are noted, in the catalogue.
/// One the phone does send with the kept book's is the phone's again.
enum BroughtMarks {
    enum Table: String {
        case highlights = "highlight"
        case marks = "patronMark"

        var note: String { "brought-by-merges-" + rawValue }
    }

    static func ids(in table: Table, _ db: Database) throws -> Set<Int64> {
        guard let kept = try String.fetchOne(db, sql: "SELECT value FROM libraryNote WHERE key = ?", arguments: [table.note]) else { return [] }
        return Set(kept.split(separator: " ").compactMap { Int64($0) })
    }

    /// The marks of a book that a phone keeps, and that no earlier merge brought.
    static func new(in table: Table, ofBook id: Int64, _ db: Database) throws -> [Int64] {
        let known = try ids(in: table, db)
        return try Int64.fetchAll(
            db, sql: "SELECT id FROM \(table.rawValue) WHERE bookId = ? AND source IN (?, ?) ORDER BY id",
            arguments: [id, HighlightSource.player.rawValue, HighlightSource.gleeman.rawValue]
        ).filter { !known.contains($0) }
    }

    static func add(_ new: [Int64], to table: Table, _ db: Database) throws {
        guard !new.isEmpty else { return }
        // Those deleted since are forgotten.
        let there = try ids(in: table, db).filter {
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM \(table.rawValue) WHERE id = ?)", arguments: [$0]) == true
        }
        try write(there.union(new), to: table, db)
    }

    static func remove(_ gone: [Int64], from table: Table, _ db: Database) throws {
        guard !gone.isEmpty else { return }
        let known = try ids(in: table, db)
        let left = known.subtracting(gone)
        if left != known { try write(left, to: table, db) }
    }

    private static func write(_ ids: Set<Int64>, to table: Table, _ db: Database) throws {
        guard !ids.isEmpty else {
            try db.execute(sql: "DELETE FROM libraryNote WHERE key = ?", arguments: [table.note])
            return
        }
        try db.execute(
            sql: "INSERT INTO libraryNote (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            arguments: [table.note, ids.sorted().map(String.init).joined(separator: " ")])
    }
}
