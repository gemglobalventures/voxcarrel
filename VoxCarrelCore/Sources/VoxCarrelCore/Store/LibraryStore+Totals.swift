import Foundation
import GRDB

extension LibraryStore {
    /// The length of all the audio the library has, in seconds: the sum of what each
    /// book states. Books with no stated length count for nothing.
    public func totalAudioSeconds() throws -> Double {
        let scope = BookScope.sql
        return try dbQueue.read { db in
            try Double.fetchOne(db, sql: "SELECT COALESCE(SUM(durationSeconds), 0) FROM book WHERE 1\(scope)") ?? 0
        }
    }

    /// The fingerprints files had when they came into the library, each with the book
    /// that has the file.
    public func arrivedPrints() throws -> [String: Int64] {
        try dbQueue.read { db in
            var found: [String: Int64] = [:]
            let rows = try Row.fetchAll(
                db, sql: "SELECT arrivedPrint, bookId FROM bookFile WHERE arrivedPrint IS NOT NULL AND bookId IS NOT NULL")
            for row in rows {
                if let print: String = row["arrivedPrint"], let book: Int64 = row["bookId"] { found[print] = book }
            }
            return found
        }
    }

    /// Every print the library's files are known by (`BookFile.allPrints`): their content
    /// prints, and the earlier ones kept when a file was mended. Files that are no
    /// book's, and prints that could not be worked out, are left aside. One query, and
    /// no row is decoded whole.
    public func contentPrints() throws -> Set<String> {
        try dbQueue.read { db in
            Set(try String.fetchAll(
                db, sql: """
                    SELECT contentPrint FROM bookFile
                    WHERE contentPrint IS NOT NULL AND contentPrint <> '' AND bookId IS NOT NULL
                    UNION
                    SELECT earlier.value FROM bookFile,
                        json_each(CASE WHEN json_valid(bookFile.earlierPrints) THEN bookFile.earlierPrints ELSE '[]' END) AS earlier
                    WHERE bookFile.bookId IS NOT NULL AND earlier.type = 'text' AND earlier.value <> ''
                    """))
        }
    }

    /// The books that have a file with earlier prints, a listen, or sound that was filled with
    /// silence, in one query that reads no row whole: what an undo must not take back with the rest of a row.
    func booksHoldingPrintsOrListens() throws -> Set<Int64> {
        try dbQueue.read { db in
            Set(try Int64.fetchAll(
                db, sql: """
                    SELECT DISTINCT bookId FROM bookFile
                    WHERE bookId IS NOT NULL AND (
                        (earlierPrints IS NOT NULL AND earlierPrints NOT IN ('', '[]', 'null'))
                        OR CASE WHEN json_valid(checked) THEN json_extract(checked, '$.listen') IS NOT NULL
                                OR json_extract(checked, '$.filled') IS NOT NULL ELSE 0 END)
                    """))
        }
    }

    /// The audio files of the books that have one with earlier prints, by book, in position
    /// order: what it takes to say which of a book's files something kept by a print is of.
    /// Hidden books too. One query, whatever the number of books.
    ///
    /// Only what places a file and what it is known by is read: its id, book, path, format,
    /// role, position and prints. The rest is as in a new row, so these are never written back.
    ///
    /// - Parameter among: The books asked about; nil for every one.
    public func audioFilesOfBooksWithEarlierPrints(among books: Set<Int64>? = nil) throws -> [Int64: [BookFile]] {
        var narrowed = ""
        var arguments: StatementArguments = [FileRole.audio.rawValue, FileRole.audio.rawValue]
        if let books {
            guard !books.isEmpty else { return [:] }
            // One value whatever the number of books: a statement takes only so many.
            narrowed = " AND bookId IN (SELECT value FROM json_each(?))"
            arguments += [String(decoding: try JSONEncoder().encode(books.sorted()), as: UTF8.self)]
        }
        let files = try dbQueue.read { db in
            try BookFile.fetchAll(
                db, sql: """
                    SELECT id, bookId, path, format, role, position, contentPrint, earlierPrints FROM bookFile
                    WHERE role = ? AND bookId IN (
                        SELECT bookId FROM bookFile
                        WHERE role = ? AND bookId IS NOT NULL
                            AND earlierPrints IS NOT NULL AND earlierPrints NOT IN ('', '[]', 'null')\(narrowed))
                    ORDER BY bookId, position
                    """, arguments: arguments)
        }
        return Dictionary(grouping: files) { $0.bookId ?? 0 }
    }

    /// A file's content print has changed (it was mended): the old one is kept among its
    /// earlier prints (`BookFile.replacePrint`). A file that is not there is passed over.
    public func replacePrint(ofFile id: Int64, with print: String) throws {
        try dbQueue.write { db in
            guard var file = try BookFile.fetchOne(db, key: id) else { return }
            file.replacePrint(with: print)
            try file.update(db)
        }
    }

    /// A change to a file's sound or text is undone: it has its old print again and
    /// keeps its earlier ones (`BookFile.restorePrint`).
    public func restorePrint(ofFile id: Int64, to print: String?) throws {
        try dbQueue.write { db in
            guard var file = try BookFile.fetchOne(db, key: id) else { return }
            file.restorePrint(to: print)
            try file.update(db)
        }
    }

    /// Files of library books whose content print has yet to be worked out, oldest first.
    public func filesLackingContentPrint(limit: Int) throws -> [BookFile] {
        try dbQueue.read { db in
            try BookFile.fetchAll(
                db, sql: "SELECT * FROM bookFile WHERE contentPrint IS NULL AND bookId IS NOT NULL ORDER BY id LIMIT ?",
                arguments: [limit])
        }
    }

    /// Records a file's content print; the empty text for one that has none.
    public func setContentPrint(_ print: String, forFile id: Int64) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE bookFile SET contentPrint = ? WHERE id = ?", arguments: [print, id])
        }
    }

    static let knowsFilesAgainSetting = "knowsFilesAgain"

    /// Whether a scan sets aside files this library already has. True unless it was
    /// switched off, as it is for a library of samples, whose books are met again on
    /// purpose.
    public func knowsFilesAgain() throws -> Bool {
        try dbQueue.read { db in
            try String.fetchOne(
                db, sql: "SELECT value FROM librarySetting WHERE key = ?", arguments: [Self.knowsFilesAgainSetting]) != "no"
        }
    }

    public func setKnowsFilesAgain(_ knows: Bool) throws {
        try dbQueue.write { db in
            if knows {
                try db.execute(sql: "DELETE FROM librarySetting WHERE key = ?", arguments: [Self.knowsFilesAgainSetting])
            } else {
                try db.execute(
                    sql: "INSERT INTO librarySetting (key, value) VALUES (?, 'no') "
                        + "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                    arguments: [Self.knowsFilesAgainSetting])
            }
        }
    }
}
