import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// The owner's own fields in the editor of a smart shelf, and in the search. SF1 onwards.
@MainActor
@Suite struct ShelfEditorFieldTests {
    private func newEditor(_ h: Harness) async throws -> ShelfEditor {
        h.model.beginNewShelf()
        await h.model.settle()
        return try #require(h.model.shelfEditor)
    }

    private func field(_ h: Harness, _ name: String) throws -> CustomField {
        try #require(h.model.customFields.first { $0.name == name })
    }

    /// Gives the first book that has files a value for a field, typed in the inspector.
    private func type(_ h: Harness, _ text: String, for field: CustomField) async throws -> (id: Int64, title: String) {
        let title = try #require(h.model.rows.first { $0.hasFiles }?.book.title)
        let id = try await h.select(title)
        h.model.updateDraft { $0.setCustomText(text, for: field) }
        await h.model.save()
        return (id, title)
    }

    /// SF1: each field is a kind of condition under its own name, after the others, and
    /// what can be asked of it follows from the field's kind.
    @Test func SF1_eachFieldIsAKindWithWhatItsKindCanBeAsked() async throws {
        let h = try await Harness.demo()
        await h.model.addCustomField(named: "Translator", kind: .text)
        await h.model.addCustomField(named: "Shelf", kind: .choice, options: ["Keep", "Lend"])
        await h.model.addCustomField(named: "Price", kind: .number)
        await h.model.addCustomField(named: "Mine", kind: .rating)
        await h.model.addCustomField(named: "Lent", kind: .yesNo)
        await h.model.addCustomField(named: "Bought", kind: .date)
        let editor = try await newEditor(h)
        #expect(editor.kinds.count == ShelfConditionKind.allCases.count + 6)
        #expect(editor.kinds.suffix(6).map(\.title) == ["Translator", "Shelf", "Price", "Mine", "Lent", "Bought"])
        #expect(Set(editor.kinds.map(\.id)).count == editor.kinds.count)
        for kind in editor.kinds.suffix(6) { editor.addCondition(kind) }
        let rows = editor.conditions
        let ids = try h.model.customFields.map { try #require($0.id) }

        // Text: some words to look for, or whether there is a value at all.
        #expect(rows[0].choices.map(\.title) == ["Contains", "Does not contain", "Has a value", "Has no value"])
        #expect(rows[0].showsText && !rows[0].showsNumber && rows[0].textPrompt == "Translator" && rows[0].condition == nil)
        editor.setText(" gold ", for: rows[0].id)
        #expect(editor.conditions[0].condition == .custom(field: ids[0], test: .contains("gold")))
        editor.setChoice("none", for: rows[0].id)
        #expect(!editor.conditions[0].showsText && editor.conditions[0].condition == .custom(field: ids[0], test: .hasValue(false)))

        // One of a list: the list, or no value.
        #expect(rows[1].choices.map(\.title) == ["Keep", "Lend", "No value"])
        #expect(rows[1].condition == .custom(field: ids[1], test: .isExactly("Keep")))
        editor.setChoice("is:Lend", for: rows[1].id)
        #expect(editor.conditions[1].condition == .custom(field: ids[1], test: .isExactly("Lend")))

        // A number, whole or not, either side of nought.
        #expect(rows[2].choices.map(\.title) == ["At least", "At most"] && rows[2].showsNumber && !rows[2].numberIsWhole)
        editor.setNumber(-2.5, for: rows[2].id)
        editor.setChoice("atMost", for: rows[2].id)
        #expect(editor.conditions[2].condition == .custom(field: ids[2], test: .atMost(-2.5)))

        // Stars, in halves.
        #expect(rows[3].choices.map(\.title) == ["Rated", "Not rated"] && rows[3].unit == "stars or more")
        #expect(rows[3].condition == .custom(field: ids[3], test: .starsAtLeast(4)))
        editor.setNumber(3.4, for: rows[3].id)
        #expect(editor.conditions[3].condition == .custom(field: ids[3], test: .starsAtLeast(3.5)))
        editor.setNumber(9, for: rows[3].id)
        #expect(editor.conditions[3].number == 5)
        editor.setChoice("none", for: rows[3].id)
        #expect(!editor.conditions[3].showsNumber && editor.conditions[3].condition == .custom(field: ids[3], test: .hasValue(false)))

        // Yes, no, or neither said.
        #expect(rows[4].choices.map(\.title) == ["Yes", "No", "Not said"])
        #expect(rows[4].condition == .custom(field: ids[4], test: .saysYes(true)))
        editor.setChoice("no", for: rows[4].id)
        #expect(editor.conditions[4].condition == .custom(field: ids[4], test: .saysYes(false)))

        // A day: not complete until it is one.
        #expect(rows[5].choices.map(\.title) == ["From", "Up to"] && rows[5].showsText && rows[5].textPrompt == "2026-03-14")
        #expect(rows[5].condition == nil)
        editor.setText("14 March", for: rows[5].id)
        #expect(editor.conditions[5].condition == nil)
        editor.setText("2026-03-14", for: rows[5].id)
        editor.setChoice("to", for: rows[5].id)
        #expect(editor.conditions[5].condition == .custom(field: ids[5], test: .dayUpTo("2026-03-14")))
    }

    /// SF2: a shelf that asks of a field holds the books that answer, is stored, and
    /// opens again as it was.
    @Test func SF2_aShelfOnAFieldHoldsItsBooksAndOpensAsStored() async throws {
        let h = try await Harness.demo()
        await h.model.addCustomField(named: "Translator", kind: .text)
        let translator = try field(h, "Translator")
        let book = try await type(h, "Ann Goldstein", for: translator)

        let editor = try await newEditor(h)
        editor.name = "Translated"
        editor.addCondition(try #require(editor.kinds.last))
        editor.setText("goldstein", for: try #require(editor.conditions.last).id)
        await h.model.settle()
        #expect(editor.matchText == "1 book matches")
        await editor.save()
        #expect(h.model.alert == nil && h.model.shelfEditor == nil)
        let saved = try #require(h.model.shelves.last)
        #expect(saved.name == "Translated" && saved.count == 1 && h.titles == [book.title])

        h.model.beginEditShelf(saved.id)
        let again = try #require(h.model.shelfEditor)
        #expect(again.conditions.map(\.kind.title) == ["Translator"])
        #expect(again.conditions.first?.text == "goldstein" && again.conditions.first?.choice == "contains")
        #expect(again.conditions.first?.condition == .custom(field: try #require(translator.id), test: .contains("goldstein")))
        again.cancel()
    }

    /// SF3: a condition on a field that has since been deleted is shown as one, holds
    /// nothing, and is kept as it was stored unless it is taken away.
    @Test func SF3_aConditionOnADeletedFieldIsShownAndKept() async throws {
        let h = try await Harness.demo()
        await h.model.addCustomField(named: "Translator", kind: .text)
        let id = try #require(try field(h, "Translator").id)
        _ = try await type(h, "Ann Goldstein", for: try field(h, "Translator"))
        let condition = ShelfCondition.custom(field: id, test: .hasValue(true))
        let stored = try h.store().save(SmartShelf(name: "Translated", matchesAll: false, conditions: [condition, .unrated]))
        await h.model.deleteCustomField(id: id)
        await h.model.settle()
        let shelf = try #require(h.model.shelves.first { $0.id == stored.id })

        h.model.beginEditShelf(shelf.id)
        let editor = try #require(h.model.shelfEditor)
        let row = try #require(editor.conditions.first)
        #expect(row.kind.title == "Deleted field" && row.choices.isEmpty && !row.showsText && !row.showsNumber)
        #expect(row.condition == condition)
        // Its menu of kinds still has it, though no new condition can be made of it.
        #expect(editor.kinds(for: row).last == row.kind && !editor.kinds.contains(row.kind))
        #expect(editor.shelf.conditions == [condition, .unrated])
        // On its own it holds nothing.
        editor.removeCondition(try #require(editor.conditions.last).id)
        await h.model.settle()
        #expect(editor.matchText == "No books match")
        editor.cancel()
    }

    /// SF4: the search box finds a book by a word of its value for a field.
    @Test func SF4_theSearchFindsABookByItsFieldsValue() async throws {
        let h = try await Harness.demo()
        await h.model.addCustomField(named: "Translator", kind: .text)
        let book = try await type(h, "Ann Goldstein", for: try field(h, "Translator"))
        h.model.sidebarSelection = .allBooks
        h.model.searchText = "goldst"
        await h.model.settle()
        #expect(h.titles == [book.title])
        h.model.searchText = "goldst zzzz"
        await h.model.settle()
        #expect(h.titles.isEmpty)
    }
}
