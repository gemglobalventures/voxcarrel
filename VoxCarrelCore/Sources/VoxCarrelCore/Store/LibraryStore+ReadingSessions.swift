import Foundation
import GRDB

/// One time the owner sat with a book: when, and for how long by the clock.
public struct ReadingSession: Codable, Equatable, Sendable {
    /// The source of the sessions brought in from Readwise Books.
    public static let readwise = "Readwise"

    public var source: String
    /// The source's own id for it: the same one brought in again is the same session.
    public var sourceId: String
    public var bookId: Int64
    public var start: Date
    public var end: Date
    /// From start to end less pauses.
    public var seconds: Int
    /// "paper", "ebook" or "audiobook", when the source says.
    public var format: String?
    /// The operation that brought it in, which Undo takes back.
    var batchId: Int64?

    public init(source: String, sourceId: String, bookId: Int64, start: Date, end: Date, seconds: Int, format: String? = nil) {
        self.source = source
        self.sourceId = sourceId
        self.bookId = bookId
        self.start = start
        self.end = end
        self.seconds = seconds
        self.format = format
    }

    init(row: Row) {
        self.init(
            source: row["source"], sourceId: row["sourceId"], bookId: row["bookId"], start: row["startedAt"],
            end: row["endedAt"], seconds: row["seconds"], format: row["format"])
        batchId = row["batchId"]
    }

    /// Whether the two say the same of one session. Times are compared to the second:
    /// the catalogue keeps less of a fraction than Readwise gives.
    func saysTheSame(as other: ReadingSession) -> Bool {
        bookId == other.bookId && seconds == other.seconds && format == other.format
            && abs(start.timeIntervalSince(other.start)) < 1 && abs(end.timeIntervalSince(other.end)) < 1
    }
}

/// Which book here the owner said a book of Readwise Books is; nil when they said to
/// leave it out.
struct ReadwiseAnswer: Codable, Equatable, Sendable {
    var readwiseId: String
    var bookId: Int64?
    var batchId: Int64?
    /// What Readwise said of the book when it was last brought in.
    var taken: ReadwiseTaken?
}

/// What was brought in of a book of Readwise Books. While Readwise says the same it is not
/// brought in again: what the owner has put right since stays as they put it.
struct ReadwiseTaken: Codable, Equatable, Sendable {
    var shelf: String
    var started: Date?
    var finished: Date?
    var rating: Double?

    init(_ book: ReadwiseBook) {
        shelf = book.shelf
        started = book.started
        finished = book.shelf == "did_not_finish" ? book.finished ?? book.shelved : book.finished
        rating = book.rating
    }

    /// Whether the two say the same of the reading, whatever the rating.
    func isSameReading(as other: ReadwiseTaken) -> Bool {
        func same(_ a: Date?, _ b: Date?) -> Bool {
            switch (a, b) {
            case (nil, nil): true
            case (let a?, let b?): abs(a.timeIntervalSince(b)) < 1
            default: false
            }
        }
        return shelf == other.shelf && same(started, other.started) && same(finished, other.finished)
    }
}

/// What an operation does to the sessions and answers of Readwise Books.
struct ReadwiseWrites: Sendable {
    /// Added, or put in place of the one with the same source id.
    var sessions: [ReadingSession] = []
    /// Source ids of those that go.
    var sessionsRemoved: [String] = []
    var answers: [ReadwiseAnswer] = []
    /// Those changed or removed, as they were: for undo.
    var sessionsBefore: [ReadingSession] = []
    var answersBefore: [ReadwiseAnswer] = []
}

extension LibraryStore {
    /// Neither table refers to the book table, on purpose, as the history does not: what
    /// was spent with a book that has gone is there again when Undo puts the book back,
    /// and a merge is followed as it is for readings.
    static func addReadingSessions(_ db: Database) throws {
        try db.create(table: "readingSession") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("source", .text).notNull()
            t.column("sourceId", .text).notNull()
            t.column("bookId", .integer).notNull().indexed()
            t.column("startedAt", .datetime).notNull()
            t.column("endedAt", .datetime).notNull()
            t.column("seconds", .integer).notNull()
            t.column("format", .text)
            t.column("batchId", .integer)
            t.uniqueKey(["source", "sourceId"])
        }
        // A null bookId is the owner's word to leave it out.
        try db.create(table: "readwiseBook") { t in
            t.primaryKey("readwiseId", .text)
            t.column("bookId", .integer)
            t.column("batchId", .integer)
        }
    }

    /// What was brought in of each book of Readwise Books, added when it is not there yet.
    static func addReadwiseTaken(_ db: Database) throws {
        guard try !db.columns(in: "readwiseBook").contains(where: { $0.name == "taken" }) else { return }
        try db.alter(table: "readwiseBook") { $0.add(column: "taken", .text) }
    }

    /// Every session with a book that is in the library, oldest first; each is of the
    /// book that holds it now, after any merge.
    public func readingSessions() throws -> [ReadingSession] {
        try dbQueue.read { db in
            let owner = try Self.owners(in: db)
            let present = Set(try Int64.fetchAll(db, sql: "SELECT id FROM book"))
            return try Row.fetchAll(db, sql: "SELECT * FROM readingSession ORDER BY startedAt, id").compactMap { row in
                var session = ReadingSession(row: row)
                session.bookId = owner(session.bookId)
                return present.contains(session.bookId) ? session : nil
            }
        }
    }

    /// The sessions with one book, oldest first.
    public func readingSessions(forBook bookId: Int64) throws -> [ReadingSession] {
        try dbQueue.read { db in
            let ids = try Self.bookIdsHeld(by: bookId, in: db)
            let marks = ids.map { _ in "?" }.joined(separator: ", ")
            return try Row.fetchAll(
                db, sql: "SELECT * FROM readingSession WHERE bookId IN (\(marks)) ORDER BY startedAt, id",
                arguments: StatementArguments(ids.sorted())
            ).map { row in
                var session = ReadingSession(row: row)
                session.bookId = bookId
                return session
            }
        }
    }

    /// The sessions of one source as they are kept, those of books that have gone too.
    func storedSessions(from source: String) throws -> [ReadingSession] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM readingSession WHERE source = ?", arguments: [source]).map(ReadingSession.init)
        }
    }

    /// Which book holds what was written under an id now, after any merge.
    func bookHolding() throws -> (Int64) -> Int64 {
        try dbQueue.read { db in try Self.owners(in: db) }
    }

    /// What the owner answered of each book of Readwise Books, each book the one that
    /// holds it now. An answer naming a book that has gone is left out.
    func readwiseAnswers() throws -> [ReadwiseAnswer] {
        try dbQueue.read { db in
            let owner = try Self.owners(in: db)
            let present = Set(try Int64.fetchAll(db, sql: "SELECT id FROM book"))
            return try Self.storedAnswers(in: db).compactMap { answer in
                var answer = answer
                answer.bookId = answer.bookId.map(owner)
                return answer.bookId.map(present.contains) ?? true ? answer : nil
            }
        }
    }

    /// The answers as they are kept.
    func storedReadwiseAnswers() throws -> [ReadwiseAnswer] {
        try dbQueue.read { db in try Self.storedAnswers(in: db) }
    }

    private static func storedAnswers(in db: Database) throws -> [ReadwiseAnswer] {
        try Row.fetchAll(db, sql: "SELECT * FROM readwiseBook ORDER BY readwiseId").map {
            let taken: String? = $0["taken"]
            return ReadwiseAnswer(
                readwiseId: $0["readwiseId"], bookId: $0["bookId"], batchId: $0["batchId"],
                taken: taken.flatMap { try? JSONDecoder().decode(ReadwiseTaken.self, from: Data($0.utf8)) })
        }
    }

    /// Keeps answers outside any operation: each under the batch it had, a new one under none.
    func keepReadwiseAnswers(_ answers: [ReadwiseAnswer]) throws {
        try dbQueue.write { try Self.write(ReadwiseWrites(answers: answers), batchId: nil, in: $0) }
    }

    /// Takes back what an operation wrote, inside an undo.
    static func removeReadwise(ofBatch batchId: Int64, in db: Database) throws {
        try db.execute(sql: "DELETE FROM readingSession WHERE batchId = ?", arguments: [batchId])
        try db.execute(sql: "DELETE FROM readwiseBook WHERE batchId = ?", arguments: [batchId])
    }

    /// Writes what an operation changes, under its batch; with no batch (an undo), each
    /// goes back under the batch it had.
    static func write(_ writes: ReadwiseWrites, batchId: Int64?, in db: Database) throws {
        for id in writes.sessionsRemoved {
            try db.execute(
                sql: "DELETE FROM readingSession WHERE source = ? AND sourceId = ?", arguments: [ReadingSession.readwise, id])
        }
        for session in writes.sessions {
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO readingSession (source, sourceId, bookId, startedAt, endedAt, seconds, format, batchId)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    session.source, session.sourceId, session.bookId, session.start, session.end, session.seconds,
                    session.format, batchId ?? session.batchId,
                ])
        }
        for answer in writes.answers {
            try db.execute(
                sql: "INSERT OR REPLACE INTO readwiseBook (readwiseId, bookId, batchId, taken) VALUES (?, ?, ?, ?)",
                arguments: [
                    answer.readwiseId, answer.bookId, batchId ?? answer.batchId,
                    try answer.taken.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) },
                ])
        }
    }
}
