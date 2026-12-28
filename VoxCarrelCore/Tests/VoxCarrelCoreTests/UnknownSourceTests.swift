import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore

/// US1 to US6: highlights from a source only a newer version knows. This one passes over them, and
/// keeps them as they are.
@Suite struct UnknownSourceTests {
    typealias F = LibraryFixture

    private func book(_ f: F, _ title: String = "Dune") throws -> Int64 {
        try #require(try f.store.insert(Book(metadata: BookMetadata(title: title, authors: ["Frank Herbert"])), files: []).id)
    }

    private func incoming(_ id: String, _ text: String, note: String? = nil, deleted: Bool = false) -> IncomingHighlight {
        var highlight = IncomingHighlight(sourceId: id, text: text)
        highlight.note = note
        highlight.isDeleted = deleted
        return highlight
    }

    @discardableResult
    private func readwise(_ f: F, _ highlights: IncomingHighlight...) throws -> HighlightsReport {
        var book = HighlightedBook(title: "Dune", authors: ["Frank Herbert"], source: .readwise, highlights: highlights)
        book.ownedOn = .kindle
        return try f.service.bringInHighlights([book], apply: true)
    }

    /// As a newer version would have written it.
    @discardableResult
    private func future(_ f: F, _ sourceId: String, _ text: String, on bookId: Int64) throws -> Int64 {
        try f.store.dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO highlight (bookId, source, sourceId, text, locationKind) VALUES (?, 'future', ?, ?, 'future')",
                arguments: [bookId, sourceId, text])
            return db.lastInsertedRowID
        }
    }

    private func note(_ f: F, _ source: String, _ sourceId: String, of highlight: Int64) throws {
        try f.store.dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO highlightOrigin (highlightId, source, sourceId) VALUES (?, ?, ?)",
                arguments: [highlight, source, sourceId])
        }
    }

    /// Every highlight and where each is from, as the catalogue has them.
    private func rows(_ f: F, where filter: String = "1") throws -> [String] {
        try f.store.dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM highlight WHERE \(filter) ORDER BY id").map(\.description)
                + Row.fetchAll(db, sql: "SELECT * FROM highlightOrigin WHERE \(filter) ORDER BY source, sourceId").map(\.description)
        }
    }

    private func text(_ f: F, _ sql: String) throws -> [String] {
        try f.store.dbQueue.read { db in try String.fetchAll(db, sql: sql) }
    }

    @Test func US1_readingPassesOverThem() throws {
        let f = try F()
        let id = try book(f), other = try book(f, "Emma")
        try readwise(f, incoming("1", "Fear is the mind-killer."))
        try note(f, "future", "f0", of: try #require(try f.service.highlights(forBook: id).first?.id))
        try future(f, "f1", "The spice must flow.", on: id)
        try future(f, "f2", "Handsome, clever and rich.", on: other)
        #expect(try f.service.highlights(forBook: id).map(\.text) == ["Fear is the mind-killer."])
        #expect(try f.service.highlights(forBook: other).isEmpty)
        #expect(try f.service.highlightCounts() == [id: 1])
        #expect(try f.service.booksWithHighlights().compactMap(\.id) == [id])
        #expect(try f.store.bookIds(withHighlightsMatching: "spice").isEmpty)
        #expect(try f.store.bookIds(withHighlightsMatching: "mind") == [id])
        #expect(try f.store.allHighlights().count == 1 && f.store.highlightOrigins().isEmpty)
        #expect(try f.store.otherSources(ofHighlightsOfBook: id).isEmpty)
    }

    @Test func US2_whatWritesHighlightsLeavesThemAsTheyAre() throws {
        let f = try F()
        let id = try book(f)
        try future(f, "f1", "Fear is the mind-killer.", on: id)
        try readwise(f, incoming("1", "Fear is the mind-killer."), incoming("2", "The spice must flow."))
        let first = try #require(try f.service.highlights(forBook: id).first?.id)
        try note(f, "future", "f0", of: first)
        let before = try rows(f, where: "source = 'future'")
        #expect(before.count == 2)

        // Its other sources are written anew: a note is new, and another source joins.
        #expect(try readwise(f, incoming("1", "Fear is the mind-killer.", note: "mine")).changed == 1)
        var kindle = HighlightedBook(title: "Dune", authors: ["Frank Herbert"], source: .kindle, highlights: [
            incoming("k", "Fear is the mind-killer."),
        ])
        kindle.ownedOn = .kindle
        #expect(try f.service.bringInHighlights([kindle], apply: true).joined == 1)
        #expect(try f.service.keepHighlights([incoming("g", "A mark")], from: .gleeman, ofBook: id).added == 1)
        #expect(try f.service.keepHighlights([], from: .gleeman, ofBook: id).removed == 1)
        try f.service.addHighlight(text: "Mine", note: nil, toBook: id)
        // Readwise lets it go, and the Kindle still has it.
        try readwise(f, incoming("1", "", deleted: true))
        #expect(try f.service.highlights(forBook: id).first { $0.id == first }?.source == .kindle)
        #expect(try rows(f, where: "source = 'future'") == before)
    }

    @Test func US3_oneItsLastKnownSourceDeletedGoesToTheUnknownOne() throws {
        let f = try F()
        let id = try book(f)
        try readwise(f, incoming("1", "Fear is the mind-killer.", note: "mine"), incoming("2", "The spice must flow."))
        let first = try #require(try f.store.highlights(from: .readwise)["1"]?.id)
        try note(f, "future", "f0", of: first)
        #expect(try readwise(f, incoming("1", "", deleted: true), incoming("2", "", deleted: true)).removed == 2)
        // Out of sight here, and whole for the version that knows it.
        #expect(try f.service.highlights(forBook: id).isEmpty)
        #expect(try text(f, "SELECT id || source || sourceId || text || note FROM highlight") == ["\(first)futuref0Fear is the mind-killer.mine"])
        #expect(try text(f, "SELECT source FROM highlightOrigin").isEmpty)
    }

    @Test func US4_aPhonesSetDoesNotTakeThemAway() throws {
        let f = try F()
        let id = try book(f), other = try book(f, "Emma")
        try f.service.keepHighlights([incoming("g1", "One"), incoming("g2", "Two"), incoming("g3", "Three")], from: .gleeman, ofBook: id)
        let marks = try f.store.highlights(from: .gleeman)
        for name in ["g1", "g2"] { try note(f, "future", "of " + name, of: try #require(marks[name]?.id)) }
        // One is not in the set any more, and one is now on another book.
        #expect(try f.service.keepHighlights([incoming("g2", "Two")], from: .gleeman, ofBook: other).added == 1)
        #expect(try f.service.keepHighlights([], from: .gleeman, ofBook: id).removed == 2)
        #expect(try text(f, "SELECT source || sourceId || text FROM highlight ORDER BY text")
            == ["futureof g1One", "futureof g2Two", "gleemang2Two"])
        #expect(try f.service.highlights(forBook: other).map(\.text) == ["Two"])
    }

    @Test func US5_oneThatANewerVersionJoinedIsNotAddedASecondTime() throws {
        let f = try F()
        let id = try book(f)
        let joined = try future(f, "f1", "Fear is the mind-killer.", on: id)
        try note(f, "readwise", "1", of: joined)
        let before = try rows(f)
        let report = try readwise(f, incoming("1", "Fear is the mind-killer."))
        #expect(report.added == 0 && report.joined == 0 && report.unchanged == 1)
        try readwise(f, incoming("1", "", deleted: true))
        #expect(try rows(f) == before)
    }

    @Test func US6_otherPeoplesMarksAreReadPastThem() throws {
        let f = try F()
        let id = try book(f)
        let person = try #require(try f.store.addPatron(named: "Anna").id)
        try f.service.keepMarks([incoming("g1", "One")], from: .gleeman, ofBook: id, for: person)
        try f.store.dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO patronMark (patronId, bookId, source, sourceId, text) VALUES (?, ?, 'future', 'f1', 'Two')",
                arguments: [person, id])
        }
        #expect(try f.service.marks(ofBook: id, for: person).map(\.text) == ["One"])
        #expect(try f.service.marksOfOthers(ofBook: id).map(\.text) == ["One"])
        try f.service.keepMarks([], from: .gleeman, ofBook: id, for: person)
        #expect(try text(f, "SELECT text FROM patronMark") == ["Two"])
    }
}
