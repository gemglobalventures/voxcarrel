import Foundation
import GRDB

// A newer version may have brought highlights from a source this one does not know. They cannot
// be read as a `HighlightSource`, and one such row must not keep all the others from being
// read: what reads passes over them, and what writes leaves them as they are.
extension HighlightSource {
    /// SQL that holds for a row whose `source` this version knows.
    static let isKnown = "source IN (\(allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ")))"
}

extension LibraryStore {
    /// Takes out a highlight that no source this version knows has any more. One that a source
    /// it does not know has as well is kept under that one, as it would be under any other.
    static func removeHighlight(id: Int64, _ db: Database) throws {
        guard let next = try Row.fetchOne(
            db, sql: "SELECT source, sourceId FROM highlightOrigin WHERE highlightId = ? AND NOT \(HighlightSource.isKnown) ORDER BY rowid",
            arguments: [id])
        else {
            try db.execute(sql: "DELETE FROM highlight WHERE id = ?", arguments: [id])
            return
        }
        let (source, sourceId) = (next["source"] as String, next["sourceId"] as String)
        try db.execute(sql: "DELETE FROM highlightOrigin WHERE source = ? AND sourceId = ?", arguments: [source, sourceId])
        try db.execute(sql: "UPDATE highlight SET source = ?, sourceId = ? WHERE id = ?", arguments: [source, sourceId, id])
    }

    /// The sources that highlights kept under one this version does not know also came from.
    func originsOfUnknownHighlights() throws -> Set<HighlightOrigin> {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT source, sourceId FROM highlightOrigin
                WHERE highlightId IN (SELECT id FROM highlight WHERE NOT \(HighlightSource.isKnown))
                """)
            return Set(rows.compactMap { row in
                HighlightSource(rawValue: row["source"]).map { HighlightOrigin(source: $0, sourceId: row["sourceId"]) }
            })
        }
    }

    /// A book's highlights in the order of the book: by place, those with none after,
    /// then by when they were made.
    public func highlights(forBook bookId: Int64) throws -> [Highlight] {
        try dbQueue.read { db in
            try Highlight.fetchAll(db, sql: """
                SELECT * FROM highlight WHERE bookId = ? AND \(HighlightSource.isKnown)
                ORDER BY location IS NULL, location, madeAt IS NULL, madeAt, id
                """, arguments: [bookId])
        }
    }

    /// How many highlights each book has; books with none are not in it.
    public func highlightCounts() throws -> [Int64: Int] {
        let scope = BookScope.ofBookIds
        return try dbQueue.read { db in
            var counts: [Int64: Int] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT bookId, COUNT(*) AS n FROM highlight WHERE \(HighlightSource.isKnown)\(scope) GROUP BY bookId") {
                counts[row["bookId"]] = row["n"]
            }
            return counts
        }
    }

    /// The books that have a highlight whose text or note contains every word of
    /// `text`, in any order and without regard to case. None for blank text.
    public func bookIds(withHighlightsMatching text: String) throws -> Set<Int64> {
        let words = text.split(whereSeparator: \.isWhitespace).map { String($0) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let scope = BookScope.ofBookIds
        return try dbQueue.read { db in
            let each = "(text LIKE ? ESCAPE '\\' OR COALESCE(note, '') LIKE ? ESCAPE '\\')"
            let pattern = { (word: String) -> String in
                "%" + word.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_") + "%"
            }
            let arguments = StatementArguments(words.flatMap { [pattern($0), pattern($0)] })
            let sql = "SELECT DISTINCT bookId FROM highlight WHERE \(HighlightSource.isKnown) AND "
                + words.map { _ in each }.joined(separator: " AND ") + scope
            return Set(try Int64.fetchAll(db, sql: sql, arguments: arguments))
        }
    }

    /// Stores highlights for books, replacing any stored under the same source and
    /// source id, and removes those named for removal. What the owner added to a stored one (a
    /// note, tags, that it is a favourite) stays where the new one has none, and one they
    /// added to is not removed. One transaction.
    func apply(highlights: [Highlight], removing: [(source: HighlightSource, sourceId: String)]) throws {
        try dbQueue.write { db in
            for mark in removing {
                if let stored = try Self.highlight(mark.source, mark.sourceId, db), let id = stored.id,
                   (stored.note ?? "").isEmpty, stored.tags.isEmpty, !stored.isFavourite { try Self.removeHighlight(id: id, db) }
            }
            for var highlight in highlights {
                if let stored = try Self.highlight(highlight.source, highlight.sourceId, db) {
                    highlight.id = stored.id
                    if (highlight.note ?? "").isEmpty { highlight.note = stored.note }
                    if highlight.tags.isEmpty { highlight.tags = stored.tags }
                    highlight.isFavourite = highlight.isFavourite || stored.isFavourite
                    try highlight.update(db)
                } else {
                    try highlight.insert(db)
                }
            }
        }
    }

    private static func highlight(_ source: HighlightSource, _ sourceId: String, _ db: Database) throws -> Highlight? {
        try Highlight.fetchOne(
            db, sql: "SELECT * FROM highlight WHERE source = ? AND sourceId = ?", arguments: [source.rawValue, sourceId])
    }

    /// Every highlight in the library whose source is known.
    func allHighlights() throws -> [Highlight] {
        try dbQueue.read { db in try Highlight.fetchAll(db, sql: "SELECT * FROM highlight WHERE \(HighlightSource.isKnown) ORDER BY id") }
    }

    /// The other places each highlight came from, besides the one it is kept under.
    func highlightOrigins() throws -> [Int64: [HighlightOrigin]] {
        try dbQueue.read { db in
            var found: [Int64: [HighlightOrigin]] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT highlightId, source, sourceId FROM highlightOrigin ORDER BY rowid") {
                guard let source = HighlightSource(rawValue: row["source"]) else { continue }
                found[row["highlightId"], default: []].append(HighlightOrigin(source: source, sourceId: row["sourceId"]))
            }
            return found
        }
    }

    /// Every other source a book's highlights also came from, by highlight.
    public func otherSources(ofHighlightsOfBook bookId: Int64) throws -> [Int64: [HighlightSource]] {
        try dbQueue.read { db in
            var found: [Int64: [HighlightSource]] = [:]
            let rows = try Row.fetchAll(db, sql: """
                SELECT o.highlightId, o.source FROM highlightOrigin o JOIN highlight h ON h.id = o.highlightId
                WHERE h.bookId = ? ORDER BY o.rowid
                """, arguments: [bookId])
            for row in rows {
                if let source = HighlightSource(rawValue: row["source"]) { found[row["highlightId"], default: []].append(source) }
            }
            return found
        }
    }

    /// Every stored highlight of one source, by its id there.
    func highlights(from source: HighlightSource) throws -> [String: Highlight] {
        try dbQueue.read { db in
            var found: [String: Highlight] = [:]
            for highlight in try Highlight.fetchAll(db, sql: "SELECT * FROM highlight WHERE source = ?", arguments: [source.rawValue]) {
                found[highlight.sourceId] = highlight
            }
            return found
        }
    }

    public func deleteHighlight(id: Int64) throws {
        try dbQueue.write { db in try db.execute(sql: "DELETE FROM highlight WHERE id = ?", arguments: [id]) }
    }
}
