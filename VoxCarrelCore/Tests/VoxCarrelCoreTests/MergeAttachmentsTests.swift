import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// What hangs on an entry that is merged away goes to the book that is kept, and Undo
/// gives it back.
@Suite struct MergeAttachmentsTests {
    typealias F = LibraryFixture

    private struct Made {
        var f: F
        var keep: Int64
        var gone: Int64
        var amy: Int64
    }

    /// An ebook to keep and a PDF to merge into it, the PDF with notes of two people.
    private func made() throws -> Made {
        let f = try F()
        let keep = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune", "Frank Herbert"))
        let gone = try f.importNew([try f.makePDF("notes.pdf")], F.meta("Dune Notes", "Frank Herbert"))
        let amy = try f.store.addPatron(named: "Amy").id
        try f.service.keepHighlights([mark("k1")], from: .readwise, ofBook: keep)
        try f.service.keepHighlights([mark("g1", note: "Typed by hand"), mark("g2")], from: .own, ofBook: gone)
        try f.service.keepMarks([mark("a1", note: "Amy's")], from: .gleeman, ofBook: gone, for: amy)
        return Made(f: f, keep: keep, gone: gone, amy: amy)
    }

    private func mark(_ id: String, note: String? = nil) -> IncomingHighlight {
        var mark = IncomingHighlight(sourceId: id, text: "Words \(id)")
        mark.note = note
        return mark
    }

    /// Every row that hangs on a book, as text.
    private func attached(_ f: F) throws -> [String] {
        try f.store.dbQueue.read { db in
            try ["highlight", "patronMark", "hardcoverLink", "upNext"].flatMap { table in
                try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY 1").map { "\(table) \($0)" }
            }
        }
    }

    private func merge(_ m: Made) throws {
        try m.f.service.mergeBooks([m.keep, m.gone], keep: m.keep, roles: [:])
    }

    @Test func highlightsAndNotesOfEveryoneGoToTheKeptBook() throws {
        let m = try made()
        let before = try attached(m.f)
        try merge(m)
        let kept = try m.f.service.highlights(forBook: m.keep)
        #expect(Set(kept.map(\.sourceId)) == ["k1", "g1", "g2"])
        #expect(kept.first { $0.sourceId == "g1" }?.note == "Typed by hand")
        #expect(try m.f.service.marks(ofBook: m.keep, for: m.amy).map(\.note) == ["Amy's"])

        _ = try m.f.service.undoLast()
        #expect(try attached(m.f) == before)
    }

    @Test func aNoteMadeAfterTheMergeStaysWithTheKeptBookOnUndo() throws {
        let m = try made()
        try merge(m)
        try m.f.service.keepHighlights([mark("later")], from: .audible, ofBook: m.keep)
        _ = try m.f.service.undoLast()
        #expect(Set(try m.f.service.highlights(forBook: m.keep).map(\.sourceId)) == ["k1", "later"])
        #expect(Set(try m.f.service.highlights(forBook: m.gone).map(\.sourceId)) == ["g1", "g2"])
    }

    @Test func theHardcoverTieAndThePlaceInUpNextAreTakenOver() throws {
        let m = try made()
        let other = try m.f.importNew([try m.f.makePDF("other.pdf")], F.meta("Emma", "Jane Austen"))
        try m.f.store.saveHardcoverTie(HardcoverTie(
            bookId: m.gone, tracked: true, hardcoverBookId: 7, userBookId: 70,
            before: .init(here: .finished, hereRating: 4, there: .read, thereRating: 4), syncedAt: Date(timeIntervalSince1970: 1000)))
        try m.f.store.addToUpNext([m.gone, other])
        let before = try attached(m.f)

        try merge(m)
        let tie = try #require(try m.f.store.hardcoverTies()[m.keep])
        #expect(tie.tracked && tie.hardcoverBookId == 7 && tie.userBookId == 70 && tie.before?.hereRating == 4)
        #expect(try m.f.store.upNextIds() == [m.keep, other])

        _ = try m.f.service.undoLast()
        #expect(try attached(m.f) == before)
    }

    @Test func whatTheKeptBookHasOfItsOwnStays() throws {
        let m = try made()
        let other = try m.f.importNew([try m.f.makePDF("other.pdf")], F.meta("Emma", "Jane Austen"))
        try m.f.store.saveHardcoverTie(HardcoverTie(bookId: m.keep, tracked: true, hardcoverBookId: 1))
        try m.f.store.saveHardcoverTie(HardcoverTie(bookId: m.gone, tracked: true, hardcoverBookId: 2))
        try m.f.store.addToUpNext([m.gone, other, m.keep])
        let before = try attached(m.f)

        try merge(m)
        #expect(try m.f.store.hardcoverTies()[m.keep]?.hardcoverBookId == 1)
        #expect(try m.f.store.upNextIds() == [other, m.keep])

        _ = try m.f.service.undoLast()
        #expect(try attached(m.f) == before)
    }

    /// The owner asked for the entry that goes to be kept in step; the kept one was only known there.
    @Test func aTieKeptInStepGoesBeforeOneThatIsNot() throws {
        let m = try made()
        try m.f.store.saveHardcoverTie(HardcoverTie(bookId: m.keep, tracked: false, hardcoverBookId: 1))
        try m.f.store.saveHardcoverTie(HardcoverTie(bookId: m.gone, tracked: true, hardcoverBookId: 2))
        let before = try attached(m.f)
        try merge(m)
        #expect(try m.f.store.hardcoverTies()[m.keep]?.hardcoverBookId == 2)
        _ = try m.f.service.undoLast()
        #expect(try attached(m.f) == before)
    }
}
