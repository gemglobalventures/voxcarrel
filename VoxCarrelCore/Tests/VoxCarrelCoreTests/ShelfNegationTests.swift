import Foundation
import Testing
@testable import VoxCarrelCore

/// 1.2: a rule turned round ("genre is not Horror"), and a rule on the description.
@Suite struct ShelfNegationTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ change: (inout Book) -> Void = { _ in }) -> ShelfBook {
        var book = Book(metadata: BookMetadata(title: "T", authors: ["Ann Author"]), dateAdded: now)
        change(&book)
        return ShelfBook(book: book, hasAudio: true, hasEbook: false, genreGroups: [])
    }

    @Test func notTurnsARuleRound() {
        let notHorror = ShelfCondition.not(.genre("Horror"))
        #expect(!notHorror.isMet(by: item { $0.genres = ["Horror"] }, now: now))
        #expect(notHorror.isMet(by: item { $0.genres = ["Fantasy"] }, now: now))
        // A book with no genre at all is not Horror.
        #expect(notHorror.isMet(by: item(), now: now))
        #expect(ShelfCondition.not(.not(.tag("x"))).isMet(by: item { $0.tags = ["x"] }, now: now))
    }

    /// A rule on a field the library no longer has is met by no book, turned round or not:
    /// deleting a field never widens a shelf to the whole library.
    @Test func aTurnedRuleOnAGoneFieldHoldsNothing() {
        var gone = item()
        gone.fields = [1]
        let rule = ShelfCondition.custom(field: 9, test: .contains("Smith"))
        #expect(!ShelfCondition.not(rule).isMet(by: gone, now: now))
        #expect(!ShelfCondition.not(.not(rule)).isMet(by: gone, now: now))
        var known = item()
        known.fields = [9]
        #expect(ShelfCondition.not(rule).isMet(by: known, now: now))
    }

    @Test func descriptionRule() {
        let has = ShelfCondition.hasDescription(true), hasNone = ShelfCondition.hasDescription(false)
        #expect(has.isMet(by: item { $0.summary = "A tale" }, now: now))
        for blank in [nil, "", "  \n "] as [String?] {
            #expect(hasNone.isMet(by: item { $0.summary = blank }, now: now))
            #expect(!has.isMet(by: item { $0.summary = blank }, now: now))
        }
    }

    @Test func existingRulesAreWrittenAsBefore() throws {
        let text = try LibraryStore.ruleText(of: SmartShelf(name: "S", conditions: [.genre("Horror"), .unrated]))
        #expect(text == #"{"conditions":[{"genre":{"_0":"Horror"}},{"unrated":{}}],"matchesAll":true}"#)
    }

    @Test func storedNewRulesComeBack() throws {
        let f = try LibraryFixture()
        let shelf = SmartShelf(name: "Not Horror", conditions: [.not(.genre("Horror")), .hasDescription(false)])
        let saved = try #require(try f.service.saveSmartShelf(shelf))
        #expect(try f.service.smartShelves().first { $0.id == saved.id }?.conditions == shelf.conditions)
    }

    @Test func hasNegatedRule() {
        #expect(SmartShelf(name: "S", conditions: [.status(.unread), .not(.genre("Horror"))]).hasNegatedRule)
        #expect(!SmartShelf(name: "S", conditions: [.status(.unread), .inASeries(false)]).hasNegatedRule)
    }
}
