import Foundation
import GRDB
import Testing
import VoxCarrelFixtures

@testable import VoxCarrelCore

/// Times spent with a book, kept in the library: they follow the book, and go with undo.
@Suite struct ReadingSessionStoreTests {
    typealias F = LibraryFixture
    private let start = Date(timeIntervalSince1970: 1_796_000_000)

    private func add(_ f: F, _ title: String) throws -> Int64 {
        var book = Book(metadata: F.meta(title, "An Author"), folderPath: nil, needsAttention: false)
        book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
        return try #require(try f.store.insert(book, files: []).id)
    }

    private func session(_ id: String, _ book: Int64, seconds: Int = 600) -> ReadingSession {
        ReadingSession(
            source: ReadingSession.readwise, sourceId: id, bookId: book, start: start, end: start.addingTimeInterval(900),
            seconds: seconds, format: "ebook")
    }

    private func commit(_ f: F, _ change: (inout LibraryService.PendingOperation) -> Void) throws {
        var operation = LibraryService.PendingOperation()
        change(&operation)
        _ = try f.service.commit(operation, label: "Bring in")
    }

    private func answers(_ f: F) throws -> [String: Int64?] {
        Dictionary(uniqueKeysWithValues: try f.store.readwiseAnswers().map { ($0.readwiseId, $0.bookId) })
    }

    @Test func sessionsAreKeptAndGoWithUndo() throws {
        let f = try F()
        let id = try add(f, "Walden")
        try commit(f) { $0.readwise.sessions = [session("1", id), session("2", id)] }
        let kept = try f.store.readingSessions()
        #expect(kept.map(\.sourceId) == ["1", "2"] && kept.allSatisfy { $0.seconds == 600 && $0.format == "ebook" && $0.start == start })
        #expect(try f.store.readingSessions(forBook: id).count == 2)
        _ = try f.service.undoLast()
        #expect(try f.store.readingSessions().isEmpty)
    }

    @Test func aChangedAndARemovedSessionComeBackAsTheyWere() throws {
        let f = try F()
        let id = try add(f, "Walden")
        try commit(f) { $0.readwise.sessions = [session("1", id), session("2", id)] }
        let before = try f.store.readingSessions()
        try commit(f) {
            $0.readwise.sessions = [session("1", id, seconds: 60), session("3", id)]
            $0.readwise.sessionsRemoved = ["2"]
            $0.readwise.sessionsBefore = before
        }
        #expect(try f.store.readingSessions().map(\.sourceId).sorted() == ["1", "3"])
        _ = try f.service.undoLast()
        #expect(try f.store.readingSessions() == before)
        // They are still the first Bring In's: undoing that takes them too.
        _ = try f.service.undoLast()
        #expect(try f.store.readingSessions().isEmpty)
    }

    @Test func aMergeTakesThemToTheKeptBookAndItsUndoBrings() throws {
        let f = try F()
        let kept = try add(f, "Walden"), gone = try add(f, "Walden, or Life in the Woods")
        try commit(f) { $0.readwise.sessions = [session("1", gone)]; $0.readwise.answers = [.init(readwiseId: "9", bookId: gone)] }
        _ = try f.service.mergeBooks([kept, gone], keep: kept, roles: [:])
        #expect(try f.store.readingSessions().map(\.bookId) == [kept])
        #expect(try f.store.readingSessions(forBook: kept).count == 1)
        #expect(try answers(f) == ["9": kept])
        _ = try f.service.undoLast()
        #expect(try f.store.readingSessions().map(\.bookId) == [gone])
        #expect(try f.store.readingSessions(forBook: kept).isEmpty)
    }

    @Test func aRemovedBooksSessionsAreNotListedAndComeBackWithIt() throws {
        let f = try F()
        let id = try add(f, "Walden")
        try commit(f) { $0.readwise.sessions = [session("1", id)]; $0.readwise.answers = [.init(readwiseId: "9", bookId: id)] }
        let book = try #require(try f.store.book(id: id))
        try f.store.dbQueue.write { db in _ = try Book.deleteOne(db, key: id) }
        // An answer naming a book that has gone is no answer.
        #expect(try f.store.readingSessions().isEmpty && f.store.readwiseAnswers().isEmpty)
        try f.store.dbQueue.write { db in var back = book; try back.insert(db) }
        #expect(try f.store.readingSessions().map(\.bookId) == [id])
    }

    @Test func anAnswerGoesWithUndoAndTheOneBeforeReturns() throws {
        let f = try F()
        let id = try add(f, "Walden")
        try commit(f) { $0.readwise.answers = [.init(readwiseId: "9", bookId: nil)] }
        #expect(try answers(f) == ["9": nil])
        let before = try f.store.readwiseAnswers()
        try commit(f) {
            $0.readwise.answers = [.init(readwiseId: "9", bookId: id)]
            $0.readwise.answersBefore = before
        }
        #expect(try answers(f) == ["9": id])
        _ = try f.service.undoLast()
        #expect(try answers(f) == ["9": nil])
        _ = try f.service.undoLast()
        #expect(try answers(f).isEmpty)
    }

    @Test func aCatalogueOf1Dot1IsOpenedWithEveryRowAsItWas() throws {
        let root = try makeTempDir()
        func dump(_ store: LibraryStore) throws -> [String] {
            try store.dbQueue.read { db in
                let added: Set<String> = ["readingSession", "readwiseBook", "grdb_migrations", "sqlite_sequence"]
                let schema = try Row.fetchAll(db, sql: "SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name")
                    .filter { !added.contains($0["tbl_name"] as String) }
                return try schema.map { "\($0)" } + schema.filter { $0["type"] as String == "table" }.flatMap { table in
                    try Row.fetchAll(db, sql: "SELECT * FROM \"\(table["name"] as String)\"").map { "\($0)" }
                }
            }
        }
        let before: [String]
        do {
            let store = try LibraryStore(libraryRoot: root)
            var book = Book(metadata: BookMetadata(title: "One", authors: ["An Author"]))
            book.setReadStatus(.finished, on: start)
            try store.insert(book, files: [])
            before = try dump(store)
            try store.dbQueue.write { db in
                try db.execute(sql: "DROP TABLE readingSession; DROP TABLE readwiseBook; DELETE FROM grdb_migrations WHERE identifier IN ('v34', 'v35');")
            }
        }
        let store = try LibraryStore(libraryRoot: root)
        #expect(try dump(store) == before && store.readingSessions().isEmpty)
    }
}
