import Foundation
import GRDB

extension HighlightSource {
    /// Whether a mark is placed by its time in the book's own sound, and so goes with its parts:
    /// the one rule. What came from Audible is placed in Audible's recording, and of Readwise's
    /// it is not known in which.
    static func isInOwnSound(_ source: HighlightSource, _ sourceId: String, _ kind: HighlightLocationKind?) -> Bool {
        guard kind == .time else { return false }
        switch source {
        case .player, .gleeman: return true
        case .own: return !sourceId.hasPrefix("audible:")
        case .readwise, .audible, .kindle, .kobo: return false
        }
    }
}

/// The bookmarks and marks of a book when its parts are put in order, and the list of such
/// orders, which whoever keeps times of its own follows later.
extension LibraryStore {
    /// How many moves of one book are listed: twice the operations the journal keeps, as each
    /// can have been undone.
    static let mostPartsMoves = 2 * journalLimit
    private static let partsMovesSetting = "partsMoves/"

    /// Whether the catalogue holds a bookmark or mark of the book, anybody's, that is placed by
    /// its time in the book's own sound.
    public func hasMarksByTime(bookId: Int64) throws -> Bool {
        try dbQueue.read { db in
            for table in [Highlight.databaseTableName, PatronMark.databaseTableName]
            where try !Self.marksByTime(in: table, ofBook: bookId, db).isEmpty { return true }
            return false
        }
    }

    private struct MarkByTime {
        var id: Int64, start: Double, end: Double?
    }

    private static func marksByTime(in table: String, ofBook bookId: Int64, _ db: Database) throws -> [MarkByTime] {
        try Row.fetchAll(
            db, sql: """
                SELECT id, source, sourceId, locationKind, location, endLocation FROM \(table) \
                WHERE bookId = ? AND location IS NOT NULL
                """, arguments: [bookId]
        ).compactMap { row in
            // What a newer version wrote here is not known to be in the book's sound.
            guard let source = HighlightSource(rawValue: row["source"]),
                  HighlightSource.isInOwnSound(
                    source, row["sourceId"], (row["locationKind"] as String?).flatMap(HighlightLocationKind.init))
            else { return nil }
            return MarkByTime(id: row["id"], start: row["location"], end: row["endLocation"])
        }
    }

    private static func place(_ id: Int64, in table: String, at start: Double, _ end: Double?, _ db: Database) throws {
        try db.execute(sql: "UPDATE \(table) SET location = ?, endLocation = ? WHERE id = ?", arguments: [start, end, id])
    }

    // MARK: Moving them

    /// Moves the book's marks with its parts. Only where they are changes: each is still the
    /// mark it was to whoever knows it by its source's name for it.
    static func moveMarks(_ move: PartsMove, in db: Database) throws -> MarksMoved {
        func marks(_ table: String) throws -> [MarksMoved.Mark] {
            try marksByTime(in: table, ofBook: move.bookId, db).compactMap { mark in
                let now = move.moved(mark.start, end: mark.end)
                guard now.start != mark.start || now.end != mark.end else { return nil }
                try place(mark.id, in: table, at: now.start, now.end, db)
                return .init(id: mark.id, from: mark.start, to: now.start, fromEnd: mark.end, toEnd: now.end)
            }
        }
        return MarksMoved(
            move: move, highlights: try marks(Highlight.databaseTableName), others: try marks(PatronMark.databaseTableName))
    }

    /// Takes the marks back with the parts. One that is where the order put it goes back
    /// exactly. One that its source has put back since stays. Any other was made or changed
    /// since, in the order that is now undone, and is moved by it.
    static func moveMarksBack(_ moved: MarksMoved, in db: Database) throws {
        let back = moved.move.inverse()
        for (table, marks) in [(Highlight.databaseTableName, moved.highlights), (PatronMark.databaseTableName, moved.others)] {
            let known = Dictionary(marks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for mark in try marksByTime(in: table, ofBook: moved.move.bookId, db) {
                if let was = known[mark.id], was.to == mark.start, was.toEnd == mark.end {
                    try place(mark.id, in: table, at: was.from, was.fromEnd, db)
                } else if known[mark.id]?.from != mark.start {
                    let now = back.moved(mark.start, end: mark.end)
                    guard now.start != mark.start || now.end != mark.end else { continue }
                    try place(mark.id, in: table, at: now.start, now.end, db)
                }
            }
        }
    }

    // MARK: The list of moves

    /// Every move the catalogue lists, each book's oldest first.
    public func partsMoves() throws -> [PartsMove] {
        try dbQueue.read { db in
            // By the range of the key, "0" being what comes after "/".
            try String.fetchAll(
                db, sql: "SELECT value FROM librarySetting WHERE key >= ? AND key < ? ORDER BY key",
                arguments: [Self.partsMovesSetting, "partsMoves0"]
            ).flatMap(Self.partsMoves(in:))
        }
    }

    public func partsMoves(ofBook bookId: Int64) throws -> [PartsMove] {
        try dbQueue.read { db in try Self.partsMoves(ofBook: bookId, in: db) }
    }

    /// Adds a move to its book's list, of which the newest are kept.
    static func list(_ move: PartsMove, in db: Database) throws {
        let moves = (try partsMoves(ofBook: move.bookId, in: db) + [move]).suffix(mostPartsMoves)
        try db.execute(
            sql: "INSERT INTO librarySetting (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            arguments: [partsMovesSetting + String(move.bookId), String(decoding: try JSONEncoder().encode(Array(moves)), as: UTF8.self)])
    }

    private static func partsMoves(ofBook bookId: Int64, in db: Database) throws -> [PartsMove] {
        try String.fetchOne(
            db, sql: "SELECT value FROM librarySetting WHERE key = ?", arguments: [partsMovesSetting + String(bookId)]
        ).map(partsMoves(in:)) ?? []
    }

    private static func partsMoves(in text: String) throws -> [PartsMove] {
        try JSONDecoder().decode([PartsMove].self, from: Data(text.utf8))
    }
}
