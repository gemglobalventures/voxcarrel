import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// Fields the owner defines, and the books' values for them.
@Suite struct CustomFieldTests {
    typealias F = LibraryFixture

    func book(_ f: F, _ id: Int64) throws -> Book { try #require(try f.store.book(id: id)) }

    // CF1
    @Test func aValueIsKeptAsItsKindReadsIt() {
        func kept(_ value: CustomValue, _ kind: CustomFieldKind) -> CustomValue? {
            value.stored.flatMap { CustomValue($0, as: kind) }
        }
        #expect(kept(.text("  Ann Goldstein "), .text) == .text("Ann Goldstein"))
        #expect(kept(.names([" Humble Bundle ", "", "Standard Ebooks"]), .names) == .names(["Humble Bundle", "Standard Ebooks"]))
        #expect(kept(.number(9.99), .number) == .number(9.99))
        #expect(kept(.yesNo(false), .yesNo) == .yesNo(false))
        #expect(kept(.rating(7), .rating) == .rating(7))
        #expect(kept(.rating(40), .rating) == .rating(10))
        #expect(kept(.date("2026-03-14"), .date) == .date("2026-03-14"))
        #expect(kept(.series(name: "Cosmere", number: "2.5"), .series) == .series(name: "Cosmere", number: "2.5"))
        #expect(kept(.text("Lend"), .choice) == .text("Lend"))
        // What says nothing is not kept at all.
        #expect(CustomValue.text("  ").stored == nil && CustomValue.names([" "]).stored == nil)
        #expect(CustomValue.rating(0).stored == nil && CustomValue.date("14 March").stored == nil)
        #expect(CustomValue.series(name: " ", number: "1").stored == nil && CustomValue.number(.nan).stored == nil)
        // And what is kept is not read as a kind it is not.
        #expect(CustomValue(.string("x"), as: .number) == nil && CustomValue(.bool(true), as: .text) == nil)
        #expect(CustomValue.isDay("2026-03-14") && !CustomValue.isDay("2026-13-01") && !CustomValue.isDay("2026-3-1"))
    }

    // CF2
    @Test func fieldsAreKeptInTheirOrderAndComeBackWhenTheLibraryIsOpenedAgain() throws {
        let f = try F()
        let translator = try f.store.save(CustomField(name: " Translator ", kind: .text))
        let shelf = try f.store.save(CustomField(name: "Shelf", kind: .choice, options: ["Keep", "Lend"], calibreLabel: "shelf"))
        let read = try f.store.save(CustomField(name: "Date Read", kind: .date))
        #expect(try f.store.customFields().map(\.name) == ["Translator", "Shelf", "Date Read"])
        #expect(try f.store.customFields().map(\.position) == [0, 1, 2])
        #expect(throws: LibraryError.invalidName) { try f.store.save(CustomField(name: "  ", kind: .text)) }

        var renamed = shelf
        renamed.name = "Keep or Lend"
        renamed.options.append("Sell")
        try f.store.save(renamed)
        try f.store.orderCustomFields([try #require(read.id), try #require(translator.id)])
        let again = try LibraryStore(libraryRoot: f.root).customFields()
        #expect(again.map(\.name) == ["Date Read", "Translator", "Keep or Lend"])
        #expect(again.last?.options == ["Keep", "Lend", "Sell"] && again.last?.calibreLabel == "shelf")
        #expect(again.last?.kind == .choice)

        try f.store.deleteCustomField(id: try #require(translator.id))
        #expect(try f.store.customFields().map(\.name) == ["Date Read", "Keep or Lend"])
    }

    // CF3
    @Test func aBooksValuesAreSavedUndoneAndGoWithTheBook() throws {
        let f = try F()
        let id = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune", "Frank Herbert"))
        let translator = try f.store.save(CustomField(name: "Translator", kind: .text))
        let read = try f.store.save(CustomField(name: "Read", kind: .yesNo))
        let bytes = try f.bytes(f.lib("Frank Herbert/Dune/Dune.epub"))

        var changed = try book(f, id)
        changed.setValue(.text("Ann Goldstein"), of: translator)
        changed.setValue(.yesNo(true), of: read)
        var edit = BookEdit(book: try book(f, id))
        edit.customValues = changed.customValues
        _ = try f.service.save([edit])
        #expect(try book(f, id).value(of: translator) == .text("Ann Goldstein"))
        #expect(try book(f, id).value(of: read) == .yesNo(true))
        // In the catalogue only: the file is not opened for it.
        #expect(try f.bytes(f.lib("Frank Herbert/Dune/Dune.epub")) == bytes)
        // Saving the same again changes nothing, and leaves nothing more to undo.
        let labels = try f.service.undoLabels().count
        _ = try f.service.save([edit])
        #expect(try f.service.undoLabels().count == labels)
        // After the library is opened again they are there; a field taken away shows nothing.
        let reopened = try #require(try LibraryStore(libraryRoot: f.root).book(id: id))
        #expect(reopened.value(of: translator) == .text("Ann Goldstein"))
        try f.store.deleteCustomField(id: try #require(read.id))
        #expect(try book(f, id).value(of: translator) == .text("Ann Goldstein"))

        _ = try f.service.undoLast()
        #expect(try book(f, id).customValues.isEmpty)
        try f.service.removeBook(id: id, moveFilesToTrash: false)
        #expect(try f.store.customFields().map(\.name) == ["Translator"])
    }

    // CF4
    @Test func whatThisVersionMakesNothingOfIsKeptAsItIs() throws {
        let f = try F()
        let id = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune", "Frank Herbert"))
        try f.store.dbQueue.write { db in
            // A field of a kind a later version has, and a value of a shape of its own.
            try db.execute(sql: "INSERT INTO customField (name, kind, options, position) VALUES ('Mood', 'colour', '[]', 0)")
            try db.execute(
                sql: "UPDATE book SET customValues = ? WHERE id = ?",
                arguments: [#"{"1":{"red":1,"list":[true,null]},"99":"left behind"}"#, id])
        }
        let field = try #require(try f.store.customFields().first)
        #expect(field.kind == nil && field.kindName == "colour")
        #expect(try book(f, id).value(of: field) == nil)
        // The book is saved for another reason, and the values are as they were.
        var edit = BookEdit(book: try book(f, id))
        edit.rating = 5
        _ = try f.service.save([edit])
        let kept = try f.store.dbQueue.read { db in try String.fetchOne(db, sql: "SELECT customValues FROM book WHERE id = ?", arguments: [id]) }
        let read = try JSONDecoder().decode([String: JSONValue].self, from: Data((kept ?? "").utf8))
        #expect(read["99"] == .string("left behind"))
        #expect(read["1"] == .object(["red": .number(1), "list": .array([.bool(true), .null])]))
        // Text that is no such list does not stop the book being read.
        try f.store.dbQueue.write { db in try db.execute(sql: "UPDATE book SET customValues = 'not json' WHERE id = ?", arguments: [id]) }
        #expect(try book(f, id).customValues.isEmpty && book(f, id).title == "Dune")
    }

    // CF5
    @Test func aCatalogueFromBeforeTheFieldsIsGivenThemAndLosesNothing() throws {
        let root = try makeTempDir()
        do {
            // A catalogue as the version before left it: everything but the last change.
            let store = try LibraryStore(libraryRoot: root)
            var details = BookMetadata(title: "Kept", authors: ["An Author"])
            details.genres = ["History"]
            var book = Book(metadata: details)
            book.rating = 4
            book.readStatus = .finished
            try store.insert(book, files: [])
            try store.dbQueue.write { db in
                try db.execute(sql: """
                    DROP TABLE customField; ALTER TABLE book DROP COLUMN customValues;
                    DELETE FROM grdb_migrations WHERE identifier = 'v28';
                    """)
            }
            #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) } == false)
        }
        // Opened by this version: the change is made, and the book is as it was.
        let store = try LibraryStore(libraryRoot: root)
        #expect(try store.dbQueue.read { try LibraryStore.migrator.hasCompletedMigrations($0) })
        let book = try #require(try store.books().first)
        #expect(book.title == "Kept" && book.rating == 4 && book.readStatus == .finished && book.genres == ["History"])
        #expect(book.customValues.isEmpty)
        #expect(try store.customFields().isEmpty)
        let field = try store.save(CustomField(name: "Source", kind: .text))
        #expect(field.id != nil)
        // The changes are applied in the order they are written down, and this one is the last of them.
        let names: [String] = LibraryStore.migrator.migrations
        #expect(names.last == "v28" && Set(names).count == names.count && names.first == "v1")
    }
}
