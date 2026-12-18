import Foundation
import GRDB
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// The people of a library: the owner, and anyone else who reads from it.
@Suite struct PatronTests {
    typealias F = LibraryFixture

    @Test func aNewLibraryHasItsOwnerAndNoOneElse() throws {
        let f = try F()
        let people = try f.store.patrons()
        #expect(people.count == 1)
        #expect(people[0].isOwner && !people[0].isRemoved)
        #expect(people[0].name == LibraryStore.ownerName)
        #expect(people[0].offer == .everything)
    }

    @Test func theMigrationLeavesWhatWasThereAsItWas() throws {
        let root = try makeTempDir()
        // Every table, index and trigger there was before v31, as written and with every row,
        // leaving out only what v31 adds and the list of migrations run.
        func dump(_ store: LibraryStore) throws -> [String] {
            try store.dbQueue.read { db in
                let added: Set<String> = ["patron", "patronMark", "grdb_migrations"]
                let schema = try Row.fetchAll(
                    db, sql: "SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name"
                ).filter { !added.contains($0["tbl_name"] as String) }
                let tables = schema.filter { $0["type"] as String == "table" }.map { $0["name"] as String }
                let rows = try tables.flatMap { table in
                    try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"").map { "\(table): \($0)" }.sorted()
                        .filter { table != "sqlite_sequence" || !added.contains(where: $0.contains) }
                }
                return schema.map { "schema: \($0)" } + rows
            }
        }
        let before: [String]
        do {
            let store = try LibraryStore(libraryRoot: root)
            var first = Book(metadata: BookMetadata(title: "One", authors: ["An Author"]))
            first.rating = 4
            try store.insert(first, files: [BookFile(path: "An Author/One/One.m4b", format: .m4b, role: .audio, position: 0)])
            try store.insert(
                Book(metadata: BookMetadata(title: "Two", authors: ["An Author"])),
                files: [BookFile(path: "An Author/Two/Two.m4b", format: .m4b, role: .audio, position: 0)])
            let id = try #require(try store.books().first?.id)
            try store.setReadStatus(.finished, for: [id])
            before = try dump(store)
            #expect(before.contains { $0.hasPrefix("bookEvent") })
            try store.dbQueue.write { db in
                try db.execute(sql: "DROP TABLE patronMark; DROP TABLE patron; DELETE FROM grdb_migrations WHERE identifier = 'v31';")
            }
        }
        let store = try LibraryStore(libraryRoot: root)
        #expect(try dump(store) == before)
        #expect(try store.patrons().count == 1)
    }

    /// A library opened by a test build of series sources, which numbered its change v31
    /// too, has v31 done and no people: they are made when it is next opened.
    @Test func aLibraryWhoseV31WasSeriesSourcesGetsItsPeople() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            let store = try LibraryStore(libraryRoot: root)
            let hadOrigins = try store.dbQueue.write { db in
                try db.execute(sql: "DROP TABLE patronMark; DROP TABLE patron; DELETE FROM grdb_migrations WHERE identifier = 'v32';")
                return try db.columns(in: "seriesLink").contains { $0.name == "origin" }
            }
            #expect(hadOrigins)
        }
        let store = try LibraryStore(libraryRoot: root)
        let people = try store.patrons()
        #expect(people.count == 1 && people.first?.isOwner == true)
        let (hasMarks, origins) = try store.dbQueue.read { db in
            (try db.tableExists("patronMark"), try db.columns(in: "seriesLink").filter { $0.name == "origin" }.count)
        }
        #expect(hasMarks && origins == 1)
    }

    @Test func peopleAreListedOwnerFirstThenByName() throws {
        let f = try F()
        try f.store.addPatron(named: "Zed")
        try f.store.addPatron(named: "amy")
        #expect(try f.store.patrons().map(\.name) == ["Me", "amy", "Zed"])
    }

    @Test(arguments: ["", "   ", "me", " ME "])
    func aNameMustBeNewAndNotBlank(_ name: String) throws {
        let f = try F()
        #expect(throws: LibraryError.self) { try f.store.addPatron(named: name) }
        #expect(try f.store.patrons().count == 1)
    }

    @Test func aNameIsTrimmedAndCutToSixtyCharacters() throws {
        let f = try F()
        let added = try f.store.addPatron(named: "  " + String(repeating: "a", count: 80) + " ")
        #expect(added.name == String(repeating: "a", count: 60))
        #expect(try f.store.patron(id: added.id)?.name == added.name)
    }

    @Test func aRemovedPersonLeavesTheListAndIsStillKnown() throws {
        let f = try F()
        let amy = try f.store.addPatron(named: "Amy")
        try f.store.removePatron(id: amy.id)
        #expect(try !f.store.patrons().contains { $0.id == amy.id })
        #expect(try f.store.patron(id: amy.id)?.isRemoved == true)
        #expect(try f.store.patrons(includingRemoved: true).contains { $0.id == amy.id })
    }

    @Test func aRemovedPersonsNameCanBeUsedAgain() throws {
        let f = try F()
        let amy = try f.store.addPatron(named: "Amy")
        try f.store.removePatron(id: amy.id)
        let again = try f.store.addPatron(named: "Amy")
        #expect(again.id != amy.id)
    }

    /// Settings offers to bring back the person last removed under a name typed again.
    @Test func aRemovedPersonIsFoundByTheirName() throws {
        let f = try F()
        let first = try f.store.addPatron(named: "Amy")
        try f.store.removePatron(id: first.id)
        let second = try f.store.addPatron(named: "Amy")
        try f.store.removePatron(id: second.id)
        #expect(try f.store.removedPatron(named: " amy ")?.id == second.id)
        #expect(try f.store.removedPatron(named: "Zed") == nil)
        try f.store.addPatron(named: "Amy")
        #expect(try f.store.removedPatron(named: "Amy") == nil)
    }

    @Test func aRemovedPersonIsBroughtBackWithTheirReadings() throws {
        let f = try F()
        let amy = try f.store.addPatron(named: "Amy")
        let book = try #require(try f.store.insert(Book(metadata: BookMetadata(title: "Dune")), files: []).id)
        try f.store.addReading(toBook: book, on: Date(), basis: .byHand, for: amy.id)
        try f.store.removePatron(id: amy.id)
        try f.store.restorePatron(id: amy.id)
        #expect(try f.store.patrons().contains { $0.id == amy.id })
        #expect(try f.store.checkedPatronId(amy.id) == amy.id)
        #expect(try f.store.readings(forBook: book).contains { $0.patronId == amy.id })
    }

    @Test func aPersonIsNotBroughtBackOverSomeoneWithTheName() throws {
        let f = try F()
        let old = try f.store.addPatron(named: "Amy")
        try f.store.removePatron(id: old.id)
        try f.store.addPatron(named: "AMY")
        #expect(throws: LibraryError.self) { try f.store.restorePatron(id: old.id) }
        #expect(try f.store.patron(id: old.id)?.isRemoved == true)
    }

    @Test func aPersonCannotBeRenamedToAnotherOnesName() throws {
        let f = try F()
        try f.store.addPatron(named: "Amy")
        let zed = try f.store.addPatron(named: "Zed")
        #expect(throws: LibraryError.self) { try f.store.renamePatron(id: zed.id, to: "AMY") }
        try f.store.renamePatron(id: zed.id, to: "Zed")
        #expect(try f.store.patron(id: zed.id)?.name == "Zed")
    }

    @Test func theOwnerIsRenamedButNeverRemovedOrLimited() throws {
        let f = try F()
        let owner = try #require(try f.store.patrons().first)
        try f.store.renamePatron(id: owner.id, to: "Guy")
        #expect(throws: LibraryError.self) { try f.store.removePatron(id: owner.id) }
        #expect(throws: LibraryError.self) { try f.store.setOffer(.lists(collections: [1], shelves: []), forPatron: owner.id) }
        let after = try #require(try f.store.patron(id: owner.id))
        #expect(after.name == "Guy" && after.isOwner && !after.isRemoved && after.offer == .everything)
    }

    @Test func anOfferIsKeptWithThePerson() throws {
        let f = try F()
        let amy = try f.store.addPatron(named: "Amy")
        let offer = PatronOffer.lists(collections: [3], shelves: [5])
        try f.store.setOffer(offer, forPatron: amy.id)
        #expect(try f.store.patron(id: amy.id)?.offer == offer)
        #expect(offer.isLimited)
        try f.store.setOffer(.everything, forPatron: amy.id)
        #expect(try f.store.patron(id: amy.id)?.offer == .everything)
        let stored = try f.store.dbQueue.read { try String?.fetchOne($0, sql: "SELECT offer FROM patron WHERE id = ?", arguments: [amy.id]) }
        #expect(stored == .some(nil))
    }

    @Test func anOfferThatCannotBeReadOffersNothing() throws {
        let f = try F()
        let amy = try f.store.addPatron(named: "Amy")
        try f.store.dbQueue.write { try $0.execute(sql: "UPDATE patron SET offer = 'not json' WHERE id = ?", arguments: [amy.id]) }
        #expect(try f.store.patron(id: amy.id)?.offer == .lists(collections: [], shelves: []))
    }

    @Test func aLibraryOpenedForReadingOnlyAnswersWhoIsThere() throws {
        let f = try F()
        try f.store.addPatron(named: "Amy")
        let reader = try LibraryStore(readingOnly: f.root)
        #expect(try reader.patrons().map(\.name) == ["Me", "Amy"])
    }
}
