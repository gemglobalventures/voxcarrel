import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// Faults found by reading every file of the source in December 2026.
@MainActor
@Suite struct AuditDecemberAppTests {
    // MARK: What is typed for the owner's own fields

    private static let translator = CustomField(id: 1, name: "Translator", kind: .text)
    private static let place = CustomField(id: 2, name: "Shelf", kind: .text)

    private static func dune() -> Book {
        var book = Book(metadata: BookMetadata(title: "Dune", authors: ["A"]))
        book.id = 5
        return book
    }

    /// When a book is read again under what is being typed, a field of the owner's own is kept as any other is.
    @Test func textTypedForOwnFieldsIsCarriedOver() {
        var book = Self.dune()
        book.customValues = ["2": .string("Hall")]
        var draft = BookDraft(book: book)
        draft.setCustomText("Ann Goldstein", for: Self.translator)
        var fresh = book
        fresh.rating = 4
        let carried = draft.reapplied(onto: fresh)
        #expect(carried.customText(for: Self.translator) == "Ann Goldstein" && carried.isDirty)
        #expect(carried.customText(for: Self.place) == "Hall" && carried.rating == 4)
        // One that now says what the book says is no change.
        fresh.customValues = ["1": .string("Ann Goldstein"), "2": .string("Hall")]
        #expect(!draft.reapplied(onto: fresh).isDirty)
    }

    /// Typed while a save was running: neither saved nor to be lost.
    @Test func textTypedForOwnFieldsDuringASaveIsKept() {
        let book = Self.dune()
        var sent = BookDraft(book: book)
        sent.setCustomText("Ann", for: Self.translator)
        sent.setCustomText("Hall", for: Self.place)
        var typing = sent
        typing.setCustomText("Ann Goldstein", for: Self.translator)
        var saved = book
        saved.customValues = ["1": .string("Ann"), "2": .string("Hall")]
        let after = typing.reapplied(changedSince: sent, onto: saved)
        #expect(after.customText(for: Self.translator) == "Ann Goldstein" && after.customText(for: Self.place) == "Hall")
        #expect(after.customEdits.count == 1)
        // Emptied during the save: the box stays empty.
        var emptied = sent
        emptied.setCustomText("", for: Self.place)
        let cleared = emptied.reapplied(changedSince: sent, onto: saved)
        #expect(cleared.customText(for: Self.place) == "" && cleared.isDirty)
        #expect(!sent.reapplied(changedSince: sent, onto: saved).isDirty)
    }

    // MARK: Places no book has

    @Test(arguments: [1e19, 1e300, Double.greatestFiniteMagnitude]) func aHighlightsPlaceBeyondReasonStopsNothing(place: Double) {
        for kind in [HighlightLocationKind.location, .page, .time, .order] {
            _ = HighlightText.place(location: place, end: place * 1.5, kind: kind)
            _ = HighlightText.place(location: 1, end: place, kind: kind)
        }
        #expect(HighlightText.place(location: place, end: nil, kind: .time) == nil)
        #expect(HighlightText.place(location: 3_600, end: 3_630, kind: .time) == "at 1 h 0 min, 30 seconds long")
    }

    // One that was already on this Mac is not left there without a word.
    @Test func whereAnOlderCatalogueWentIsSaid() {
        #expect(CatalogueText.moved(setAside: nil) == CatalogueText.moved)
        #expect(CatalogueText.moved(setAside: URL(fileURLWithPath: "/Libraries/set-aside-1")).hasSuffix("not deleted: /Libraries/set-aside-1"))
    }
}
