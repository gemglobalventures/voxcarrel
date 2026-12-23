import DemoContent
import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// The owner's own fields in the app: making them, and a book's values in the inspector.
@MainActor
@Suite struct CustomFieldsAppTests {
    // FA1
    @Test func whatIsTypedIsReadAsTheFieldsKind() {
        typealias T = CustomFieldText
        #expect(T.read("  ", as: .text) == .none)
        #expect(T.read(" Ann ", as: .text) == .value(.text("Ann")))
        #expect(T.read("A; B", as: .names) == .value(.names(["A", "B"])))
        #expect(T.read("9,99", as: .number) == .value(.number(9.99)))
        #expect(T.read("many", as: .number) == .problem("A number, such as 3 or 9.99."))
        #expect(T.read("yes", as: .yesNo) == .value(.yesNo(true)) && T.read("No", as: .yesNo) == .value(.yesNo(false)))
        #expect(T.read("3.5", as: .rating) == .value(.rating(7)) && T.read("0", as: .rating) == .none)
        #expect(T.read("6", as: .rating) == .problem("Stars from 0 to 5, by halves: 3.5."))
        #expect(T.read("2026-03-14", as: .date) == .value(.date("2026-03-14")))
        #expect(T.read("14 March", as: .date) == .problem("A day, written 2026-03-14."))
        #expect(T.read("Cosmere #2.5", as: .series) == .value(.series(name: "Cosmere", number: "2.5")))
        #expect(T.read("Cosmere", as: .series) == .value(.series(name: "Cosmere", number: nil)))
        #expect(T.read("Lend", as: .choice, options: ["Keep", "Lend"]) == .value(.text("Lend")))
        #expect(T.read("Burn", as: .choice, options: ["Keep", "Lend"]) == .problem("Choose one of the list."))
        // And each value is shown as it would be typed.
        for (value, text) in [
            (CustomValue.text("Ann"), "Ann"), (.names(["A", "B"]), "A; B"), (.number(3), "3"), (.number(9.99), "9.99"),
            (.yesNo(true), "Yes"), (.rating(7), "3.5"), (.rating(8), "4"), (.date("2026-03-14"), "2026-03-14"),
            (.series(name: "Cosmere", number: "2.5"), "Cosmere #2.5"),
        ] {
            #expect(T.text(for: value) == text)
        }
        #expect(T.text(for: nil) == "")
    }

    // FA2
    @Test func fieldsAreMadeRenamedMovedAndRemoved() async throws {
        let h = try await Harness.demo()
        #expect(h.model.customFields.isEmpty && h.model.shownCustomFields.isEmpty)
        #expect(!h.model.canAddCustomField(named: "  "))
        await h.model.addCustomField(named: " Translator ", kind: .text)
        await h.model.addCustomField(named: "Shelf", kind: .choice, options: ["Keep", " Lend ", "keep", ""])
        await h.model.addCustomField(named: "Date Read", kind: .date)
        #expect(h.model.customFields.map(\.name) == ["Translator", "Shelf", "Date Read"])
        #expect(h.model.customFields[1].options == ["Keep", "Lend"])
        // A name another field has is not taken, whatever its capitals.
        #expect(!h.model.canAddCustomField(named: "translator"))
        await h.model.addCustomField(named: "TRANSLATOR", kind: .number)
        #expect(h.model.customFields.count == 3)

        let shelf = try #require(h.model.customFields[1].id)
        await h.model.renameCustomField(id: shelf, to: "Keep or Lend")
        await h.model.setChoices(AppModel.choices(fromText: "Keep; Lend; Sell"), ofCustomField: shelf)
        await h.model.moveCustomField(id: shelf, up: true)
        #expect(h.model.customFields.map(\.name) == ["Keep or Lend", "Translator", "Date Read"])
        #expect(h.model.customFields[0].options == ["Keep", "Lend", "Sell"])
        await h.model.moveCustomField(id: shelf, up: true)
        #expect(h.model.customFields.first?.id == shelf)

        await h.model.deleteCustomField(id: shelf)
        #expect(h.model.customFields.map(\.name) == ["Translator", "Date Read"])
        // They are the library's: there after it is opened again.
        #expect(try h.store().customFields().map(\.name) == ["Translator", "Date Read"])
    }

    /// 1.2: a choice field's list is edited as one line, and a book keeps a value taken off it.
    @Test func editingChoicesKeepsWhatBooksHold() async throws {
        let h = try await Harness.demo()
        await h.model.addCustomField(named: "Shelf", kind: .choice, options: ["Keep", "Lend"])
        var field = try #require(h.model.customFields.first)
        #expect(AppModel.choicesText(of: field) == "Keep; Lend")
        let title = try #require(h.model.rows.first { $0.hasFiles }?.book.title)
        let id = try await h.select(title)
        h.model.updateDraft { $0.setCustomText("Lend", for: field) }
        await h.model.save()
        let held = try h.book(id).value(of: field)
        #expect(held != nil)

        await h.model.setChoices(AppModel.choices(fromText: "Keep; Sell"), ofCustomField: try #require(field.id))
        field = try #require(h.model.customFields.first)
        #expect(field.options == ["Keep", "Sell"] && AppModel.choicesText(of: field) == "Keep; Sell")
        #expect(try h.book(id).value(of: field) == held)
    }

    // FA3
    @Test func aBooksValuesAreTypedInTheInspectorAndSavedWithIt() async throws {
        let h = try await Harness.demo()
        await h.model.addCustomField(named: "Translator", kind: .text)
        await h.model.addCustomField(named: "Date Read", kind: .date)
        let translator = try #require(h.model.customFields.first)
        let read = try #require(h.model.customFields.last)
        let title = try #require(h.model.rows.first { $0.hasFiles }?.book.title)
        let id = try await h.select(title)
        guard case .one(_, let fresh) = h.model.inspecting else { Issue.record("no book inspected"); return }
        #expect(fresh.customText(for: translator) == "" && !fresh.isDirty)

        h.model.updateDraft { $0.setCustomText("Ann Goldstein", for: translator) }
        h.model.updateDraft { $0.setCustomText("14 March", for: read) }
        guard case .one(_, let typed) = h.model.inspecting else { return }
        #expect(typed.isDirty && typed.customText(for: translator) == "Ann Goldstein")
        // What is no day is said, and stops the save.
        #expect(typed.problems == ["Date Read: A day, written 2026-03-14."] && typed.makeEdit() == nil)

        h.model.updateDraft { $0.setCustomText("2026-03-14", for: read) }
        await h.model.save()
        let saved = try h.book(id)
        #expect(saved.value(of: translator) == .text("Ann Goldstein") && saved.value(of: read) == .date("2026-03-14"))
        guard case .one(_, let after) = h.model.inspecting else { return }
        #expect(!after.isDirty && after.customText(for: read) == "2026-03-14")

        // Emptied, the book has no value for it; typed back as it was, nothing is changed.
        h.model.updateDraft { $0.setCustomText("2026-03-14", for: read) }
        guard case .one(_, let same) = h.model.inspecting else { return }
        #expect(!same.isDirty)
        h.model.updateDraft { $0.setCustomText(" ", for: translator) }
        await h.model.save()
        #expect(try h.book(id).value(of: translator) == nil && h.book(id).value(of: read) == .date("2026-03-14"))
    }

    // FA6
    @Test func aFieldsColumnHeaderOrdersTheListAndTheOrderIsRemembered() async throws {
        let h = try await Harness.demo()
        await h.model.addCustomField(named: "Times Read", kind: .number)
        await h.model.addCustomField(named: "Translator", kind: .text)
        let times = try #require(h.model.customFields.first)
        let translator = try #require(h.model.customFields.last)
        let books = h.model.rows.filter { $0.hasFiles }.prefix(3).map(\.book)
        #expect(books.count == 3)
        for (book, count) in zip(books, ["3", "1", "2"]) {
            _ = try await h.select(book.title)
            h.model.updateDraft { $0.setCustomText(count, for: times) }
            await h.model.save()
        }
        let wanted = [books[1].id, books[2].id, books[0].id]

        // A click on the field's header: the table names the column by its key path.
        h.model.groupsBySeries = false
        h.model.itemTableSortOrder = BookSort(fieldKey: times.key).itemSortOrder
        #expect(h.model.sort.fieldKey == times.key && h.model.sort.ascending)
        #expect(Array(h.model.rows.prefix(3).map(\.book.id)) == wanted)
        // The header shows it: the order the table is given back is that column's.
        #expect(h.model.itemTableSortOrder.first?.keyPath == BookSort(fieldKey: times.key).itemSortOrder.first?.keyPath)
        #expect(h.model.itemTableSortOrder.first?.keyPath != BookSort(fieldKey: translator.key).itemSortOrder.first?.keyPath)
        // Clicked again, the other way; books with no value are still last.
        h.model.itemTableSortOrder = BookSort(fieldKey: times.key, ascending: false).itemSortOrder
        #expect(Array(h.model.rows.prefix(3).map(\.book.id)) == wanted.reversed())
        // A column that is no field's, and no key's, changes nothing.
        h.model.itemTableSortOrder = BookSort(fieldKey: "999").itemSortOrder
        #expect(h.model.sort.fieldKey == times.key)

        // Remembered, and given up when the field goes.
        #expect(h.defaults.string(forKey: "sortField") == times.key)
        await h.model.deleteCustomField(id: try #require(times.id))
        #expect(h.model.sort.fieldKey == nil && h.defaults.string(forKey: "sortField") == nil)
        // A header of the library's own takes the order back from a field.
        h.model.sort = BookSort(fieldKey: translator.key)
        h.model.itemTableSortOrder = BookSort(key: .author).itemSortOrder
        #expect(h.model.sort.fieldKey == nil && h.model.sort.key == .author)
    }

    // FA4
    @Test func theReviewSaysWhatBecomesOfCalibresColumns() {
        func column(_ name: String, _ kind: CustomFieldKind?) -> CalibreColumn {
            CalibreColumn(label: name.lowercased(), name: name, kind: kind, calibreKind: kind == nil ? "composite" : "text")
        }
        #expect(ImportReview.columnLines([]) == [])
        #expect(ImportReview.columnLines([column("Translator", .text)]) == [])
        #expect(ImportReview.columnLines([column("Translator", .text), column("Date Read", .date), column("Combo", nil)]) == [
            "Not brought across: Combo. calibre works it out from other columns and keeps no values for it.",
        ])
    }

    // FA5
    @Test func eachOfCalibresColumnsIsOfferedWhatItCanBecome() {
        func column(_ name: String, _ kind: CustomFieldKind?) -> CalibreColumn {
            CalibreColumn(label: name.lowercased(), name: name, kind: kind, calibreKind: "")
        }
        var review = ImportReview(
            seeds: [], skipped: [], copyInsteadOfMove: true,
            calibre: .init(
                extras: [:], withoutFiles: 0, formatsLeftOut: [:],
                columns: [column("Translator", .text), column("Read", .yesNo), column("Stars", .rating), column("Sources", .names), column("Combo", nil)]))
        let fields = [
            CustomField(id: 1, name: "Translated By", kind: .text),
            CustomField(id: 2, name: "Count", kind: .number),
            CustomField(id: 3, name: "Seen", kind: .yesNo, calibreLabel: "read"),
        ]
        var rows = review.columnRows(fields: fields)
        // The column that keeps no values is not offered anything.
        #expect(rows.map(\.name) == ["Translator", "Read", "Stars", "Sources"])
        #expect(rows.allSatisfy { $0.chosen == .ownField })
        #expect(rows[0].options.map(\.title) == ["A field of its own", "Your field Translated By", "Leave out"])
        #expect(rows[0].options.map(\.choice) == [.ownField, .field(1), .leaveOut])
        // The field made for a column before is its own; a yes-or-no can be where the owner is with the book.
        #expect(rows[1].options.map(\.title) == ["Your field Seen", "Finished, where it says yes", "Leave out"])
        #expect(rows[2].options.map(\.choice) == [.ownField, .rating, .leaveOut])
        #expect(rows[3].options.map(\.choice) == [.ownField, .tags, .leaveOut])

        review.setChoice(.field(1), forColumn: "translator")
        review.setChoice(.finished, forColumn: "read")
        review.setChoice(.leaveOut, forColumn: "combo")
        review.setChoice(.leaveOut, forColumn: "nothing")
        rows = review.columnRows(fields: fields)
        #expect(rows.map(\.chosen) == [.field(1), .finished, .ownField, .ownField])
        #expect(review.calibre?.choices == ["translator": .field(1), "read": .finished])
        // Chosen back, nothing is kept for it; a field that has since gone reads as its own field.
        review.setChoice(.ownField, forColumn: "read")
        #expect(review.calibre?.choices == ["translator": .field(1)])
        #expect(review.columnRows(fields: []).first?.chosen == .ownField)
        // Any other import has no such rows.
        #expect(ImportReview(seeds: [], skipped: [], copyInsteadOfMove: true).columnRows(fields: fields).isEmpty)
    }
}
