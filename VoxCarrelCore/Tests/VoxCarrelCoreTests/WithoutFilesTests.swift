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

    @discardableResult
    private func add(_ f: F, _ title: String, _ copies: [ExternalCopy]) throws -> Int64 {
        var book = Book(metadata: F.meta(title, "An Author"), folderPath: nil, needsAttention: false)
        book.externalCopies = copies
        return try #require(try f.store.insert(book, files: []).id)
    }

    @Test func aWishedBookIsNotInAllBooks() throws {
        let f = try F()
        let id = try add(f, "Wished", [wished(.wished)])
        #expect(try f.store.books().isEmpty)
        #expect(try f.store.books(notOwned: .wished).map(\.id) == [id])
        #expect(try f.store.books(notOwned: .readNotOwned).isEmpty)
        #expect(try f.store.book(id: id)?.notOwned == .wished)
    }

    @Test func aReadNotOwnedBookIsNotInAllBooks() throws {
        let f = try F()
        let id = try add(f, "Read", [wished(.readNotOwned)])
        #expect(try f.store.books().isEmpty)
        #expect(try f.store.books(notOwned: .readNotOwned).map(\.id) == [id])
        #expect(try f.store.books(notOwned: .wished).isEmpty)
        #expect(try f.store.book(id: id)?.notOwned == .readNotOwned)
    }

    @Test func theSwitchBringsThemIn() throws {
        let f = try F()
        try add(f, "Wished", [wished(.wished)])
        try add(f, "Read", [wished(.readNotOwned)])
        let (books, count, ebooks) = try BookScope.$withNotOwned.withValue(true) {
            (try f.store.books().count, try f.store.bookCount(), try f.store.books(having: .ebook).count)
        }
        #expect(books == 2 && count == 2 && ebooks == 2)
        #expect(try f.store.books(having: .ebook).isEmpty)
    }

    @Test func savedBooksStayWhereTheyWere() throws {
        let f = try F()
        let id = try add(f, "Saved", [ExternalCopy(kind: .audible, form: .audio, holding: .saved)])
        #expect(try f.store.books().map(\.id) == [id])
        #expect(try f.store.book(id: id)?.notOwned == nil)
    }

    @Test func aBookHeldSomewhereAsWellIsOwned() throws {
        let f = try F()
        let id = try add(f, "Both", [wished(.wished), ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)])
        #expect(try f.store.books().map(\.id) == [id])
        #expect(try f.store.book(id: id)?.notOwned == nil)
        #expect(try f.store.books(notOwned: .wished).isEmpty)
    }

    @Test func countsAgreeWithLists() throws {
        let f = try F()
        try add(f, "Wished", [wished(.wished)])
        try add(f, "Read", [wished(.readNotOwned)])
        try add(f, "Saved", [ExternalCopy(kind: .audible, form: .audio, holding: .saved)])
        #expect(try f.store.bookCount() == f.store.books().count)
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
        #expect(try f.store.books().isEmpty)
        #expect(try f.store.bookCount() == 0)
        #expect(try f.store.books(notOwned: .wished).map(\.id) == [id])
        #expect(try f.store.book(id: id)?.notOwned == .wished)
    }

    @Test func noFormIsNeededForTheNewKinds() throws {
        let copy = ExternalCopy(kind: .other, form: .ebook, holding: .wished)
        let checked = try LibraryService.checked(copy)
        #expect(checked.holding == .wished && checked.itemId == Holding.wishListMark)
    }
}
