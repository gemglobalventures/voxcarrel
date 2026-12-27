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

    /// A phone's marks of a book are kept as one set, which a mark made later replaces. What came with the
    /// entry that went is not in the set the phone has for the kept book, and must not go with it.
    @Test(arguments: [HighlightSource.player, .gleeman]) func aPhonesNextSyncLeavesWhatTheMergeBrought(source: HighlightSource) throws {
        let m = try made()
        let service = m.f.service
        try service.keepHighlights([mark("p1", note: "On the bus"), mark("p2")], from: source, ofBook: m.gone)
        try service.keepHighlights([mark("k2")], from: source, ofBook: m.keep)
        try service.keepMarks([mark("a2")], from: source, ofBook: m.gone, for: m.amy)
        let before = try attached(m.f)
        try merge(m)
        _ = try service.undoLast()
        #expect(try attached(m.f) == before)

        try merge(m)
        try service.keepHighlights([mark("k2"), mark("k3")], from: source, ofBook: m.keep)
        try service.keepMarks([mark("a3")], from: source, ofBook: m.keep, for: m.amy)
        let kept = try service.highlights(forBook: m.keep)
        #expect(Set(kept.map(\.text)) == ["Words k1", "Words g1", "Words g2", "Words p1", "Words p2", "Words k2", "Words k3"])
        #expect(kept.first { $0.text == "Words p1" }?.note == "On the bus")
        #expect(try service.marks(ofBook: m.keep, for: m.amy).contains { $0.text == "Words a2" })
        // Undone after that, the phone finds its marks of the entry that is back as it left them.
        _ = try service.undoLast()
        #expect(Set(try service.highlights(forBook: m.gone).filter { $0.source == source }.map(\.sourceId)) == ["p1", "p2"])
        #expect(Set(try service.highlights(forBook: m.keep).filter { $0.source == source }.map(\.sourceId)) == ["k2", "k3"])
    }

    /// Where a mark came from says what may be done with it (one a sleep timer made is sent nowhere), and
    /// its id there is how it is known again: a merge changes neither.
    @Test(arguments: [HighlightSource.player, .gleeman]) func aMergeLeavesWhereAMarkCameFrom(source: HighlightSource) throws {
        let m = try made()
        let service = m.f.service
        try service.keepHighlights([mark("p1")], from: source, ofBook: m.gone)
        try merge(m)
        func brought() throws -> [Highlight] { try service.highlights(forBook: m.keep).filter { $0.source == source } }
        #expect(try brought().map(\.sourceId) == ["p1"])
        // Once the phone has it among the kept book's, it is the phone's to change and to take away.
        try service.keepHighlights([mark("p1", note: "Changed"), mark("k2")], from: source, ofBook: m.keep)
        #expect(Set(try brought().map(\.note)) == ["Changed", nil])
        try service.keepHighlights([mark("k2")], from: source, ofBook: m.keep)
        #expect(try brought().map(\.sourceId) == ["k2"])
    }

    /// Merged twice, and only the second undone: what the first brought is kept from the phone still.
    @Test func undoingOneMergeLeavesWhatAnEarlierOneBrought() throws {
        let m = try made()
        let service = m.f.service
        let last = try m.f.importNew([try m.f.makePDF("other.pdf")], F.meta("Dune Again", "Frank Herbert"))
        try service.keepHighlights([mark("p1")], from: .player, ofBook: m.gone)
        try merge(m)
        try service.mergeBooks([last, m.keep], keep: last, roles: [:])
        _ = try service.undoLast()
        try service.keepHighlights([mark("k2")], from: .player, ofBook: m.keep)
        #expect(Set(try service.highlights(forBook: m.keep).filter { $0.source == .player }.map(\.sourceId)) == ["p1", "k2"])
        // And after both are undone, the phone may take its own away again.
        _ = try service.undoLast()
        try service.keepHighlights([], from: .player, ofBook: m.gone)
        #expect(try service.highlights(forBook: m.gone).filter { $0.source == .player }.isEmpty)
    }
}
