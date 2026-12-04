import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// The owner's own fields as conditions of a smart shelf, and in the search.
@Suite struct CustomFieldRuleTests {
    typealias F = LibraryFixture

    /// Three books and five fields; Dune has a value for each, Emma for one, Ulysses for none.
    private func library() throws -> (f: F, ids: [Int64], fields: [CustomField]) {
        let f = try F()
        let dune = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune", "Frank Herbert"))
        let emma = try f.importNew([try f.makeEPUB("emma.epub")], F.meta("Emma", "Jane Austen"))
        let ulysses = try f.importNew([try f.makeEPUB("ulysses.epub")], F.meta("Ulysses", "James Joyce"))
        let fields = try [
            CustomField(name: "Translator", kind: .text), CustomField(name: "Sources", kind: .names),
            CustomField(name: "Price", kind: .number), CustomField(name: "Lent", kind: .yesNo),
            CustomField(name: "Bought", kind: .date), CustomField(name: "Notes", kind: .longText),
            CustomField(name: "Mine", kind: .rating), CustomField(name: "Shelf", kind: .choice, options: ["Keep", "Lend"]),
            CustomField(name: "Universe", kind: .series),
        ].map { try f.store.save($0) }
        func set(_ id: Int64, _ values: [(Int, CustomValue)]) throws {
            var changed = try #require(try f.store.book(id: id))
            for (index, value) in values { changed.setValue(value, of: fields[index]) }
            var edit = BookEdit(book: try #require(try f.store.book(id: id)))
            edit.customValues = changed.customValues
            _ = try f.service.save([edit])
        }
        try set(dune, [
            (0, .text("Ann Goldstein")), (1, .names(["Humble Bundle", "Standard Ebooks"])), (2, .number(9.5)), (3, .yesNo(true)),
            (4, .date("2026-03-14")), (5, .text("A gift from Zebedee")), (6, .rating(7)), (7, .text("Lend")),
            (8, .series(name: "Duniverse", number: "1")),
        ])
        try set(emma, [(0, .text("Émile Zola"))])
        return (f, [dune, emma, ulysses], fields)
    }

    // CR1
    @Test func aTestReadsWhatIsKeptWithoutKnowingTheKind() {
        #expect(CustomTest.hasValue(true).isMet(by: .string("x")) && !CustomTest.hasValue(true).isMet(by: nil))
        #expect(CustomTest.hasValue(false).isMet(by: nil) && !CustomTest.hasValue(false).isMet(by: .bool(false)))
        #expect(CustomTest.contains("GOLD").isMet(by: .string("Ann Goldstein")))
        #expect(CustomTest.contains("emile").isMet(by: .string("Émile Zola")))
        #expect(CustomTest.contains("standard").isMet(by: .array([.string("Humble Bundle"), .string("Standard Ebooks")])))
        #expect(CustomTest.contains("duni").isMet(by: .object(["name": .string("Duniverse"), "number": .string("1")])))
        #expect(!CustomTest.contains(" ").isMet(by: .string("x")) && !CustomTest.contains("x").isMet(by: .number(1)))
        #expect(CustomTest.isExactly("lend").isMet(by: .string("Lend")) && !CustomTest.isExactly("Len").isMet(by: .string("Lend")))
        #expect(CustomTest.atLeast(9.5).isMet(by: .number(9.5)) && !CustomTest.atLeast(10).isMet(by: .number(9.5)))
        #expect(CustomTest.atMost(9.5).isMet(by: .number(9.5)) && !CustomTest.atMost(9).isMet(by: .number(9.5)))
        #expect(!CustomTest.atLeast(0).isMet(by: nil) && !CustomTest.atMost(100).isMet(by: .string("9")))
        // Seven half-stars are three and a half stars.
        #expect(CustomTest.starsAtLeast(3.5).isMet(by: .number(7)) && !CustomTest.starsAtLeast(4).isMet(by: .number(7)))
        #expect(CustomTest.saysYes(true).isMet(by: .bool(true)) && CustomTest.saysYes(false).isMet(by: .bool(false)))
        #expect(!CustomTest.saysYes(false).isMet(by: nil))
        #expect(CustomTest.dayFrom("2026-03-14").isMet(by: .string("2026-03-14")))
        #expect(CustomTest.dayUpTo("2026-03-13").isMet(by: .string("2026-03-14")) == false)
        #expect(!CustomTest.dayFrom("March").isMet(by: .string("2026-03-14")) && !CustomTest.dayFrom("2020-01-01").isMet(by: .string("soon")))
    }

    // CR2
    @Test func aShelfAsksOfAFieldAndIsStoredAndReadBack() throws {
        let (f, ids, fields) = try library()
        func on(_ index: Int, _ test: CustomTest) throws -> [Int64] {
            let shelf = SmartShelf(name: "x", conditions: [.custom(field: try #require(fields[index].id), test: test)])
            return try f.service.books(on: shelf).compactMap(\.id).sorted()
        }
        #expect(try on(0, .contains("gold")) == [ids[0]])
        #expect(try on(0, .hasValue(true)) == [ids[0], ids[1]])
        #expect(try on(0, .hasValue(false)) == [ids[2]])
        #expect(try on(1, .contains("humble")) == [ids[0]])
        #expect(try on(2, .atLeast(9)) == [ids[0]] && on(2, .atMost(9)).isEmpty)
        #expect(try on(3, .saysYes(true)) == [ids[0]] && on(3, .hasValue(false)) == [ids[1], ids[2]])
        #expect(try on(4, .dayFrom("2026-01-01")) == [ids[0]] && on(4, .dayUpTo("2026-01-01")).isEmpty)
        #expect(try on(6, .starsAtLeast(3.5)) == [ids[0]] && on(6, .starsAtLeast(4)).isEmpty)
        #expect(try on(7, .isExactly("Lend")) == [ids[0]] && on(7, .isExactly("Keep")).isEmpty)
        #expect(try on(8, .contains("duniverse")) == [ids[0]])

        // With another condition, all or any.
        let translator = try #require(fields[0].id)
        var both = SmartShelf(name: "Both", conditions: [.author("Jane Austen"), .custom(field: translator, test: .hasValue(true))])
        #expect(try f.service.books(on: both).compactMap(\.id) == [ids[1]])
        both.matchesAll = false
        #expect(try f.service.books(on: both).count == 2)

        // Stored and read back as it was.
        let stored = try f.store.save(both)
        #expect(try f.store.smartShelves().first { $0.id == stored.id } == stored)
        #expect(try f.service.bookCounts(on: [stored])[try #require(stored.id)] == 2)
    }

    // CR3
    @Test func aConditionOnAFieldThatIsGoneIsMetByNoBook() throws {
        let (f, ids, fields) = try library()
        let translator = try #require(fields[0].id)
        let none = SmartShelf(name: "None", conditions: [.custom(field: translator, test: .hasValue(false))])
        #expect(try f.service.books(on: none).compactMap(\.id) == [ids[2]])
        try f.store.deleteCustomField(id: translator)
        #expect(try f.service.books(on: none).isEmpty)
        #expect(try f.service.books(on: SmartShelf(name: "x", conditions: [.custom(field: translator, test: .contains("gold"))])).isEmpty)
        // Asked without the library's fields, the value alone answers.
        let bare = ShelfBook(book: try #require(try f.store.book(id: ids[2])), hasAudio: false, hasEbook: true, genreGroups: [])
        #expect(ShelfCondition.custom(field: translator, test: .hasValue(false)).isMet(by: bare, now: Date()))
    }

    // CR4
    @Test func theSearchLooksInTextNamesChoicesAndSeriesOfTheOwnersFields() throws {
        let (f, ids, _) = try library()
        func found(_ text: String) throws -> [Int64] { try f.store.search(text).compactMap(\.id) }
        #expect(try found("goldstein") == [ids[0]])
        #expect(try found("gold") == [ids[0]])
        #expect(try found("humble") == [ids[0]] && found("lend") == [ids[0]] && found("duniverse") == [ids[0]])
        // Whatever the case or the accents.
        #expect(try found("EMILE") == [ids[1]])
        // Every word must be found, in the book's details or in a field.
        #expect(try found("herbert goldstein") == [ids[0]])
        #expect(try found("austen goldstein").isEmpty)
        #expect(try found("dune ann gold") == [ids[0]])
        // Text of any length, numbers and days are not looked in.
        #expect(try found("zebedee").isEmpty && found("2026").isEmpty)
        // What no field holds is found as it always was, by title.
        #expect(try found("emma") == [ids[1]] && found("jo") == [ids[2]])
        #expect(try found("...").isEmpty)
        #expect(try found(" ").count == 3)
        // A hidden book is not found by its field either.
        try f.store.dbQueue.write { db in try db.execute(sql: "UPDATE book SET isHidden = 1 WHERE id = ?", arguments: [ids[0]]) }
        #expect(try BookScope.visible { try found("goldstein") }.isEmpty)
        #expect(try found("goldstein") == [ids[0]])
    }

    // CR5
    @Test func aLibraryWithNoFieldsIsSearchedAsBefore() throws {
        let f = try F()
        let dune = try f.importNew([try f.makeEPUB("dune.epub")], F.meta("Dune", "Frank Herbert"))
        #expect(try f.store.searchWithOwnFields("dune") == nil)
        #expect(try f.store.search("herb").compactMap(\.id) == [dune])
    }
}
