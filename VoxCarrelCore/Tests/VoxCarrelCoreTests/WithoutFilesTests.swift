import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// Books read but not owned, and books wished for: no files, kept out of All Books.
@Suite struct WithoutFilesTests {
    typealias F = LibraryFixture

    private func wished(_ kind: Holding = .wished) -> ExternalCopy {
        ExternalCopy(kind: .other, form: .ebook, placeName: kind == .wished ? "Goodreads" : "StoryGraph", holding: kind)
    }

    /// Reads as the lists a person sees do: without the books that are not owned.
    private func shown<T>(_ body: () throws -> T) rethrows -> T {
        try BookScope.$withNotOwned.withValue(false, operation: body)
    }

    @discardableResult
    private func add(_ f: F, _ title: String, _ copies: [ExternalCopy]) throws -> Int64 {
        var book = Book(metadata: F.meta(title, "An Author"), folderPath: nil, needsAttention: false)
        book.externalCopies = copies
        return try #require(try f.store.insert(book, files: []).id)
    }

    @Test func aWishedBookIsNotInAllBooks() throws {
        let f = try F()
        let id = try add(f, "Wished", [wished(.wished)])
        #expect(try shown { try f.store.books() }.isEmpty)
        #expect(try f.store.books(notOwned: .wished).map(\.id) == [id])
        #expect(try f.store.books(notOwned: .readNotOwned).isEmpty)
        #expect(try f.store.book(id: id)?.notOwned == .wished)
    }

    @Test func aReadNotOwnedBookIsNotInAllBooks() throws {
        let f = try F()
        let id = try add(f, "Read", [wished(.readNotOwned)])
        #expect(try shown { try f.store.books() }.isEmpty)
        #expect(try f.store.books(notOwned: .readNotOwned).map(\.id) == [id])
        #expect(try f.store.books(notOwned: .wished).isEmpty)
        #expect(try f.store.book(id: id)?.notOwned == .readNotOwned)
    }

    @Test func byDefaultTheLibrariesOwnReadsIncludeThem() throws {
        let f = try F()
        try add(f, "Wished", [wished(.wished)])
        try add(f, "Read", [wished(.readNotOwned)])
        #expect(try f.store.books().count == 2)
        #expect(try f.store.bookCount() == 2)
        #expect(try f.store.books(having: .ebook).count == 2)
        let (books, count, ebooks) = try shown {
            (try f.store.books().count, try f.store.bookCount(), try f.store.books(having: .ebook).count)
        }
        #expect(books == 0 && count == 0 && ebooks == 0)
    }

    @Test func aWishedBookIsAbsentFromSearchGenresAndTotalsWhenShown() throws {
        let f = try F()
        var book = Book(metadata: F.meta("Moonlit Wish", "An Author"), folderPath: nil, needsAttention: false)
        book.genres = ["Fantasy"]
        book.durationSeconds = 3600
        book.externalCopies = [wished(.wished)]
        _ = try f.store.insert(book, files: [])
        #expect(try f.store.search("Moonlit").count == 1)
        #expect(try f.store.totalAudioSeconds() == 3600)
        #expect(try f.store.genreList().reduce(0) { $0 + $1.bookCount } > 0)
        let (found, seconds, genres, inGenre) = try shown {
            (
                try f.store.search("Moonlit").count, try f.store.totalAudioSeconds(),
                try f.store.genreList().reduce(0) { $0 + $1.bookCount }, try f.store.bookIds(inGenre: "Fantasy").count
            )
        }
        #expect(found == 0 && seconds == 0 && genres == 0 && inGenre == 0)
    }

    @Test func aBookWithFilesIsNeverNotOwned() throws {
        let f = try F()
        let id = try add(f, "Wished", [wished(.wished)])
        try f.store.replaceFiles(bookId: id, files: [BookFile(path: "a/b.m4b", format: .m4b, role: .audio, position: 0)])
        #expect(try shown { try f.store.books() }.map(\.id) == [id])
        #expect(try f.store.books(notOwned: .wished).isEmpty)
        #expect(try f.store.book(id: id)?.externalCopies.isEmpty == true)
        #expect(try f.store.book(id: id)?.notOwned == nil)
        // Whatever is stored, files make a book owned.
        let json = #"[{"kind":"other","form":"ebook","placeName":"Goodreads","itemId":"wish-list","holding":"wished"}]"#
        try f.store.dbQueue.write { db in
            try db.execute(sql: "UPDATE book SET externalCopies = ? WHERE id = ?", arguments: [json, id])
        }
        #expect(try shown { try f.store.books() }.map(\.id) == [id])
        #expect(try f.store.books(notOwned: .wished).isEmpty)
        // A book added with files and such a copy keeps none.
        var book = Book(metadata: F.meta("With files", "An Author"), folderPath: nil, needsAttention: false)
        book.externalCopies = [wished(.wished)]
        let added = try f.store.insert(book, files: [BookFile(path: "c/d.m4b", format: .m4b, role: .audio, position: 0)])
        #expect(try f.store.book(id: #require(added.id))?.externalCopies.isEmpty == true)
    }

    @Test func aWriteThatGivesFilesDropsTheCopyAndUndoPutsItBack() throws {
        let f = try F()
        let id = try add(f, "Wished", [wished(.wished)])
        let before = try #require(try f.store.book(id: id))

        // No files: the wished copy is left alone.
        var bare = LibraryChange()
        bare.writes = [.init(book: before, files: [])]
        _ = try f.store.apply(bare)
        #expect(try f.store.book(id: id)?.notOwned == .wished)

        var change = LibraryChange()
        change.writes = [.init(book: before, files: [BookFile(path: "a/b.m4b", format: .m4b, role: .audio, position: 0)])]
        change.batch = .init(label: "Attach", moves: [], snapshot: nil)
        _ = try f.store.apply(change)
        #expect(try f.store.book(id: id)?.externalCopies.isEmpty == true)
        #expect(try f.store.book(id: id)?.notOwned == nil)
        #expect(try shown { try f.store.books() }.map(\.id) == [id])

        var undo = LibraryChange()
        undo.writes = [.init(book: before, files: [])]
        undo.popsJournal = true
        _ = try f.store.apply(undo)
        #expect(try f.store.book(id: id)?.notOwned == .wished)
        #expect(try f.store.books(notOwned: .wished).map(\.id) == [id])
    }

    @Test func aMarkWithAnotherHoldingIsOwned() throws {
        let f = try F()
        let id = try add(f, "Bought", [])
        let json = #"[{"kind":"other","form":"ebook","placeName":"Goodreads","itemId":"wish-list","holding":"purchased"}]"#
        try f.store.dbQueue.write { db in
            try db.execute(sql: "UPDATE book SET externalCopies = ? WHERE id = ?", arguments: [json, id])
        }
        #expect(try shown { try f.store.books() }.map(\.id) == [id])
        #expect(try f.store.books(notOwned: .wished).isEmpty)
        #expect(try f.store.book(id: id)?.notOwned == nil)
    }

    @Test func holdingAWishedBookAnotherWayDropsTheMark() throws {
        let f = try F()
        let id = try add(f, "Wished", [wished(.wished)])
        try f.service.hold(
            ExternalCopy(kind: .other, form: .ebook, placeName: "Goodreads", holding: .purchased), for: [id])
        let copy = try #require(try f.store.book(id: id)?.externalCopies.first)
        #expect(copy.holding == .purchased && copy.itemId == nil)
        #expect(try shown { try f.store.books() }.map(\.id) == [id])
    }

    @Test func savedBooksStayWhereTheyWere() throws {
        let f = try F()
        let id = try add(f, "Saved", [ExternalCopy(kind: .audible, form: .audio, holding: .saved)])
        #expect(try shown { try f.store.books() }.map(\.id) == [id])
        #expect(try f.store.book(id: id)?.notOwned == nil)
    }

    @Test func aBookHeldSomewhereAsWellIsOwned() throws {
        let f = try F()
        let id = try add(f, "Both", [wished(.wished), ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)])
        #expect(try shown { try f.store.books() }.map(\.id) == [id])
        #expect(try f.store.book(id: id)?.notOwned == nil)
        #expect(try f.store.books(notOwned: .wished).isEmpty)
    }

    @Test func countsAgreeWithLists() throws {
        let f = try F()
        try add(f, "Wished", [wished(.wished)])
        try add(f, "Read", [wished(.readNotOwned)])
        try add(f, "Saved", [ExternalCopy(kind: .audible, form: .audio, holding: .saved)])
        #expect(try f.store.bookCount() == f.store.books().count)
        #expect(try shown { try f.store.bookCount() == f.store.books().count })
        #expect(try f.store.bookCount(notOwned: .wished) == f.store.books(notOwned: .wished).count)
        #expect(try f.store.bookCount(notOwned: .readNotOwned) == f.store.books(notOwned: .readNotOwned).count)
        #expect(try f.store.bookCount(notOwned: .wished) == 1)
    }

    /// Models 1.0.2: it reads a copy's holding with `try?` and writes it with
    /// `encodeIfPresent`, so a value it does not know is dropped, and itemId is kept.
    private struct OlderCopy: Codable {
        enum OldHolding: String, Codable { case purchased, included, borrowed, saved }
        var kind: String
        var form: String
        var store: String?
        var itemId: String?
        var placeName: String?
        var holding: OldHolding?

        private enum Keys: String, CodingKey { case kind, form, store, itemId, placeName, holding }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            kind = try c.decode(String.self, forKey: .kind)
            form = try c.decode(String.self, forKey: .form)
            store = (try? c.decodeIfPresent(String.self, forKey: .store)) ?? nil
            itemId = (try? c.decodeIfPresent(String.self, forKey: .itemId)) ?? nil
            placeName = (try? c.decodeIfPresent(String.self, forKey: .placeName)) ?? nil
            holding = (try? c.decodeIfPresent(OldHolding.self, forKey: .holding)) ?? nil
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode(kind, forKey: .kind)
            try c.encode(form, forKey: .form)
            try c.encodeIfPresent(store, forKey: .store)
            try c.encodeIfPresent(itemId, forKey: .itemId)
            try c.encodeIfPresent(placeName, forKey: .placeName)
            try c.encodeIfPresent(holding, forKey: .holding)
        }
    }

    private func throughTheOlderApp(_ holding: Holding) throws -> (older: OlderCopy, back: ExternalCopy) {
        let stored = try JSONEncoder().encode([wished(holding)])
        let older = try JSONDecoder().decode([OlderCopy].self, from: stored)
        let resaved = try JSONEncoder().encode(older)
        return (older[0], try JSONDecoder().decode([ExternalCopy].self, from: resaved)[0])
    }

    @Test func anOlderAppKeepsTheCopy() throws {
        for holding in [Holding.wished, .readNotOwned] {
            let (older, back) = try throughTheOlderApp(holding)
            #expect(older.holding == nil)
            #expect(older.itemId == (holding == .wished ? Holding.wishListMark : Holding.readNotOwnedMark))
            #expect(back.holding == holding)
            #expect(back.kind == .other)
        }
        // And as a whole book, read back from the store.
        let f = try F()
        let older = try JSONDecoder().decode([OlderCopy].self, from: try JSONEncoder().encode([wished(.wished)]))
        let id = try add(f, "Wished", [])
        let resaved = String(decoding: try JSONEncoder().encode(older), as: UTF8.self)
        try f.store.dbQueue.write { db in
            try db.execute(sql: "UPDATE book SET externalCopies = ? WHERE id = ?", arguments: [resaved, id])
        }
        #expect(try f.store.book(id: id)?.notOwned == .wished)
    }

    @Test func aMarkWithoutAHoldingIsStillLeftOutOfAllBooks() throws {
        let f = try F()
        let id = try add(f, "Wished", [])
        let json = #"[{"kind":"other","form":"ebook","placeName":"Goodreads","itemId":"wish-list"}]"#
        try f.store.dbQueue.write { db in
            try db.execute(sql: "UPDATE book SET externalCopies = ? WHERE id = ?", arguments: [json, id])
        }
        #expect(try shown { try f.store.books() }.isEmpty)
        #expect(try shown { try f.store.bookCount() } == 0)
        #expect(try f.store.books(notOwned: .wished).map(\.id) == [id])
        #expect(try f.store.book(id: id)?.notOwned == .wished)
    }

    @Test func noFormIsNeededForTheNewKinds() throws {
        let copy = ExternalCopy(kind: .other, form: .ebook, holding: .wished)
        let checked = try LibraryService.checked(copy)
        #expect(checked.holding == .wished && checked.itemId == Holding.wishListMark)
    }

    @Test func theLaunchCheckOwnsABookAnOlderVersionGaveFiles() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("kim.m4b", tags: F.meta("Kim", "An Author"))], F.meta("Kim", "An Author"))
        let held = ExternalCopy(kind: .audible, form: .audio, holding: .purchased)
        // As 1.0.2 leaves it: files joined to a wished book, whose copy keeps its mark.
        let json = #"[{"kind":"other","form":"ebook","placeName":"Goodreads","itemId":"wish-list"}]"#
        try f.store.dbQueue.write { db in
            try db.execute(sql: "UPDATE book SET externalCopies = ? WHERE id = ?", arguments: [json, id])
        }
        #expect(try f.store.book(id: id)?.notOwned == .wished)
        _ = try f.service.reconcile()
        let book = try #require(try f.store.book(id: id))
        #expect(book.notOwned == nil && book.externalCopies.isEmpty)
        // A book with files and an owned copy keeps the copy.
        try f.service.hold(held, for: [id])
        _ = try f.service.reconcile()
        #expect(try f.store.book(id: id)?.externalCopies.map(\.kind) == [.audible])
    }

    @Test func aWishedBookHeldSomewhereLosesItsWishedCopy() throws {
        let f = try F()
        let id = try add(f, "Wished", [wished(.wished)])
        try f.service.hold(ExternalCopy(kind: .audible, form: .audio, holding: .purchased), for: [id])
        let book = try #require(try f.store.book(id: id))
        #expect(book.externalCopies.map(\.kind) == [.audible])
        #expect(book.notOwned == nil)
        // A not-owned copy given to a book does not take the place of an owned one.
        try f.service.hold(wished(.readNotOwned), for: [id])
        #expect(try f.store.book(id: id)?.notOwned == nil)
    }

    @Test func shownLeavesOutBooksNotOwnedAndHidden() throws {
        let f = try F()
        let owned = try add(f, "Owned", [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)])
        try add(f, "Wished", [wished(.wished)])
        try add(f, "Read", [wished(.readNotOwned)])
        let hidden = try add(f, "Hidden", [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)])
        try f.store.dbQueue.write { db in try db.execute(sql: "UPDATE book SET isHidden = 1 WHERE id = ?", arguments: [hidden]) }
        #expect(try BookScope.shown { try f.store.books() }.map(\.id) == [owned])
        #expect(try BookScope.shown { try f.store.bookCount() } == 1)
        #expect(try f.store.books().count == 4)
    }
}
