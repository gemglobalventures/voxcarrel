import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// 1.2: "is not" in the shelf editor, the Description rule, and "Does not contain".
@MainActor
@Suite struct ShelfEditorNegationTests {
    private func newEditor(_ h: Harness) async throws -> ShelfEditor {
        h.model.beginNewShelf()
        await h.model.settle()
        return try #require(h.model.shelfEditor)
    }

    private func row(_ condition: ShelfCondition, fields: [CustomField] = []) -> ShelfConditionRow {
        ShelfConditionRow(id: 1, condition: condition, fields: fields, suggestions: { _ in [] })
    }

    @Test func aNegatedRowGivesANotCondition() async throws {
        let h = try await Harness.demo()
        let editor = try await newEditor(h)
        editor.addCondition(.genre)
        let id = try #require(editor.conditions.first?.id)
        editor.setText("Horror", for: id)
        #expect(editor.conditions[0].negationChoices.map(\.title) == ["is", "is not"])
        editor.setNegated(true, for: id)
        #expect(editor.conditions[0].isNegated)
        #expect(editor.conditions[0].condition == .not(.genre("Horror")))
        editor.setNegated(false, for: id)
        #expect(editor.conditions[0].condition == .genre("Horror"))
    }

    @Test func aStoredNotIsShownNegated() {
        let shown = row(.not(.author("Ann Author")))
        #expect(shown.kind == .author && shown.isNegated && shown.text == "Ann Author")
        #expect(shown.condition == .not(.author("Ann Author")))
    }

    @Test func aNotTheEditorCannotShowIsKept() {
        for stored in [ShelfCondition.not(.ratingAtLeast(3)), .not(.not(.tag("x")))] {
            #expect(row(stored).condition == stored)
        }
    }

    @Test func changingKindDropsTheNegation() async throws {
        let h = try await Harness.demo()
        let editor = try await newEditor(h)
        editor.addCondition(.tag)
        let id = try #require(editor.conditions.first?.id)
        editor.setNegated(true, for: id)
        editor.setKind(.rating, for: id)
        #expect(!editor.conditions[0].isNegated && editor.conditions[0].condition == .ratingAtLeast(4))
    }

    @Test func onlyNamedKindsCanTurn() {
        let turning: [ShelfConditionKind] = [.format, .status, .genre, .genreGroup, .author, .narrator, .series, .tag]
        for kind in ShelfConditionKind.allCases {
            #expect(ShelfConditionRow(id: 1, kind: kind, suggestions: []).canNegate == turning.contains(kind))
        }
    }

    @Test func descriptionRow() {
        #expect(ShelfConditionKind.allCases.last == .description && ShelfConditionKind.description.title == "Description")
        let new = ShelfConditionRow(id: 1, kind: .description, suggestions: [])
        #expect(new.choices.map(\.title) == ["Has a description", "Has no description"])
        #expect(new.condition == .hasDescription(true))
        #expect(row(.hasDescription(false)).condition == .hasDescription(false))
        #expect(row(.hasDescription(false)).kind == .description)
    }

    @Test func ownTextFieldDoesNotContain() async throws {
        let h = try await Harness.demo()
        await h.model.addCustomField(named: "Translator", kind: .text)
        let field = try #require(h.model.customFields.first { $0.name == "Translator" })
        let id = try #require(field.id)
        let editor = try await newEditor(h)
        editor.addCondition(.custom(ShelfField(field)))
        let rowId = try #require(editor.conditions.first?.id)
        #expect(editor.conditions[0].choices.map(\.title) == ["Contains", "Does not contain", "Has a value", "Has no value"])
        editor.setChoice("notContains", for: rowId)
        #expect(editor.conditions[0].showsText)
        editor.setText("Gold", for: rowId)
        let stored = ShelfCondition.not(.custom(field: id, test: .contains("Gold")))
        #expect(editor.conditions[0].condition == stored)
        let back = row(stored, fields: [field])
        #expect(back.choice == "notContains" && back.text == "Gold" && !back.isNegated && back.condition == stored)
    }
}
